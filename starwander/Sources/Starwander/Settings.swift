import Foundation

/// Every rule number of the world. The admin panel edits these; they are saved in settings.json.
struct WorldSettings: Codable, Equatable {
    // Time
    var gameHoursPerRealMinute: Double = 1.0
    var worldTimePaused = false

    // Formula granularity
    var blockSize: Double = 0.1               // metres (applies to planets you haven't changed yet)
    var maxDetailChunks: Int = 20             // admin limit for the real-block range (chunks of 32 blocks each side)
    var defaultDetailChunks: Int = 10
    var maxBrushM: Double = 4                 // widest dig/build brush, metres
    var l0Detail: Double = 30                 // metres (formula levels, used by re-compression)
    var l1Detail: Double = 4
    var l1Tile: Double = 64
    var l2Detail: Double = 0.5
    var l2Tile: Double = 8
    var fadeThreshold: Double = 0.05

    // Processes
    var erosionOn = true
    var erosionHalfLifeDays: Double = 30      // game days until half the loose differences have weathered away
    var erosionPlacedFactor: Double = 0.5     // placed blocks weather faster
    var erosionHoleFactor: Double = 2.0       // holes fill in slower

    // Abandonment (used once cities exist)
    var abandonedDays: Double = 7
    var ruinDays: Double = 30
    var overgrownDays: Double = 365
    var reclaimedDays: Double = 3650
    var materialLoss: Double = 0.1

    // Re-compression (coming with formula levels)
    var recompressOn = true
    var recompressMinSaving: Double = 0.2

    // Robots & cities
    var robotCount: Int = 24
    var robotRate: Double = 2.0               // blocks each robot places per game second
    var cityRadius: Double = 400              // metres

    // Player progression
    var progressionOn = true
    var xpMultiplier: Double = 1.0

    // Hardware
    var hardwareOverride = false
    var showPerformance = true

    // Graphics
    var antialiasing: Int = 2                 // 0 = off, 2 = 2×, 4 = 4×
    var shadows = true
    var maxFPS: Int = 60                      // 30, 60 or 120 frames a second
    var renderScale: Double = 1.0             // share of Retina pixels drawn (0.5…1)
    var shadowQuality: Int = 1                // 0 low (1024, 1 cascade), 1 medium (2048, 2), 2 high (4096, 3)
}

final class SettingsStore {
    static let shared = SettingsStore()
    private let lock = NSLock()
    private var value = WorldSettings()
    var onChange: [(WorldSettings) -> Void] = []
    let url: URL

    private init() {
        url = SaveDir.root.appendingPathComponent("settings.json")
        // settings files from older versions may miss new settings: start from the defaults and lay the saved ones on top
        if let d = try? Data(contentsOf: url),
           let saved = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let defData = try? JSONEncoder().encode(WorldSettings()),
           var merged = try? JSONSerialization.jsonObject(with: defData) as? [String: Any] {
            for (k, v) in saved { merged[k] = v }
            if let md = try? JSONSerialization.data(withJSONObject: merged), let s = try? JSONDecoder().decode(WorldSettings.self, from: md) { value = s }
        }
    }

    var current: WorldSettings { lock.lock(); defer { lock.unlock() }; return value }

    func update(_ s: WorldSettings) {
        lock.lock(); let changed = s != value; value = s; lock.unlock()
        guard changed else { return }
        save()
        for f in onChange { f(s) }
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(current) { try? d.write(to: url, options: .atomic) }
    }
}

enum SaveDir {
    static let root: URL = {
        let env = ProcessInfo.processInfo.environment
        let base: URL
        if let p = env["SW_SAVE"] { base = URL(fileURLWithPath: p) }
        else if env["SW_SHOT"] != nil { base = FileManager.default.temporaryDirectory.appendingPathComponent("starwander-test-\(getpid())") }
        else { base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Starwander") }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static func system(_ index: Int) -> URL {
        let u = root.appendingPathComponent("systems/\(index)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
