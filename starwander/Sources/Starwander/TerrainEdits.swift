import Foundation
import simd

/// Formula level L2: a fine, sparse height-change field on the planet (cells of `res` metres, grouped in tiles).
/// Old block differences are folded in here (re-compression), so lasting changes become mathematics.
final class TerrainEdits {
    struct TK: Hashable { var f: Int8; var i: Int32; var j: Int32 }

    let R: Float
    let res: Float          // cell size in metres
    let tileN: Int          // cells per tile side
    let nf: Int             // cells along one cube face
    let url: URL
    private var tiles: [TK: [Float]] = [:]
    private let lock = NSLock()
    private(set) var dirty = false
    private(set) var savedBytes = 0
    private(set) var version = 0

    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return tiles.isEmpty }
    var tileCount: Int { lock.lock(); defer { lock.unlock() }; return tiles.count }

    init(radius: Float, res: Float, tile: Float, url: URL) {
        self.url = url
        R = radius
        var r = res, n = max(2, Int((tile / res).rounded()))
        var loaded: [TK: [Float]] = [:]
        var bytes = 0
        if let z = try? Data(contentsOf: url), let d = try? (z as NSData).decompressed(using: .lzfse) as Data,
           d.count >= 16, String(data: d.prefix(4), encoding: .utf8) == "SWL2" {
            var o = 4
            func get<T>(_ t: T.Type) -> T {
                let v = d.subdata(in: o..<(o + MemoryLayout<T>.size)).withUnsafeBytes { $0.loadUnaligned(as: T.self) }
                o += MemoryLayout<T>.size
                return v
            }
            r = get(Float.self)
            n = Int(get(UInt32.self))
            let count = get(UInt32.self)
            for _ in 0..<count {
                let k = TK(f: get(Int8.self), i: get(Int32.self), j: get(Int32.self))
                var a = [Float](repeating: 0, count: n * n)
                for q in 0..<(n * n) { a[q] = Float(get(Int16.self)) / 100 }
                loaded[k] = a
            }
            bytes = z.count
        }
        self.res = r
        tileN = n
        nf = max(1, Int((2 * radius / r).rounded()))
        tiles = loaded
        savedBytes = bytes
    }

    // MARK: Cells

    /// Face and continuous cell coordinates of a direction.
    @inline(__always) private func coords(_ d: V3) -> (Int8, Float, Float) {
        let ax = abs(d.x), ay = abs(d.y), az = abs(d.z)
        let f: Int
        if ax >= ay && ax >= az { f = d.x > 0 ? 0 : 1 } else if ay >= az { f = d.y > 0 ? 2 : 3 } else { f = d.z > 0 ? 4 : 5 }
        let F = FACES[f]
        let dn = simd_dot(d, F.n)
        let a = simd_dot(d, F.u) / dn, b = simd_dot(d, F.v) / dn
        return (Int8(f), (a + 1) * 0.5 * Float(nf) - 0.5, (b + 1) * 0.5 * Float(nf) - 0.5)
    }

    @inline(__always) private func cell(_ f: Int8, _ ci: Int, _ cj: Int) -> Float {
        let ti = Int32(ci >= 0 ? ci / tileN : (ci - tileN + 1) / tileN), tj = Int32(cj >= 0 ? cj / tileN : (cj - tileN + 1) / tileN)
        guard let t = tiles[TK(f: f, i: ti, j: tj)] else { return 0 }
        return t[(cj - Int(tj) * tileN) * tileN + (ci - Int(ti) * tileN)]
    }

    /// A frozen, lock-free copy for fast lookups (millions per second from many threads).
    struct Sampler {
        let tiles: [TK: [Float]]
        let tileN: Int
        let nf: Int
        var isEmpty: Bool { tiles.isEmpty }
        @inline(__always) func cell(_ f: Int8, _ ci: Int, _ cj: Int) -> Float {
            let ti = Int32(ci >= 0 ? ci / tileN : (ci - tileN + 1) / tileN), tj = Int32(cj >= 0 ? cj / tileN : (cj - tileN + 1) / tileN)
            guard let t = tiles[TK(f: f, i: ti, j: tj)] else { return 0 }
            return t[(cj - Int(tj) * tileN) * tileN + (ci - Int(ti) * tileN)]
        }
        func delta(_ d: V3) -> Float {
            if tiles.isEmpty { return 0 }
            let ax = abs(d.x), ay = abs(d.y), az = abs(d.z)
            let f: Int
            if ax >= ay && ax >= az { f = d.x > 0 ? 0 : 1 } else if ay >= az { f = d.y > 0 ? 2 : 3 } else { f = d.z > 0 ? 4 : 5 }
            let F = FACES[f]
            let dn = simd_dot(d, F.n)
            let x = (simd_dot(d, F.u) / dn + 1) * 0.5 * Float(nf) - 0.5, y = (simd_dot(d, F.v) / dn + 1) * 0.5 * Float(nf) - 0.5
            let i = Int(floor(x)), j = Int(floor(y))
            let fx = x - Float(i), fy = y - Float(j)
            let ff = Int8(f)
            let a = cell(ff, i, j), b = cell(ff, i + 1, j), c = cell(ff, i, j + 1), e = cell(ff, i + 1, j + 1)
            return (a + (b - a) * fx) + ((c + (e - c) * fx) - (a + (b - a) * fx)) * fy
        }
    }

    func sampler() -> Sampler {
        lock.lock(); defer { lock.unlock() }
        return Sampler(tiles: tiles, tileN: tileN, nf: nf)
    }

    /// Height change at a direction (smoothly interpolated).
    func delta(_ d: V3) -> Float { sampler().delta(d) }

    /// Area of the planet surface one cell covers at this direction.
    private func cellArea(_ d: V3) -> Float {
        let (f, _, _) = coords(d)
        let F = FACES[Int(f)]
        let dn = simd_dot(d, F.n)
        let a = simd_dot(d, F.u) / dn, b = simd_dot(d, F.v) / dn
        let s = 2 * R / Float(nf)
        return s * s / powf(1 + a * a + b * b, 1.5)
    }

    /// Adds a volume of material (negative = removed) at a direction, spread over the nearest cells.
    /// Returns the tile keys that changed.
    func addVolume(_ items: [(V3, Float)]) -> Set<TK> {
        lock.lock(); defer { lock.unlock() }
        var changed = Set<TK>()
        for (d, vol) in items {
            let (f, x, y) = coords(d)
            let i = Int(floor(x)), j = Int(floor(y))
            let fx = x - Float(i), fy = y - Float(j)
            let h = vol / cellArea(d)
            for (di, dj, w) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
                let ci = i + di, cj = j + dj
                let ti = Int32(ci >= 0 ? ci / tileN : (ci - tileN + 1) / tileN), tj = Int32(cj >= 0 ? cj / tileN : (cj - tileN + 1) / tileN)
                let k = TK(f: f, i: ti, j: tj)
                var t = tiles[k] ?? [Float](repeating: 0, count: tileN * tileN)
                t[(cj - Int(tj) * tileN) * tileN + (ci - Int(ti) * tileN)] += h * w
                tiles[k] = t
                changed.insert(k)
            }
        }
        if !changed.isEmpty { dirty = true; version += 1 }
        return changed
    }

    /// Erosion: a gentle mass-keeping blur over changed tiles (sharp cuts get rounded edges).
    func smooth(_ keys: Set<TK>, strength: Float) {
        lock.lock(); defer { lock.unlock() }
        let n = tileN
        for k in keys {
            guard let t = tiles[k] else { continue }
            var out = t
            for j in 0..<n {
                for i in 0..<n {
                    let ci = Int(k.i) * n + i, cj = Int(k.j) * n + j
                    let avg = (cell(k.f, ci - 1, cj) + cell(k.f, ci + 1, cj) + cell(k.f, ci, cj - 1) + cell(k.f, ci, cj + 1)) * 0.25
                    out[j * n + i] = t[j * n + i] + (avg - t[j * n + i]) * strength
                }
            }
            tiles[k] = out
        }
        // drop tiles that faded to nothing
        for k in keys where tiles[k]?.allSatisfy({ abs($0) < 0.005 }) == true { tiles[k] = nil }
        dirty = true
        version += 1
    }

    // MARK: Saving

    func save() {
        lock.lock()
        let snap = tiles
        dirty = false
        lock.unlock()
        if snap.isEmpty { try? FileManager.default.removeItem(at: url); savedBytes = 0; return }
        var d = Data("SWL2".utf8)
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(res); put(UInt32(tileN)); put(UInt32(snap.count))
        for (k, t) in snap {
            put(k.f); put(k.i); put(k.j)
            for v in t { put(Int16(max(-32000, min(32000, (v * 100).rounded())))) }
        }
        guard let z = try? (d as NSData).compressed(using: .lzfse) as Data else { return }
        try? z.write(to: url, options: .atomic)
        savedBytes = z.count
    }
}
