import AppKit
import SwiftUI

/// Live numbers the admin panel shows (copied from the game twice a second).
struct GameStats {
    var fps: Double = 0
    var cpu: Double = 0
    var ram: UInt64 = 0
    var gpu: Double = -1
    var gpuMem: UInt64 = 0
    var planet = "-"
    var diffBlocks = 0
    var diffChunks = 0
    var saveBytes = 0
    var voxChunks = 0
    var voxVerts = 0
    var gameTime: Double = 0
    var level = 1
    var xp: Double = 0
    var detail = 4
    var brush: Float = 0.3
    var bench = false
    var diskBytes = 0
    var rawBytes: Double = 0
    var editTiles = 0
    var editBytes = 0
}

final class AdminModel: ObservableObject {
    @Published var s: WorldSettings { didSet { if s != oldValue { SettingsStore.shared.update(s) } } }
    @Published var stats = GameStats()
    weak var game: Game?
    private var timer: Timer?

    init(game: Game) {
        self.game = game
        s = SettingsStore.shared.current
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let g = self.game else { return }
            self.stats = g.statsSnapshot()
        }
    }
}

struct AdminView: View {
    @ObservedObject var m: AdminModel
    @State private var confirmReset = false

    func row(_ label: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, step: Double? = nil, fmt: String = "%.1f", unit: String = "") -> some View {
        HStack {
            Text(label).frame(width: 230, alignment: .leading)
            if let st = step { Slider(value: v, in: r, step: st) } else { Slider(value: v, in: r) }
            Text(String(format: fmt, v.wrappedValue) + unit).monospacedDigit().frame(width: 90, alignment: .trailing)
        }
    }
    func intRow(_ label: String, _ v: Binding<Int>, _ r: ClosedRange<Int>, unit: String = "") -> some View {
        let d = Binding<Double>(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0.rounded()) })
        return row(label, d, Double(r.lowerBound)...Double(r.upperBound), step: 1, fmt: "%.0f", unit: unit)
    }
    func days(_ t: Double) -> String {
        let d = t / 86400
        return d < 1 ? String(format: "%.1f h", t / 3600) : String(format: "%.1f days", d)
    }

    var body: some View {
        let hw = Hardware.shared
        let st = m.stats
        Form {
            Section("Live") {
                Text(String(format: "FPS %.0f · CPU %.0f%% · RAM %@ · GPU %@ (%@)", st.fps, st.cpu, fmtBytes(Double(st.ram)),
                            st.gpu >= 0 ? String(format: "%.0f%%", st.gpu) : "?", fmtBytes(Double(st.gpuMem)))).monospacedDigit()
                Text("Planet: \(st.planet) · game time \(days(st.gameTime)) · builder level \(st.level) (\(Int(st.xp)) XP)")
                Text("Differences: \(st.diffBlocks) blocks in \(st.diffChunks) chunks · block file \(fmtBytes(Double(st.saveBytes)))")
                Text("Formula: the seed (8 bytes) + terrain edits (L2) \(st.editTiles) tiles · \(fmtBytes(Double(st.editBytes)))")
                Text("Planet files = this planet only. Universe save = every planet you changed in every system + your player, inventory and progress + settings.").font(.caption).foregroundStyle(.secondary)
                Text("World metric: whole universe save \(fmtBytes(Double(st.diskBytes))) · this planet as raw blocks would be \(fmtBytes(st.rawBytes)) · compression \(String(format: "%.1e", st.rawBytes / Double(max(1, st.diskBytes)))) : 1")
                Text("Real-block chunks shown: \(st.voxChunks) · \(st.voxVerts / 1000)k vertices · detail range \(st.detail) · brush \(String(format: "%.1f", st.brush * 2)) m wide")
            }
            Section("Time") {
                row("Game speed (game hours / real minute)", $m.s.gameHoursPerRealMinute, 0...240, fmt: "%.1f")
                Toggle("Pause world time", isOn: $m.s.worldTimePaused)
                HStack {
                    Text("Jump forward:")
                    Button("1 hour") { m.game?.jumpTime(days: 1.0 / 24) }
                    Button("1 day") { m.game?.jumpTime(days: 1) }
                    Button("30 days") { m.game?.jumpTime(days: 30) }
                    Button("1 year") { m.game?.jumpTime(days: 365) }
                }
            }
            Section("Processes · Erosion (nature)") {
                Toggle("Erosion on", isOn: $m.s.erosionOn)
                row("Half-life of loose changes", $m.s.erosionHalfLifeDays, 0.01...365, fmt: "%.2f", unit: " d")
                row("Placed blocks weather × ", $m.s.erosionPlacedFactor, 0.1...4, fmt: "%.2f")
                row("Holes fill in × ", $m.s.erosionHoleFactor, 0.1...8, fmt: "%.2f")
                Text("Robots and people will use these same settings (speed, order, finest level) when they arrive.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Formula granularity") {
                Picker("Block size (new planets)", selection: $m.s.blockSize) {
                    Text("5 cm").tag(0.05); Text("10 cm").tag(0.1); Text("20 cm").tag(0.2)
                }
                let e = hw.estimate(detailChunks: m.s.maxDetailChunks, blockSize: m.s.blockSize)
                intRow("Max real-block range (admin limit)", $m.s.maxDetailChunks, 1...20, unit: " ch")
                Text("\(e.light.rawValue) \(e.why) · about \(e.chunks) chunks, \(fmtBytes(e.gpuBytes)) graphics memory").font(.caption)
                intRow("Default real-block range", $m.s.defaultDetailChunks, 1...20, unit: " ch")
                row("Biggest dig / build brush", $m.s.maxBrushM, 0.5...10, step: 0.5, fmt: "%.1f", unit: " m")
                row("L0 detail (planet waves)", $m.s.l0Detail, 5...100, fmt: "%.0f", unit: " m")
                row("L1 detail", $m.s.l1Detail, 0.5...16, fmt: "%.1f", unit: " m")
                row("L1 tile size", $m.s.l1Tile, 8...256, fmt: "%.0f", unit: " m")
                row("L2 detail", $m.s.l2Detail, 0.1...4, fmt: "%.2f", unit: " m")
                row("L2 tile size", $m.s.l2Tile, 2...64, fmt: "%.0f", unit: " m")
                row("Delete faded tile below", $m.s.fadeThreshold, 0...0.5, fmt: "%.2f")
                Text("L2 is live: old block changes are folded into L2 cells (detail and tile size are fixed per planet when its first edit is saved). L0/L1 come later.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Re-compression") {
                Toggle("Old changes become terrain formula (keep their shape); off = nature restores the original", isOn: $m.s.recompressOn)
                row("Minimum saving to change the formula", $m.s.recompressMinSaving, 0...0.9, fmt: "%.2f")
            }
            Section("Robots & cities") {
                intRow("Robots per 20 m-city (teams scale with city area)", $m.s.robotCount, 1...200)
                row("Blocks per robot per game second", $m.s.robotRate, 0.1...50, fmt: "%.1f")
                row("Snowflake city radius (new cities)", $m.s.cityRadius, 8...450, fmt: "%.0f", unit: " m")
                let teams = Double(m.s.robotCount) * pow(m.s.cityRadius / 20, 2)
                Text(String(format: "A new city gets %.0f robots: %.0f blocks per game second = %.0f per real second at the current game speed",
                            teams, teams * m.s.robotRate, teams * m.s.robotRate * m.s.gameHoursPerRealMinute * 60)).font(.caption)
                Button("Cancel the city on this planet") { m.game?.cancelCity() }
                Text("Press B in the game to order a city. Robots build it in 7 phases; it is saved as its blueprint + one progress number.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Abandonment (for cities, coming soon)") {
                row("Abandoned after", $m.s.abandonedDays, 0.01...60, fmt: "%.2f", unit: " d")
                row("Ruin after", $m.s.ruinDays, 0.01...365, fmt: "%.1f", unit: " d")
                row("Overgrown after", $m.s.overgrownDays, 0.1...3650, fmt: "%.0f", unit: " d")
                row("Reclaimed after", $m.s.reclaimedDays, 1...36500, fmt: "%.0f", unit: " d")
                row("Material lost when reclaimed", $m.s.materialLoss, 0...0.9, fmt: "%.2f")
            }
            Section("Player progression") {
                Toggle("Progression unlocks finer detail", isOn: $m.s.progressionOn)
                row("XP multiplier", $m.s.xpMultiplier, 0.1...20, fmt: "%.1f", unit: "×")
            }
            Section("Hardware") {
                Text("\(hw.gpuName) · \(hw.cores) CPU cores · \(fmtBytes(Double(hw.ramBytes))) RAM · \(fmtBytes(Double(hw.gpuBudget))) graphics budget")
                Text(st.bench ? String(format: "Benchmark: %.1f ms and %.0fk vertices per block chunk", hw.msPerChunk, hw.vertsPerChunk / 1000) : "Benchmark runs when you first walk on a planet")
                ForEach([2, 4, 6, 8, 10, 14, 20], id: \.self) { n in
                    let e = hw.estimate(detailChunks: n, blockSize: m.s.blockSize)
                    Text("\(e.light.rawValue)  range \(n) (\(Int(Double(n) * 32 * m.s.blockSize)) m): \(e.why)").font(.caption)
                }
                Toggle("Override hardware limit (testing)", isOn: $m.s.hardwareOverride)
                Toggle("Show FPS / CPU / RAM / GPU in the game", isOn: $m.s.showPerformance)
                Picker("Edge smoothing (anti-aliasing)", selection: $m.s.antialiasing) {
                    Text("Off (fastest)").tag(0); Text("2×").tag(2); Text("4× (sharpest, heavy at full resolution)").tag(4)
                }
                Toggle("Shadows", isOn: $m.s.shadows)
                Picker("Shadow quality", selection: $m.s.shadowQuality) {
                    Text("Low (fastest)").tag(0); Text("Medium").tag(1); Text("High (heavy)").tag(2)
                }
                Picker("Frame rate cap", selection: $m.s.maxFPS) {
                    Text("30 fps (coolest)").tag(30); Text("60 fps").tag(60); Text("120 fps (heavy)").tag(120)
                }
                Picker("Resolution", selection: $m.s.renderScale) {
                    Text("50% (fastest)").tag(0.5); Text("75%").tag(0.75); Text("100% Retina").tag(1.0)
                }
            }
            Section("Storage") {
                HStack {
                    Button("Save now") { m.game?.requestSave() }
                    Button("Reset this planet to its formula…") { confirmReset = true }
                    Button("Restore default settings") { m.s = WorldSettings() }
                }
                Text("Save folder: \(SaveDir.root.path)").font(.caption).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 640, minHeight: 700)
        .alert("Remove every change on \(st.planet)?", isPresented: $confirmReset) {
            Button("Reset planet", role: .destructive) { m.game?.resetPlanet() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("All dug holes and placed blocks on this planet go back to the formula. This can't be undone.") }
    }
}

final class AdminWindow {
    let window: NSWindow
    let model: AdminModel
    init(game: Game) {
        model = AdminModel(game: game)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 820), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Starwander Admin"
        window.contentView = NSHostingView(rootView: AdminView(m: model))
        window.isReleasedWhenClosed = false
        window.center()
    }
    func show() {
        model.s = SettingsStore.shared.current
        window.makeKeyAndOrderFront(nil)
    }
}
