import Foundation
import Metal
import IOKit
import Darwin

/// What this Mac can do, plus live CPU / RAM / GPU readings.
final class Hardware {
    static let shared = Hardware()

    let cores = ProcessInfo.processInfo.activeProcessorCount
    let ramBytes = ProcessInfo.processInfo.physicalMemory
    let gpuName: String
    let gpuBudget: UInt64            // Metal's recommended working set
    var device: MTLDevice?

    // benchmark results (from real block chunks)
    var benchDone = false
    var msPerChunk: Double = 2.5
    var vertsPerChunk: Double = 6000

    // live readings
    private(set) var cpuPercent: Double = 0      // of the whole machine
    private(set) var ramUsed: UInt64 = 0         // this app
    private(set) var gpuPercent: Double = -1     // whole GPU, -1 if unknown
    private(set) var gpuMem: UInt64 = 0          // this app's Metal allocations
    private var lastCPU: Double = 0
    private var lastWall = Date()
    private var lastSample = Date.distantPast

    private init() {
        let d = MTLCreateSystemDefaultDevice()
        device = d
        gpuName = d?.name ?? "GPU"
        gpuBudget = d?.recommendedMaxWorkingSetSize ?? 4 << 30
    }

    private var benchSamples: [(Double, Double)] = []
    func recordChunk(ms: Double, verts: Int) {
        guard !benchDone, verts > 0 else { return }
        benchSamples.append((ms, Double(verts)))
        if benchSamples.count >= 12 {
            msPerChunk = benchSamples.map { $0.0 }.reduce(0, +) / Double(benchSamples.count)
            vertsPerChunk = benchSamples.map { $0.1 }.reduce(0, +) / Double(benchSamples.count)
            benchDone = true
        }
    }

    /// CPU time used by the calling thread (seconds): measures real work, not waiting.
    static func threadCPU() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    /// Call often; samples about twice a second.
    func sample() {
        let now = Date()
        guard now.timeIntervalSince(lastSample) > 0.5 else { return }
        lastSample = now
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6 + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
        let wall = now.timeIntervalSince(lastWall)
        if lastCPU > 0 && wall > 0 { cpuPercent = (cpu - lastCPU) / wall / Double(cores) * 100 }
        lastCPU = cpu
        lastWall = now

        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        if kr == KERN_SUCCESS { ramUsed = info.phys_footprint }
        gpuMem = UInt64(device?.currentAllocatedSize ?? 0)
        gpuPercent = Hardware.readGPUUtilisation() ?? -1
    }

    /// GPU busy percentage from the graphics driver's statistics (no special rights needed).
    static func readGPUUtilisation() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var result: Double? = nil
        var svc = IOIteratorNext(it)
        while svc != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let perf = dict["PerformanceStatistics"] as? [String: Any] {
                if let u = perf["Device Utilization %"] as? NSNumber { result = max(result ?? 0, u.doubleValue) }
                else if let u = perf["GPU Activity(%)"] as? NSNumber { result = max(result ?? 0, u.doubleValue) }
            }
            IOObjectRelease(svc)
            svc = IOIteratorNext(it)
        }
        return result
    }

    enum Light: String { case green = "🟢", yellow = "🟡", red = "🔴" }

    struct Estimate {
        var light: Light
        var chunks: Int
        var gpuBytes: Double
        var triangles: Double
        var cpuShare: Double
        var why: String
    }

    /// Predicts how a real-block range of `n` chunks will run on this Mac.
    func estimate(detailChunks n: Int, blockSize: Double) -> Estimate {
        let side = Double(2 * n + 1)
        let surfaceChunks = side * side * 1.7               // chunks that cut through the ground
        let verts = surfaceChunks * vertsPerChunk
        let gpuBytes = verts * 44 + verts * 1.5 * 4
        let tris = verts / 2
        let triBudget = min(40e6, max(4e6, Double(gpuBudget) / 1e9 * 2e6))
        // running at 12 m/s: new slab of chunks every 3.2 m
        let chunkM = 32 * blockSize
        let newPerSec = 12 / chunkM * side * 1.7
        let cpuShare = newPerSec * msPerChunk / (Double(cores) * 1000)
        var light = Light.green
        var why = "Should run smoothly"
        let memShare = gpuBytes / Double(gpuBudget)
        if memShare > 0.5 || tris > triBudget || cpuShare > 0.6 {
            light = .red
            why = memShare > 0.5 ? "Needs \(fmtBytes(gpuBytes)) of graphics memory (this Mac: \(fmtBytes(Double(gpuBudget))))"
                : tris > triBudget ? "About \(Int(tris / 1e6)) million triangles, too many for this GPU"
                : "Building blocks would use \(Int(cpuShare * 100))% of the CPU when running"
        } else if memShare > 0.2 || tris > triBudget * 0.5 || cpuShare > 0.3 {
            light = .yellow
            why = "May stutter when moving fast"
        }
        return Estimate(light: light, chunks: Int(surfaceChunks), gpuBytes: gpuBytes, triangles: tris, cpuShare: cpuShare, why: why)
    }
}

func fmtBytes(_ b: Double) -> String {
    if b >= 1e9 { return String(format: "%.1f GB", b / 1e9) }
    if b >= 1e6 { return String(format: "%.0f MB", b / 1e6) }
    if b >= 1e3 { return String(format: "%.0f KB", b / 1e3) }
    return "\(Int(b)) B"
}
