import Foundation
import simd

enum Biome: Int, CaseIterable {
    case lush, desert, frozen, toxic, ocean, lava, crystal, barren

    var label: String {
        switch self {
        case .lush: return "Lush"
        case .desert: return "Desert"
        case .frozen: return "Frozen"
        case .toxic: return "Toxic"
        case .ocean: return "Ocean"
        case .lava: return "Volcanic"
        case .crystal: return "Crystal"
        case .barren: return "Barren"
        }
    }
    var emoji: String {
        switch self {
        case .lush: return "🌳"
        case .desert: return "🏜️"
        case .frozen: return "❄️"
        case .toxic: return "🍄"
        case .ocean: return "🌊"
        case .lava: return "🌋"
        case .crystal: return "💠"
        case .barren: return "🌑"
        }
    }
}

struct PlanetSpec {
    var seed: UInt64
    var name: String
    var biome: Biome
    var radius: Float
    var position: V3
    var hasOcean = false
    var lavaSea = false
    var seaLevel: Float = -1000
    var ampCont: Float = 26
    var ampMount: Float = 42
    var ampHills: Float = 4
    var dunes: Float = 0
    var terrace: Float = 0
    var low = V3(0.3, 0.5, 0.2)
    var mid = V3(0.25, 0.4, 0.18)
    var high = V3(0.3, 0.3, 0.25)
    var rock = V3(0.4, 0.38, 0.35)
    var peak = V3(0.92, 0.94, 0.97)
    var sand = V3(0.85, 0.78, 0.6)
    var sea = V3(0.1, 0.3, 0.45)
    var sky = V3(0.4, 0.6, 0.95)
    var horizon = V3(0.8, 0.88, 1.0)
    var atmo: Float = 1
    var fogEnd: Float = 900
    var cloudCover: Float = 0.45
    var cloudTint = V3(1, 1, 1)
    var snowLine: Float = 38
    var polarCaps = true
    var flora: Float = 1
    var fauna = 9
    var weather = "Gentle breeze"
    var floraWord = "Plenty"
    var faunaWord = "Lots of friendly creatures"
    var hue: Float = 0.3
}

struct GiantSpec {
    var position: V3
    var radius: Float
    var c1: V3, c2: V3, c3: V3
    var ring: Bool
    var ringColor: V3
    var tilt: V3
}

struct SystemSpec {
    var index: Int
    var seed: UInt64
    var name: String
    var sunColor: V3
    var sunDir: V3
    var planets: [PlanetSpec]
    var giant: GiantSpec?
    var nebA: V3
    var nebB: V3
    var musicRoot: Float
}

let SYLLABLES = ["ka", "lo", "ri", "zu", "mi", "ta", "ne", "vo", "shi", "ra", "bel", "dor", "ix", "ul", "po", "fen",
                 "yar", "qui", "sol", "mar", "tho", "el", "or", "an", "ze", "lu", "nim", "os", "ari", "pu", "bo",
                 "wen", "fi", "ka", "sa", "tu", "lin", "aly", "yo", "mo"]

func makeName(_ r: inout RNG, _ minS: Int = 2, _ maxS: Int = 3) -> String {
    let n = minS + r.int(maxS - minS + 1)
    var s = ""
    for _ in 0..<n { s += SYLLABLES[r.int(SYLLABLES.count)] }
    return s.prefix(1).uppercased() + s.dropFirst()
}

func planetName(_ r: inout RNG) -> String {
    let base = makeName(&r, 2, 3)
    switch r.int(6) {
    case 0: return base + " Prime"
    case 1: return base + " " + ["II", "III", "IV", "V", "VII"][r.int(5)]
    case 2: return base + "-" + String(2 + r.int(97))
    default: return base
    }
}

func makeSystem(index: Int, galaxySeed: UInt64) -> SystemSpec {
    let seed = galaxySeed &+ UInt64(index) &* 7919 &+ 17
    var r = RNG(seed: seed)
    let name = makeName(&r, 2, 3)
    let sunDir = simd_normalize(V3(r.range(-1, 1), r.range(0.15, 0.6), r.range(-1, 1)))
    let sunColors: [V3] = [V3(1.0, 0.96, 0.88), V3(1.0, 0.88, 0.7), V3(1.0, 0.76, 0.6), V3(0.85, 0.92, 1.0), V3(1.0, 0.92, 0.8)]
    let sunColor = index == 0 ? sunColors[0] : r.pick(sunColors)

    var biomes = Biome.allCases
    for i in stride(from: biomes.count - 1, to: 0, by: -1) { biomes.swapAt(i, r.int(i + 1)) }
    if index == 0 {
        biomes.removeAll { $0 == .lush || $0 == .crystal || $0 == .ocean }
        biomes.insert(.ocean, at: 0)
        biomes.insert(.crystal, at: 0)
        biomes.insert(.lush, at: 0)
    }
    let count = index == 0 ? 4 : 3 + r.int(2)
    var planets: [PlanetSpec] = []
    for i in 0..<count {
        var pos = V3.zero
        if i > 0 {
            let ang = r.range(0, 2 * .pi)
            let dist = 6500 + Float(i) * 4200 + r.range(-900, 900)
            pos = V3(cos(ang) * dist, r.range(-1600, 1600), sin(ang) * dist)
        }
        planets.append(makePlanet(seed: r.next(), biome: biomes[i % biomes.count], position: pos))
    }
    var giant: GiantSpec? = nil
    if r.chance(0.8) || index == 0 {
        var gd = simd_normalize(V3(r.range(-1, 1), r.range(-0.2, 0.5), r.range(-1, 1)))
        if index == 0 { gd = simd_normalize(sunDir * -0.3 + V3(0.75, 0.35, -0.55)) }
        let h = r.float()
        giant = GiantSpec(position: gd * r.range(34000, 42000), radius: r.range(3600, 5200),
                          c1: hsv(h, 0.35, 0.85), c2: hsv(h + 0.06, 0.55, 0.65), c3: hsv(h - 0.05, 0.2, 0.95),
                          ring: r.chance(0.7) || index == 0, ringColor: hsv(h + 0.1, 0.25, 0.9),
                          tilt: V3(r.range(-0.5, 0.5), 0, r.range(-0.5, 0.5)))
    }
    let nh = r.float()
    return SystemSpec(index: index, seed: seed, name: name, sunColor: sunColor, sunDir: sunDir, planets: planets,
                      giant: giant, nebA: hsv(nh, 0.7, 0.8), nebB: hsv(nh + 0.25 + r.range(0, 0.3), 0.6, 0.7),
                      musicRoot: Float(r.int(7)) - 3)
}

func makePlanet(seed: UInt64, biome: Biome, position: V3) -> PlanetSpec {
    var r = RNG(seed: seed)
    var p = PlanetSpec(seed: seed, name: planetName(&r), biome: biome, radius: r.range(520, 700), position: position)
    switch biome {
    case .lush:
        let g = r.range(0.22, 0.36)
        p.hue = g
        p.low = hsv(g, 0.6, 0.5); p.mid = hsv(g + 0.03, 0.55, 0.38); p.high = hsv(g + 0.07, 0.4, 0.33)
        p.rock = hsv(0.08, 0.18, 0.42); p.sand = hsv(0.12, 0.3, 0.82)
        p.sea = hsv(r.range(0.52, 0.58), 0.75, 0.42)
        p.sky = hsv(r.range(0.55, 0.62), 0.55, 0.95); p.horizon = hsv(0.57, 0.22, 1.0)
        p.hasOcean = true; p.seaLevel = r.range(-2, 3)
        p.cloudCover = r.range(0.35, 0.6)
        p.weather = r.pick(["Warm sunshine", "Gentle breeze", "Light rain now and then"])
        p.floraWord = "Lots of trees and flowers"; p.faunaWord = "Lots of friendly creatures"
        p.fauna = 11
    case .desert:
        let h = r.range(0.06, 0.11)
        p.hue = h
        p.low = hsv(h, 0.55, 0.85); p.mid = hsv(h - 0.01, 0.6, 0.72); p.high = hsv(h - 0.02, 0.55, 0.58)
        p.rock = hsv(h - 0.03, 0.55, 0.45); p.peak = hsv(h, 0.4, 0.8)
        p.sky = r.chance(0.5) ? hsv(0.07, 0.35, 0.95) : hsv(0.5, 0.35, 0.92); p.horizon = hsv(0.09, 0.25, 1.0)
        p.dunes = r.range(2.5, 4.5); p.ampMount = r.range(30, 55); p.terrace = r.chance(0.4) ? 7 : 0
        p.cloudCover = 0.12; p.snowLine = 1000; p.polarCaps = false
        p.flora = 0.6; p.fauna = 6; p.fogEnd = 1100
        p.weather = r.pick(["Very hot", "Dusty winds", "Scorching sun"])
        p.floraWord = "A few cacti"; p.faunaWord = "Some tough little creatures"
    case .frozen:
        p.hue = 0.58
        p.low = V3(0.86, 0.9, 0.96); p.mid = V3(0.8, 0.86, 0.94); p.high = V3(0.9, 0.93, 0.98)
        p.rock = hsv(0.6, 0.18, 0.48); p.sand = V3(0.75, 0.8, 0.86)
        p.sky = hsv(0.54, 0.3, 0.95); p.horizon = hsv(0.55, 0.12, 1.0)
        p.hasOcean = r.chance(0.6); p.seaLevel = -6; p.sea = hsv(0.58, 0.6, 0.35)
        p.snowLine = -1000; p.cloudCover = 0.6; p.fogEnd = 700
        p.flora = 0.8; p.fauna = 6
        p.weather = r.pick(["Freezing", "Snowy", "Icy winds"])
        p.floraWord = "Snowy pine forests"; p.faunaWord = "Fluffy cold-weather creatures"
    case .toxic:
        let h = r.range(0.14, 0.22)
        p.hue = h
        p.low = hsv(h, 0.6, 0.6); p.mid = hsv(h - 0.03, 0.55, 0.48); p.high = hsv(h - 0.05, 0.45, 0.4)
        p.rock = hsv(0.8, 0.25, 0.35); p.sand = hsv(h, 0.3, 0.7)
        p.sky = hsv(h + 0.05, 0.5, 0.85); p.horizon = hsv(h, 0.35, 0.95)
        p.hasOcean = true; p.seaLevel = r.range(-4, 0); p.sea = hsv(0.3, 0.8, 0.5)
        p.cloudCover = 0.55; p.cloudTint = hsv(h, 0.25, 1); p.fogEnd = 600; p.snowLine = 1000; p.polarCaps = false
        p.weather = r.pick(["Stinky fog", "Bubbly air", "Green drizzle"])
        p.floraWord = "Giant glowing mushrooms"; p.faunaWord = "Wobbly slimy creatures"
        p.fauna = 9
    case .ocean:
        p.hue = 0.32
        p.low = hsv(0.3, 0.6, 0.55); p.mid = hsv(0.33, 0.55, 0.42); p.high = hsv(0.1, 0.25, 0.5)
        p.rock = hsv(0.08, 0.15, 0.5); p.sand = hsv(0.13, 0.28, 0.93)
        p.sea = hsv(r.range(0.48, 0.52), 0.8, 0.6)
        p.sky = hsv(0.56, 0.5, 1.0); p.horizon = hsv(0.52, 0.2, 1.0)
        p.hasOcean = true; p.seaLevel = r.range(8, 13); p.ampMount = 34
        p.cloudCover = 0.4; p.snowLine = 1000; p.polarCaps = false
        p.weather = r.pick(["Tropical", "Sunny with sea breezes", "Warm and sparkly"])
        p.floraWord = "Palm trees and flowers"; p.faunaWord = "Beach-loving creatures"
        p.fauna = 9
    case .lava:
        p.hue = 0.03
        p.low = hsv(0.02, 0.25, 0.2); p.mid = V3(0.12, 0.11, 0.11); p.high = hsv(0.03, 0.2, 0.24)
        p.rock = hsv(0.05, 0.2, 0.22); p.sand = V3(0.15, 0.12, 0.11); p.peak = V3(0.3, 0.28, 0.27)
        p.sky = hsv(0.03, 0.65, 0.65); p.horizon = hsv(0.06, 0.65, 0.95)
        p.lavaSea = true; p.seaLevel = r.range(-6, -2); p.sea = V3(1.0, 0.35, 0.05)
        p.terrace = r.chance(0.5) ? 6 : 0; p.ampMount = 55
        p.cloudCover = 0.5; p.cloudTint = V3(0.35, 0.3, 0.3); p.snowLine = 1000; p.polarCaps = false
        p.fogEnd = 650; p.flora = 0.7; p.fauna = 3
        p.weather = r.pick(["Boiling hot", "Ash clouds", "Lava rain"])
        p.floraWord = "Glowing crystals"; p.faunaWord = "A few brave fire-creatures"
    case .crystal:
        let h = r.range(0.72, 0.86)
        p.hue = h
        p.low = hsv(h, 0.35, 0.68); p.mid = hsv(h - 0.04, 0.42, 0.55); p.high = hsv(h + 0.05, 0.3, 0.6)
        p.rock = hsv(h - 0.08, 0.3, 0.38); p.sand = hsv(h, 0.15, 0.9); p.peak = V3(0.95, 0.92, 1.0)
        p.sky = hsv(h + 0.1, 0.42, 0.95); p.horizon = hsv(h + 0.14, 0.22, 1.0)
        p.hasOcean = r.chance(0.6); p.seaLevel = -3; p.sea = hsv(h - 0.2, 0.6, 0.6)
        p.terrace = 8; p.cloudCover = 0.35; p.cloudTint = hsv(h, 0.15, 1)
        p.weather = r.pick(["Sparkly", "Crystal hail", "Glittery mist"])
        p.floraWord = "Glowing crystal trees"; p.faunaWord = "Shiny jewel creatures"
        p.fauna = 8
    case .barren:
        p.hue = 0.6
        p.low = V3(0.5, 0.49, 0.5); p.mid = V3(0.42, 0.42, 0.44); p.high = V3(0.55, 0.55, 0.57)
        p.rock = V3(0.35, 0.34, 0.36); p.peak = V3(0.6, 0.6, 0.62)
        p.sky = V3(0.1, 0.11, 0.18); p.horizon = V3(0.25, 0.26, 0.32)
        p.atmo = 0.35; p.cloudCover = 0.0; p.snowLine = 1000; p.polarCaps = false; p.fogEnd = 1800
        p.flora = 0.8; p.fauna = 2
        p.weather = "No air at all"
        p.floraWord = "Just rocks"; p.faunaWord = "Hardly anyone lives here"
    }
    return p
}

// MARK: - Fun words

let CREATURE_ADJ = ["Fluffy", "Wiggly", "Bouncy", "Sparkly", "Snuggly", "Giggly", "Fuzzy", "Puffy", "Twinkly", "Wobbly",
                    "Zippy", "Sleepy", "Grumpy", "Dotty", "Stripy", "Glowy", "Tiny", "Mega", "Soggy", "Noodly"]
let CREATURE_END = ["bun", "let", "oo", "pup", "saur", "ling", "bit", "kin", "zoo", "pop", "nik", "wump"]
let DIETS = ["Moon berries", "Sunbeams", "Pebbles", "Sparkly moss", "Fluffy clouds", "Glow mushrooms", "Starlight",
             "Crunchy leaves", "Rainbow jelly", "Space spaghetti", "Tiny pancakes", "Bubbles"]
let TEMPERS = ["Friendly", "Shy", "Playful", "Sleepy", "Curious", "Giggly", "Brave", "Cuddly", "Very polite"]
