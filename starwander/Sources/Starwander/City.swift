import Foundation
import simd

// Building materials
let CONCRETE: UInt8 = 5
let METAL: UInt8 = 6
let GLASS: UInt8 = 7
let LIGHTB: UInt8 = 8
let WOOD: UInt8 = 9
let CARPET: UInt8 = 10
let PLANTB: UInt8 = 11
let CARPET2: UInt8 = 12
let PAINT: UInt8 = 13
let PAVER: UInt8 = 14

/// A city built by robots. Everything about it is an equation of the blueprint parameters plus ONE progress counter:
/// a block is built when its place in the build order (phase, then height layer, then angle) comes before the counter.
/// Nothing per block is stored, so a city can be any size. It is laid on the sphere, so it follows the planet's curve.
final class CityPlan {
    struct Phase { let name: String; let emoji: String; let start: Int; let end: Int }
    struct Tower { var u: Float; var v: Float; var half: Float; var height: Float; var level: Int }
    struct Hit { var phase: Int; var mat: UInt8 }

    // saved parameters
    let center: V3
    let radius: Float
    let seed: UInt64
    let created: Double
    let bs: Float

    // derived from the parameters
    let up: V3, east: V3, north: V3
    let S: Float                // size scale (1 = a 20 m city)
    private(set) var Rp: Float = 0          // radius of the city's level (planet centre → top of the pad)
    private(set) var outline: [SIMD2<Float>] = []
    private(set) var towers: [Tower] = []
    private(set) var phases: [Phase] = []
    private(set) var road: [V3] = []
    private(set) var depot = V3.zero
    private(set) var qcUV = SIMD2<Float>(0, 0)
    private(set) var roadA = SIMD2<Float>(0, 0), roadB = SIMD2<Float>(0, 0)
    private(set) var virtualJobs = 0
    private(set) var nMine = 0, nCut = 0, nFill = 0, nRoad = 0
    private(set) var qTop: Float = 0, qBottom: Float = 0, hMax: Float = 0, hMin: Float = 0
    let qr: Float
    private(set) var maxH: Float = 0
    let binH: Float
    private var binCount: [[Double]] = Array(repeating: [], count: 7)
    private var binSamples: [[[V3]]] = Array(repeating: [], count: 7)
    private var phaseCount: [Double] = Array(repeating: 0, count: 7)
    private(set) var farKeys: [(PK, Float, Float)] = []
    let farCell: Float
    /// The far mesh sits this much higher, so far paving (one cell below ground) meets the 20 cm near paving.
    let farLift: Float = 0.2
    private var segGrid: [SIMD2<Int32>: [Int32]] = [:]
    private var towerGrid: [SIMD2<Int32>: [Int32]] = [:]
    /// Street-grid lots filled with reusable sections (see Sections.swift).
    private(set) var lots: [Lot] = []
    private var lotGrid: [SIMD2<Int32>: [Int32]] = [:]
    /// Jobs of the city without its sections (cities saved before sections existed were finished at this count).
    private(set) var baseTotal = 0
    private let gridM: Float
    var gridMeters: Float { gridM }
    func hasGridEntry(_ k: SIMD2<Int32>) -> Bool { towerGrid[k] != nil || segGrid[k] != nil || lotGrid[k] != nil }
    let wallH: Float, wallT: Float, postEvery: Float, postW: Float, shellT: Float
    private(set) var depotUV = SIMD2<Float>(0, 0), depotDir = SIMD2<Float>(1, 0)
    private(set) var depotFloor: Float = 0
    private(set) var shape = CityGround(center: .zero, up: V3(0, 1, 0), east: V3(1, 0, 0), north: V3(0, 0, 1), pts: [], siteR: 0, padTop: 0, qc: .zero, qr: 1)
    let room: Float = 8         // rooms are 8 m squares inside the towers
    let floorH: Float = 3

    private let lock = NSLock()
    private var _done = 0
    private var _front: (Int, Int, Float)?
    var done: Int {
        get { lock.lock(); defer { lock.unlock() }; return _done }
        set { lock.lock(); _done = max(0, min(newValue, total)); _front = nil; lock.unlock() }
    }
    private(set) var total = 0
    var finished: Bool { done >= total }

    init(center: V3, radius: Float, seed: UInt64, created: Double, done: Int, planet: PlanetObj, bs: Float, version: Int = CityPlan.version) {
        self.center = center
        self.radius = radius
        self.seed = seed
        self.created = created
        self.bs = bs
        up = simd_normalize(center)
        var e = simd_cross(V3(0, 1, 0), up)
        if simd_length(e) < 0.1 { e = simd_cross(V3(1, 0, 0), up) }
        east = simd_normalize(e)
        north = simd_cross(up, east)
        S = radius / 20
        qr = 7 * S
        binH = max(0.3, min(1.0, S * 0.15))
        gridM = max(4, S * 2)
        wallH = 2.6 * S
        wallT = max(0.2, min(1.0, 0.2 * S))
        postEvery = 2 * S
        postW = max(0.3, min(1.2, 0.3 * S))
        shellT = max(0.2, min(0.5, 0.1 * S))
        farCell = max(0.4, min(1.0, S * 0.1))      // 1 m: storeys (3 m) stay regular far away
        build(planet)
        _done = min(done, total)
        // a city finished before sections existed stays finished
        if version < 2 && done >= Int(Double(baseTotal) * 0.995) { _done = total }
    }

    // MARK: Plan coordinates on the sphere (u, v = distances along the ground from the centre; h = height above the city level)

    @inline(__always) func toPlan(_ p: V3) -> (Float, Float, Float) {
        let r = simd_length(p)
        let d = p / r
        let c = max(-1, min(1, simd_dot(d, up)))
        let th = acos(c)
        let e = simd_dot(d, east), n = simd_dot(d, north)
        let l = sqrt(e * e + n * n)
        if l < 1e-7 { return (0, 0, r - Rp) }
        return (Rp * th * e / l, Rp * th * n / l, r - Rp)
    }

    @inline(__always) func fromPlan(_ u: Float, _ v: Float, _ h: Float) -> V3 {
        let arc = sqrt(u * u + v * v)
        if arc < 1e-6 { return up * (Rp + h) }
        let th = arc / Rp
        let t = (east * u + north * v) / arc
        return (up * cos(th) + t * sin(th)) * (Rp + h)
    }

    func phaseIndex(_ n: Int) -> Int { phases.firstIndex { n < $0.end } ?? phases.count - 1 }

    // MARK: Blueprint

    private func build(_ planet: PlanetObj) {
        let es = planet.edits.sampler()
        Rp = simd_length(center)
        let R = radius
        var pts: [SIMD2<Float>] = (0..<3).map { k in
            let a = Float(k) / 3 * 2 * .pi + .pi / 2
            return SIMD2(cos(a) * R, sin(a) * R)
        }
        var tp: [(SIMD2<Float>, Int)] = pts.map { ($0, 0) }
        for level in 1...3 {
            var next: [SIMD2<Float>] = []
            for i in 0..<pts.count {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                let d = b - a
                let p1 = a + d / 3, p2 = a + d * 2 / 3
                let m = (p1 + p2) / 2
                let nrm = SIMD2<Float>(d.y, -d.x) / simd_length(d)
                let apex = m + nrm * simd_length(d) / 3 * sqrt(3) / 2
                next += [a, p1, apex, p2]
                tp.append((apex, level))
            }
            pts = next
        }
        outline = pts
        shape = CityGround(center: center, up: up, east: east, north: north, pts: pts, siteR: R * 1.02, padTop: 0, qc: .zero, qr: 1)
        func natural(_ u: Float, _ v: Float) -> Float {
            let d = simd_normalize(fromPlan(u, v, 0))
            return planet.natR(d, es) - Rp
        }
        // the city level: average ground inside the snowflake, kept above any sea
        var sum: Float = 0, cnt: Float = 0
        let st = max(2, R / 30)
        for gy in stride(from: -R, through: R, by: st) { for gx in stride(from: -R, through: R, by: st) where shape.inside(SIMD2(gx, gy)) {
            sum += natural(gx, gy); cnt += 1
        } }
        var lift = cnt > 0 ? (sum / cnt).rounded() + 0.2 : 0.2
        if planet.hasSea { lift = max(lift, planet.seaR + 1.5 - Rp) }
        Rp += lift

        // ground work volumes (pure formula; one ground job = a 10-block scoop)
        let qDir = SIMD2<Float>(1, 0.35) / simd_length(SIMD2<Float>(1, 0.35))
        let qc = qDir * (R + 16 * S)
        qcUV = qc
        let scoop = bs * bs * bs * 10
        let sa = max(0.5, R / 60)
        var vm: Float = 0
        qTop = -.infinity; qBottom = .infinity
        for b in stride(from: -qr, through: qr, by: sa) { for a in stride(from: -qr, through: qr, by: sa) where a * a + b * b <= qr * qr {
            let g = natural(qc.x + a, qc.y + b)
            let dep = CityGround.bowl(sqrt(a * a + b * b), qr) * S
            vm += dep * sa * sa
            qTop = max(qTop, g); qBottom = min(qBottom, g - dep)
        } }
        var vc: Float = 0, vf: Float = 0
        hMax = 0; hMin = 0
        for b in stride(from: -R, through: R, by: sa) { for a in stride(from: -R, through: R, by: sa) where shape.inside(SIMD2(a, b)) {
            let g = natural(a, b)
            if g > 0 { vc += g * sa * sa } else { vf += -g * sa * sa }
            vf += 0.3 * sa * sa
            hMax = max(hMax, g); hMin = min(hMin, g)
        } }
        let roadStart = qDir * (R * 0.55)
        let roadEnd = qc * (R + 9 * S) / (R + 16 * S)
        roadA = roadStart; roadB = roadEnd
        let L = simd_length(roadEnd - roadStart)
        road = stride(from: Float(0), through: L, by: max(3, S)).map { s in
            let q = roadStart + (roadEnd - roadStart) * (s / L)
            return fromPlan(q.x, q.y, max(0, natural(q.x, q.y)) + 0.2)
        }
        nMine = Int(vm / scoop); nCut = Int(vc / scoop); nFill = Int(vf / scoop); nRoad = max(1, Int(L * 1.8 * 0.1 / scoop))
        virtualJobs = nMine + nCut + nFill + nRoad
        depotUV = SIMD2<Float>(qc.x * 0.8 - qDir.y * 7 * S, qc.y * 0.8 + qDir.x * 7 * S)
        depotDir = qDir
        depotFloor = natural(depotUV.x, depotUV.y)
        depot = fromPlan(depotUV.x, depotUV.y, depotFloor)

        // towers on every tip (height by fractal level) plus the centre tower
        towers = [Tower(u: 0, v: 0, half: 3 * S, height: (18 * S / floorH).rounded() * floorH, level: -1)]
        for (p, lvl) in tp {
            let q = p - simd_normalize(p) * (lvl <= 1 ? 1.6 : (lvl == 2 ? 1.0 : 0.6)) * S
            let (half, ht): (Float, Float) = lvl <= 1 ? (1.5 * S, 10 * S) : (lvl == 2 ? (1.0 * S, 6 * S) : (0.6 * S, 3.5 * S))
            towers.append(Tower(u: q.x, v: q.y, half: half, height: max(floorH, (ht / floorH).rounded() * floorH), level: lvl))
        }
        maxH = towers.map { $0.height }.max()! + 1.5 * S
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let lo = simd_min(a, b) - wallT - 1, hi = simd_max(a, b) + wallT + 1
            for gy in Int32(floor(lo.y / gridM))...Int32(floor(hi.y / gridM)) { for gx in Int32(floor(lo.x / gridM))...Int32(floor(hi.x / gridM)) {
                segGrid[SIMD2(gx, gy), default: []].append(Int32(i))
            } }
        }
        for (i, t) in towers.enumerated() {
            let lo = SIMD2(t.u, t.v) - t.half - 0.5 * S - 1, hi = SIMD2(t.u, t.v) + t.half + 0.5 * S + 1
            for gy in Int32(floor(lo.y / gridM))...Int32(floor(hi.y / gridM)) { for gx in Int32(floor(lo.x / gridM))...Int32(floor(hi.x / gridM)) {
                towerGrid[SIMD2(gx, gy), default: []].append(Int32(i))
            } }
        }

        // street-grid lots with reusable sections
        lots = makeLots(roadA: roadA, roadB: roadB)
        for (i, l) in lots.enumerated() {
            let e = max(l.hx, l.hy) * 1.42 + 2.5
            for gy in Int32(floor((l.c.y - e) / gridM))...Int32(floor((l.c.y + e) / gridM)) { for gx in Int32(floor((l.c.x - e) / gridM))...Int32(floor((l.c.x + e) / gridM)) {
                lotGrid[SIMD2(gx, gy), default: []].append(Int32(i))
            } }
        }

        // count the blocks of every (phase, height layer) by sampling, and keep a few work spots per layer for the drones
        let nb = Int(maxH / binH) + 3
        for k in 2..<7 { binCount[k] = Array(repeating: 0, count: nb); binSamples[k] = Array(repeating: [], count: nb) }
        let blockVol = Double(bs * bs * bs)
        var farSet: [PK: (Float, Float)] = [:]
        let farChunk = farCell * 32
        var sampleN = 0
        func addSample(_ u: Float, _ v: Float, _ h: Float, _ vol: Double, phases ok: ClosedRange<Int>) {
            guard let hit = query(u, v, h, minT: 0), ok.contains(hit.phase) else { return }
            let b = max(0, min(nb - 1, Int(h / binH)))
            binCount[hit.phase][b] += vol / blockVol
            sampleN += 1
            let k = binSamples[hit.phase][b].count
            if k < 12 { binSamples[hit.phase][b].append(fromPlan(u, v, h)) }
            else if sampleN % 37 == 0 { binSamples[hit.phase][b][sampleN % 12] = fromPlan(u, v, h) }
            if hit.phase <= 4 || hit.mat == LIGHTB {
                let fk = PK(i: Int32(floor(u / farChunk)), j: Int32(floor(v / farChunk)), k: Int32(floor(h / farChunk)))
                let r = farSet[fk] ?? (h, h)
                farSet[fk] = (min(r.0, h), max(r.1, h))
                if hit.mat == PAVER {                       // far paving sits in the cell below the ground line
                    let fb = PK(i: fk.i, j: fk.j, k: -1)
                    let rb = farSet[fb] ?? (-farCell, 0)
                    farSet[fb] = (min(rb.0, -farCell), max(rb.1, 0))
                }
            }
        }
        let ss = max(bs, min(0.5, R / 800))
        // walls
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let d = b - a, len = simd_length(d), t = d / len
            let n = SIMD2<Float>(-t.y, t.x)
            for s in stride(from: Float(0), to: len, by: ss) { for h in stride(from: Float(0), to: wallH + 0.3 * S, by: ss) {
                for w in stride(from: -wallT / 2, through: wallT / 2, by: max(ss, wallT)) {
                    let q = a + t * s + n * w
                    addSample(q.x, q.y, h, Double(ss * ss * min(wallT, ss)), phases: 3...6)
                }
            } }
        }
        // towers: outer shell finely, inside coarsely
        for t in towers {
            let side = t.half * 2
            for k in 0..<4 {
                for s in stride(from: Float(0), to: side, by: ss) { for h in stride(from: Float(0), to: t.height + 1.2 * S, by: ss) {
                    let a = -t.half + s
                    let off = t.half - shellT / 2
                    let (du, dv): (Float, Float) = k == 0 ? (a, -off) : k == 1 ? (off, a) : k == 2 ? (-a, off) : (-off, -a)
                    addSample(t.u + du, t.v + dv, h, Double(ss * ss * shellT), phases: 3...6)
                } }
            }
            for a in stride(from: -t.half - 0.2 * S, to: t.half + 0.2 * S, by: ss) { for b in stride(from: -t.half - 0.2 * S, to: t.half + 0.2 * S, by: ss) {
                for h in stride(from: t.height, to: t.height + 1.0 * S, by: ss) { addSample(t.u + a, t.v + b, h, Double(ss * ss * ss), phases: 3...6) }
            } }
            let ci: Float = t.half > 10 ? 1.0 : 0.25
            for a in stride(from: -t.half + shellT, to: t.half - shellT, by: ci) { for b in stride(from: -t.half + shellT, to: t.half - shellT, by: ci) {
                for h in stride(from: Float(0), to: t.height, by: min(ci, 0.25)) {
                    addSample(t.u + a, t.v + b, h, Double(ci * ci * min(ci, 0.25)), phases: 5...6)
                }
            } }
        }
        // plaza paving
        let ps = max(ss, R / 400)
        for b in stride(from: -R, through: R, by: ps) { for a in stride(from: -R, through: R, by: ps) {
            addSample(a, b, 0.1, Double(ps * ps * 0.2), phases: 2...2)
        } }
        // depot
        for s in stride(from: Float(-3 * S), to: 3 * S, by: ss) { for w in stride(from: Float(-2.2 * S), to: 2.2 * S, by: ss) {
            let q = depotUV + depotDir * s + SIMD2(-depotDir.y, depotDir.x) * w
            for h in stride(from: depotFloor - 0.3, to: depotFloor + 3.3 * S, by: max(ss, 0.3)) {
                addSample(q.x, q.y, h, Double(ss * ss * max(ss, 0.3)), phases: 2...2)
            }
        } }
        let before = (2..<7).reduce(0.0) { $0 + binCount[$1].reduce(0, +) }
        baseTotal = virtualJobs + Int(before)
        // sections: jittered samples through each lot (the jitter keeps thin parts counted fairly)
        let ci: Float = 2
        for l in lots {
            let ext = max(l.hx, l.hy) + 2
            let t = SIMD2(-l.n.y, l.n.x)
            var i = 0
            for b in stride(from: -ext, to: ext, by: ci) { for a in stride(from: -ext, to: ext, by: ci) {
                for hh in stride(from: Float(0), to: l.top, by: ci) {
                    i += 1
                    let ja = hashF(i, l.seed, 1, seed) * ci, jb = hashF(i, l.seed, 2, seed) * ci, jh = hashF(i, l.seed, 3, seed) * ci
                    let q = l.c + t * (a + ja) - l.n * (b + jb)
                    addSample(q.x, q.y, hh + jh, Double(ci * ci * ci), phases: 3...6)
                }
            } }
            // a fine layer at the ground for lawns, water and paths
            for b in stride(from: -ext, to: ext, by: 1) { for a in stride(from: -ext, to: ext, by: 1) {
                let q = l.c + t * a - l.n * b
                addSample(q.x, q.y, 0.12, 0.25, phases: 2...2)
            } }
        }
        farKeys = farSet.map { ($0.key, $0.value.0, $0.value.1) }

        let names = [("Mining", "⛏️"), ("Infrastructure", "🛤️"), ("Logistics", "📦"), ("Frame", "🏗️"), ("Shell", "🧱"), ("Interior", "🪜"), ("Furnishing", "💡")]
        phases.append(Phase(name: names[0].0, emoji: names[0].1, start: 0, end: nMine))
        phases.append(Phase(name: names[1].0, emoji: names[1].1, start: nMine, end: virtualJobs))
        var start = virtualJobs
        for k in 2..<7 {
            phaseCount[k] = binCount[k].reduce(0, +)
            let n = max(1, Int(phaseCount[k]))
            phaseCount[k] = Double(n)
            phases.append(Phase(name: names[k].0, emoji: names[k].1, start: start, end: start + n))
            start += n
        }
        total = start
    }

    // MARK: The building equation

    /// What the finished city has at plan coordinates (u, v, h), and the phase that builds it.
    /// `minT` thickens thin parts so the coarse far-away version doesn't lose them.
    func query(_ u: Float, _ v: Float, _ h: Float, minT: Float) -> Hit? {
        if h < (minT > 0.5 ? -minT : -0.4) || h > maxH + 1 { return nil }
        let gk = SIMD2<Int32>(Int32(floor(u / gridM)), Int32(floor(v / gridM)))
        if let list = towerGrid[gk] {
            for ti in list {
                let t = towers[Int(ti)]
                let du = u - t.u, dv = v - t.v
                let m = max(abs(du), abs(dv))
                if m > t.half + 0.35 * S { continue }
                if let hit = tower(t, du, dv, m, h, minT) { return hit }
                if m <= t.half && h < t.height + 0.3 * S { return nil }      // empty space inside a tower
            }
        }
        if let list = lotGrid[gk] {
            for li in list { if let hit = lotHit(lots[Int(li)], u, v, h, minT) { return hit } }
        }
        if h < wallH + 0.35 * S, let list = segGrid[gk] {
            let q = SIMD2(u, v)
            for si in list {
                let a = outline[Int(si)], b = outline[(Int(si) + 1) % outline.count]
                let ab = b - a
                let len2 = simd_dot(ab, ab)
                let t = max(0, min(1, simd_dot(q - a, ab) / len2))
                let dist = simd_length(q - (a + ab * t))
                let wT = max(wallT, minT)
                if dist > wT / 2 + 0.3 * S { continue }
                let s = t * sqrt(len2)
                if h >= wallH && h < wallH + 0.3 * S && Int(si) % 2 == 0 && s < max(0.3 * S, minT) && dist < 0.3 * S { return Hit(phase: 6, mat: LIGHTB) }
                if dist > wT / 2 || h >= wallH { continue }
                let post = s.truncatingRemainder(dividingBy: postEvery) < max(postW, minT)
                if post || h > wallH - max(0.3 * S, minT) { return Hit(phase: 3, mat: METAL) }
                let window = h > 0.42 * wallH && h < 0.65 * wallH && Int(s / postEvery) % 2 == 0
                return Hit(phase: 4, mat: window ? GLASS : CONCRETE)
            }
        }
        // plaza paving over the whole city (flat stone tiles on the city grid)
        // far away the paving is one cell just below the ground line; the far mesh is lifted 0.2 m so its top meets the near paving
        if (minT > 0.5 ? (h < 0 && h >= -minT) : (h >= 0 && h < 0.2)) && shape.inside(SIMD2(u, v)) { return Hit(phase: 2, mat: groundMat(u, v, far: minT > 0.5)) }
        // depot hall
        let dq = SIMD2(u, v) - depotUV
        let a = simd_dot(dq, depotDir), b = simd_dot(dq, SIMD2(-depotDir.y, depotDir.x))
        let hl = 3 * S, hw = 2.2 * S
        let dh = h - depotFloor
        if abs(a) <= hl + 0.2 * S && abs(b) <= hw + 0.2 * S && dh >= -0.3 && dh < 3.3 * S {
            if dh < 0 { return Hit(phase: 2, mat: CONCRETE) }
            if dh >= 3 * S { return Hit(phase: 2, mat: METAL) }
            if abs(a) > hl || abs(b) > hw { return nil }
            let wall = abs(a) > hl - max(0.25, minT) || abs(b) > hw - max(0.25, minT)
            if wall && !(a > hl - 0.5 && abs(b) < 1.0 * S && dh < 2.2 * S) { return Hit(phase: 2, mat: METAL) }
        }
        return nil
    }

    /// One tower: frame, glass-banded shell with doors and a roof, and inside: a stair core with a spiral
    /// staircase, rooms with doorways, carpeted floors, furniture and lights.
    private func tower(_ t: Tower, _ du: Float, _ dv: Float, _ m: Float, _ h: Float, _ minT: Float) -> Hit? {
        let top = t.height
        let sT = max(shellT, minT)
        if h >= top + 0.3 * S && h < top + 0.9 * S && m < 0.3 * S { return Hit(phase: 6, mat: LIGHTB) }      // beacon
        if h >= top && h < top + 0.3 * S && m <= t.half + 0.2 * S { return Hit(phase: 4, mat: METAL) }       // roof
        if h >= top || m > t.half || h < 0 { return nil }
        let colW = max(0.3, min(1.5, 0.2 * S), minT)
        if abs(du) > t.half - colW && abs(dv) > t.half - colW { return Hit(phase: 3, mat: METAL) }           // corner columns
        let lvl = floor(h / floorH)
        let fh = h - lvl * floorH                       // height above this storey's floor
        if m > t.half - sT {                            // outer shell
            let along = abs(du) > abs(dv) ? abs(dv) : abs(du)
            if h < 2.6 && along < max(1.2, minT) { return nil }                                             // ground-floor doors
            if fh > floorH - max(0.2, minT) && h > 1 { return Hit(phase: 3, mat: METAL) }                    // ring beam at each storey
            return Hit(phase: 4, mat: (fh > 0.9 && fh < 2.3 && h > 2.6) ? GLASS : CONCRETE)                  // window band per storey
        }
        let coreH: Float = t.half >= 4 ? 2.4 : 0
        let inCore = coreH > 0 && abs(du) < coreH && abs(dv) < coreH
        if minT > 0.5 {                                 // far view: only the floor slabs inside
            // a cell shows a slab if a storey's floor level falls inside it, so every storey shows exactly once
            let lo = h - minT * 0.5
            let L = ceil(lo / floorH) * floorH
            return (!inCore && L < lo + minT && L > 0) ? Hit(phase: 3, mat: CONCRETE) : nil
        }
        let inner = t.half - sT
        // floor slab (top of each storey's floor), with a hole for the stair core
        if fh < 0.2 && !inCore {
            // carpet tops, a different colour for each room
            if fh > 0.1 {
                let rx = Int(floor((du + inner) / room)), ry = Int(floor((dv + inner) / room))
                return Hit(phase: 5, mat: (rx + ry + Int(lvl)) % 2 == 0 ? CARPET : CARPET2)
            }
            return Hit(phase: 3, mat: CONCRETE)         // the concrete slab goes in with the frame
        }
        if fh > floorH - 0.2 && !inCore { return nil }  // space under the next floor slab (slab belongs to the storey above)
        // stair core: walls with a doorway on each storey, a central pillar and a spiral staircase
        if inCore {
            let cm = max(abs(du), abs(dv))
            let r = sqrt(du * du + dv * dv)
            if cm > coreH - 0.2 {
                if fh < 2.2 && du < 0 && abs(dv) < 0.7 { return nil }                                       // doorway (where the stairs start)
                return Hit(phase: 5, mat: PAINT)
            }
            if r < 0.35 { return Hit(phase: 5, mat: METAL) }                                                 // pillar
            if r < coreH - 0.3 {
                let ang = (atan2(dv, du) + .pi) / (2 * .pi)                                                 // 0...1, one turn per storey
                let stepH = ang * floorH
                var dh = fh - stepH
                if dh < -floorH / 2 { dh += floorH }
                if dh >= -0.2 && dh < 0 { return Hit(phase: 5, mat: WOOD) }                                // the stair treads
            }
            return nil
        }
        // room walls on an 8 m grid, with doorways in the middle of each wall
        let gx = (du + inner).truncatingRemainder(dividingBy: room), gy = (dv + inner).truncatingRemainder(dividingBy: room)
        let onX = gx < 0.15 && du > -inner + 1, onY = gy < 0.15 && dv > -inner + 1
        if (onX || onY) && fh < floorH - 0.2 {
            let other = onX ? gy : gx
            if fh < 2.2 && other > room / 2 - 0.6 && other < room / 2 + 0.6 { return nil }                  // doorway
            return Hit(phase: 5, mat: PAINT)
        }
        // furniture in each room (real sizes): a table, a bed and a plant; a light in the ceiling
        let cx = gx - room / 2, cy = gy - room / 2
        let rx = Int(floor((du + inner) / room)), ry = Int(floor((dv + inner) / room))
        let kind = (rx * 7 + ry * 3 + Int(lvl)) % 3
        if fh > floorH - 0.5 && fh < floorH - 0.25 && abs(cx) < 0.25 && abs(cy) < 0.25 { return Hit(phase: 6, mat: LIGHTB) }
        if fh >= 0.2 && fh < 0.95 {
            if abs(cx) < 0.6 && abs(cy) < 0.4 && fh > 0.85 { return Hit(phase: 6, mat: WOOD) }              // table top
            if abs(abs(cx) - 0.5) < 0.06 && abs(abs(cy) - 0.3) < 0.06 { return Hit(phase: 6, mat: WOOD) }   // table legs
            if kind != 1 && cx > 1.2 && cx < 3.2 && cy > 1.8 && cy < 2.9 && fh < 0.65 {                     // bed
                return Hit(phase: 6, mat: fh > 0.5 ? CARPET2 : WOOD)
            }
            if kind != 2 && cx < -2.6 && cx > -3.1 && cy < -2.6 && cy > -3.1 && fh < 0.5 { return Hit(phase: 6, mat: WOOD) }  // plant pot
        }
        if kind != 2 && fh >= 0.5 && fh < 1.4 && abs(cx + 2.85) < 0.3 && abs(cy + 2.85) < 0.3 { return Hit(phase: 6, mat: PLANTB) }  // plant
        return nil
    }

    /// The work front: (phase, height layer, angle fraction) the counter has reached.
    func front() -> (Int, Int, Float) {
        lock.lock()
        if let f = _front { lock.unlock(); return f }
        let n = _done
        lock.unlock()
        let f = front(at: n)
        lock.lock(); if _done == n { _front = f }; lock.unlock()
        return f
    }

    func front(at n: Int) -> (Int, Int, Float) {
        var d = Double(n - virtualJobs)
        if d < 0 { return (1, 0, 0) }
        for k in 2..<7 {
            if d >= phaseCount[k] { d -= phaseCount[k]; continue }
            for (b, c) in binCount[k].enumerated() {
                if d < c { return (k, b, Float(d / max(c, 1))) }
                d -= c
            }
            return (k + 1, 0, 0)
        }
        return (7, 0, 0)
    }

    @inline(__always) func built(_ phase: Int, _ h: Float, _ u: Float, _ v: Float, _ f: (Int, Int, Float)) -> Bool {
        if phase < f.0 { return true }
        if phase > f.0 { return false }
        let b = Int(max(0, h) / binH)
        if b != f.1 { return b < f.1 }
        return (atan2(v, u) + .pi) / (2 * .pi) < f.2
    }

    /// The material the robots have put at this block so far (nil = not part of the city, or not built yet).
    func mat(_ c: SIMD3<Int32>) -> UInt8? {
        let p = (V3(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * bs
        let (u, v, h) = toPlan(p)
        if h < -0.5 || h > maxH + 1 || u * u + v * v > (radius + 30 * S) * (radius + 30 * S) { return nil }
        guard let hit = query(u, v, h, minT: 0) else { return nil }
        return built(hit.phase, h, u, v, front()) ? hit.mat : nil
    }

    /// Coarse version for the far-away view (cells of `cell` metres).
    func farMat(_ p: V3, cell: Float, front f: (Int, Int, Float)) -> UInt8? {
        let (u, v, h) = toPlan(p)
        if h < -cell || h > maxH + 1 { return nil }
        guard let hit = query(u, v, h, minT: cell), hit.phase <= 4 || hit.mat == LIGHTB else { return nil }
        return built(hit.phase, h, u, v, f) ? hit.mat : nil
    }

    func contains(_ c: SIMD3<Int32>) -> Bool {
        let p = (V3(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * bs
        let (u, v, h) = toPlan(p)
        return query(u, v, h, minT: 0) != nil
    }

    /// Could this 10 cm chunk contain any building?
    func mayTouch(_ c: CK) -> Bool {
        let cm = bs * 32
        let p = (V3(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * cm
        let (u, v, h) = toPlan(p)
        if sqrt(u * u + v * v) > radius + 30 * S + cm || h < -cm - 1 || h > maxH + cm + 2 { return false }
        let gk = SIMD2<Int32>(Int32(floor(u / gridM)), Int32(floor(v / gridM)))
        let reach = Int32(ceil(cm / gridM)) + 1
        for dy in -reach...reach { for dx in -reach...reach {
            let k = SIMD2(gk.x + dx, gk.y + dy)
            if towerGrid[k] != nil || segGrid[k] != nil || lotGrid[k] != nil { return true }
        } }
        if abs(h) < cm && shape.inside(SIMD2(u, v)) { return true }              // the plaza and streets
        return simd_length(SIMD2(u, v) - depotUV) < 6 * S + cm
    }

    /// Height band (above the city level) touched between two progress values.
    func heightBand(from a: Int, to b: Int) -> (Float, Float) {
        let fa = front(at: a), fb = front(at: b)
        if fa.0 != fb.0 { return (-1, maxH + 2) }
        return (Float(fa.1) * binH - binH, Float(fb.1 + 1) * binH + binH)
    }

    /// Where drone number i should be working right now.
    func workPoint(_ i: Int, _ t: Float) -> V3 {
        let n = done
        if n < virtualJobs {
            let gs = groundState()
            let h1 = hashF(i, Int(t), 1, seed), h2 = hashF(i, Int(t), 2, seed)
            let a = h1 * 2 * .pi
            if n < nMine {
                let q = qcUV + SIMD2(cos(a), sin(a)) * sqrt(h2) * qr * 0.9
                return fromPlan(q.x, q.y, gs.mineFront.isFinite ? gs.mineFront : qTop)
            }
            let r = sqrt(h2) * radius * 0.8
            let h = gs.cutFront.isFinite ? gs.cutFront : (gs.fillFront.isFinite ? gs.fillFront : 0)
            return fromPlan(cos(a) * r, sin(a) * r, min(h, 2))
        }
        let f = front()
        guard f.0 < 7 else { return fromPlan(0, 0, maxH) }
        var b = f.1
        while b >= 0 && binSamples[f.0][b].isEmpty { b -= 1 }
        guard b >= 0 else { return fromPlan(0, 0, Float(f.1) * binH) }
        let list = binSamples[f.0][b]
        return list[(i + Int(t * 0.7)) % list.count]
    }

    // MARK: Ground

    func groundState() -> CityGround {
        var g = CityGround(center: center, up: up, east: east, north: north, pts: outline, siteR: radius * 1.02, padTop: 0, qc: qcUV, qr: qr)
        g.plan = (Rp, S)
        g.roadA = roadA; g.roadB = roadB
        let n = done
        func frac(_ x: Int, _ size: Int) -> Float { size <= 0 ? 1 : Float(min(max(0, x), size)) / Float(size) }
        let fm = frac(n, nMine)
        if fm >= 1 { g.mineDone = true } else if fm > 0 { g.mineFront = qTop - fm * (qTop - qBottom) }
        let n2 = n - nMine
        let fc = frac(n2, nCut), ff = frac(n2 - nCut, nFill), fr = frac(n2 - nCut - nFill, nRoad)
        if fc >= 1 { g.cutDone = true } else if fc > 0 { g.cutFront = hMax - fc * hMax }
        if ff >= 1 { g.fillDone = true } else if ff > 0 { g.fillFront = hMin - ff * hMin }
        g.roadProgress = fr
        return g
    }

    // MARK: Saving (parameters + progress only)

    /// 2 = with street-grid sections.
    static let version = 2
    struct Record: Codable { var center: [Float]; var radius: Float; var seed: UInt64; var created: Double; var done: Int; var version: Int? }
    var record: Record { Record(center: [center.x, center.y, center.z], radius: radius, seed: seed, created: created, done: done, version: CityPlan.version) }
}

/// The city's effect on the ground, as maths: the quarry bowl and the levelled pad, following the robots' work front.
struct CityGround {
    var center: V3, up: V3, east: V3, north: V3
    var pts: [SIMD2<Float>]
    var siteR: Float
    var padTop: Float
    var qc: SIMD2<Float>, qr: Float
    var plan: (Rp: Float, S: Float) = (0, 1)
    var mineFront: Float = .infinity, mineDone = false
    var cutFront: Float = .infinity, cutDone = false
    var fillFront: Float = -.infinity, fillDone = false
    var roadA = SIMD2<Float>(0, 0), roadB = SIMD2<Float>(0, 0)
    var roadProgress: Float = 0

    static func bowl(_ dist: Float, _ qr: Float) -> Float { 5 * (1 - dist * dist / (qr * qr)) + 1 }

    static func segDist(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let ab = b - a
        let t = max(0, min(1, simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-6)))
        return simd_length(p - (a + ab * t))
    }

    func inside(_ q: SIMD2<Float>) -> Bool {
        let r = simd_length(q)
        if r > siteR { return false }
        if r < siteR * 0.55 { return true }
        var c = false
        var j = pts.count - 1
        for i in 0..<pts.count {
            let a = pts[i], b = pts[j]
            if (a.y > q.y) != (b.y > q.y) && q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { c.toggle() }
            j = i
        }
        return c
    }

    @inline(__always) func uv(_ d: V3) -> SIMD2<Float> {
        let c = max(-1, min(1, simd_dot(d, up)))
        let th = acos(c)
        let e = simd_dot(d, east), n = simd_dot(d, north)
        let l = sqrt(e * e + n * n)
        if l < 1e-7 { return .zero }
        return SIMD2(e, n) / l * (plan.Rp * th)
    }

    /// Change to the natural ground radius `natR` in direction `d`.
    func adjust(_ d: V3, _ natR: Float) -> Float {
        if simd_dot(d, up) < cos(min(3, (siteR + 60 * plan.S) / max(plan.Rp, 1))) { return 0 }
        let q = uv(d)
        let h = natR - plan.Rp
        let qd = simd_length(q - qc)
        if qd < qr && (mineDone || mineFront.isFinite) {
            let bottom = h - CityGround.bowl(qd, qr) * plan.S
            let s = mineDone ? bottom : max(bottom, min(h, mineFront))
            return s - h
        }
        if (cutDone || cutFront.isFinite || fillDone || fillFront.isFinite) && inside(q) {
            var s = h
            if h > 0 { s = cutDone ? 0 : max(0, min(h, cutFront)) }
            if s < 0 { s = fillDone ? 0 : max(s, min(0, fillFront)) }
            return s - h
        }
        return 0
    }

    /// True where the top of the ground is concrete (finished pad, or road built so far).
    func paved(_ d: V3, _ natR: Float) -> Bool {
        if simd_dot(d, up) < cos(min(3, (siteR + 60 * plan.S) / max(plan.Rp, 1))) { return false }
        let q = uv(d)
        if fillDone && inside(q) { return true }
        if roadProgress > 0 {
            let ab = roadB - roadA
            let t = simd_dot(q - roadA, ab) / max(simd_dot(ab, ab), 1e-6)
            if t >= 0 && t <= roadProgress && CityGround.segDist(q, roadA, roadB) < 0.9 * max(1, plan.S * 0.5) && !inside(q) { return true }
        }
        return false
    }
}

// MARK: - Meshes on the city's own grid (straight walls that follow the planet's curve)

/// A chunk of 32³ cells on the city grid.
struct PK: Hashable { var i: Int32; var j: Int32; var k: Int32 }

func buildingColor(_ m: UInt8) -> V3 {
    switch m {
    case CONCRETE: return V3(0.62, 0.62, 0.65)
    case METAL: return V3(0.16, 0.18, 0.22)
    case GLASS: return V3(0.18, 0.42, 0.62)
    case LIGHTB: return V3(1, 1, 1)
    case WOOD: return V3(0.5, 0.32, 0.18)
    case CARPET: return V3(0.55, 0.14, 0.17)
    case CARPET2: return V3(0.18, 0.3, 0.55)
    case PLANTB: return V3(0.16, 0.5, 0.18)
    case PAINT: return V3(0.86, 0.83, 0.76)
    case PAVER: return V3(0.7, 0.66, 0.6)
    case ASPHALT: return V3(0.2, 0.2, 0.22)
    case BRICK, GRASSB, SOLAR, ROOFTILE, STONE, WATERB: return V3(0.92, 0.92, 0.92)   // colour is in the texture
    case FACADE1: return V3(0.9, 0.82, 0.62)
    case FACADE2: return V3(0.58, 0.7, 0.55)
    case FACADE3: return V3(0.82, 0.47, 0.33)
    case FACADE4: return V3(0.45, 0.56, 0.7)
    default: return V3(0.5, 0.5, 0.5)
    }
}

extension CityPlan {
    /// Builds the visible faces of one city-grid chunk with cells of `cell` metres.
    /// Positions are relative to `origin(k, cell)`. `solidGround` says where the ground is (hidden faces).
    func planMesh(_ key: PK, cell: Float, far: Bool, solidGround: (V3) -> Bool) -> VoxMesh {
        let CS = 32, P = 34
        var pad = [UInt8](repeating: 0, count: P * P * P)
        let f = front()
        let i0 = Float(key.i) * 32, j0 = Float(key.j) * 32, k0 = Float(key.k) * 32
        var any = false
        for zi in 0..<P { for yi in 0..<P { for xi in 0..<P {
            let u = (i0 + Float(xi) - 0.5) * cell, v = (j0 + Float(yi) - 0.5) * cell, h = (k0 + Float(zi) - 0.5) * cell
            if let hit = query(u, v, h, minT: far ? cell : 0), (!far || hit.phase <= 4 || hit.mat == LIGHTB), built(hit.phase, h, u, v, f) {
                pad[zi * P * P + yi * P + xi] = hit.mat
                if xi > 0 && yi > 0 && zi > 0 && xi < P - 1 && yi < P - 1 && zi < P - 1 { any = true }
            } else if h < 0.5 * cell, solidGround(fromPlan(u, v, h)) {
                pad[zi * P * P + yi * P + xi] = 255
            }
        } } }
        var out = VoxMesh()
        if !any { return out }
        let o = origin(key, cell)
        // local axes of this chunk (good enough over a few metres)
        let cu = (i0 + 16) * cell, cv = (j0 + 16) * cell, ch = (k0 + 16) * cell
        let pc = fromPlan(cu, cv, ch)
        let ax = simd_normalize(fromPlan(cu + 1, cv, ch) - pc), ay = simd_normalize(fromPlan(cu, cv + 1, ch) - pc), az = simd_normalize(pc)
        let dirs: [(SIMD3<Int>, V3, [V3])] = [
            (SIMD3(1, 0, 0), ax, [V3(1, 0, 0), V3(1, 1, 0), V3(1, 1, 1), V3(1, 0, 1)]),
            (SIMD3(-1, 0, 0), -ax, [V3(0, 0, 0), V3(0, 0, 1), V3(0, 1, 1), V3(0, 1, 0)]),
            (SIMD3(0, 1, 0), ay, [V3(0, 1, 0), V3(0, 1, 1), V3(1, 1, 1), V3(1, 1, 0)]),
            (SIMD3(0, -1, 0), -ay, [V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1)]),
            (SIMD3(0, 0, 1), az, [V3(0, 0, 1), V3(1, 0, 1), V3(1, 1, 1), V3(0, 1, 1)]),
            (SIMD3(0, 0, -1), -az, [V3(0, 0, 0), V3(0, 1, 0), V3(1, 1, 0), V3(1, 0, 0)]),
        ]
        @inline(__always) func solidAt(_ x: Int, _ y: Int, _ z: Int) -> Bool {
            if x < 0 || y < 0 || z < 0 || x >= P || y >= P || z >= P { return false }
            let q = pad[z * P * P + y * P + x]
            return q != AIR && q != GLASS && q != LIGHTB
        }
        for z in 0..<CS { for y in 0..<CS { for x in 0..<CS {
            let m = pad[(z + 1) * P * P + (y + 1) * P + (x + 1)]
            if m == AIR || m == 255 { continue }
            for (n, nw, corners) in dirs {
                let nb = pad[(z + 1 + n.z) * P * P + (y + 1 + n.y) * P + (x + 1 + n.x)]
                if nb != AIR && !(nb == GLASS && m != GLASS) { continue }
                var cs = corners
                // keep faces counter-clockwise when seen from outside (in plan space)
                let a = cs[0], b = cs[1], c = cs[2]
                if simd_dot(simd_cross(b - a, c - a), V3(Float(n.x), Float(n.y), Float(n.z))) < 0 { cs.reverse() }
                let tint = linear(buildingColor(m)) * (n.z > 0 ? 1.0 : (n.z < 0 ? 0.8 : 0.95))
                let base = UInt32(out.count)
                let axis = n.x != 0 ? 0 : (n.y != 0 ? 1 : 2)
                var aos: [Float] = []
                for cv in cs {
                    let pu = (i0 + Float(x) + cv.x) * cell, pv = (j0 + Float(y) + cv.y) * cell, ph = (k0 + Float(z) + cv.z) * cell
                    let w = fromPlan(pu, pv, ph + (far ? farLift : 0)) - o
                    out.pos += [w.x, w.y, w.z]
                    out.nor += [nw.x, nw.y, nw.z]
                    // corner shading: look at the 3 blocks around this corner, just outside the face
                    let ox = x + 1 + n.x, oy = y + 1 + n.y, oz = z + 1 + n.z
                    var s = [0, 0, 0]
                    for a in 0..<3 where a != axis { s[a] = (a == 0 ? cv.x : (a == 1 ? cv.y : cv.z)) > 0.5 ? 1 : -1 }
                    let t1 = axis == 0 ? 1 : 0, t2 = axis == 2 ? 1 : 2
                    func off(_ a: Int) -> SIMD3<Int> { a == 0 ? SIMD3(s[0], 0, 0) : (a == 1 ? SIMD3(0, s[1], 0) : SIMD3(0, 0, s[2])) }
                    let e1 = off(t1), e2 = off(t2)
                    let side1 = solidAt(ox + e1.x, oy + e1.y, oz + e1.z), side2 = solidAt(ox + e2.x, oy + e2.y, oz + e2.z)
                    let corner = solidAt(ox + e1.x + e2.x, oy + e1.y + e2.y, oz + e1.z + e2.z)
                    let occ = (side1 && side2) ? 3 : (side1 ? 1 : 0) + (side2 ? 1 : 0) + (corner ? 1 : 0)
                    let ao: Float = far ? 1 : [1.0, 0.8, 0.64, 0.5][occ]
                    aos.append(ao)
                    let c = tint * ao
                    out.col += [c.x, c.y, c.z]
                    // texture runs continuously across blocks (in metres along the wall)
                    let (tu, tv): (Float, Float) = axis == 0 ? (pv, ph) : (axis == 1 ? (pu, ph) : (pu, pv))
                    out.uv += [tu, -tv]
                }
                // flip the quad's diagonal where it makes the shading smoother
                let tri: [UInt32] = aos[0] + aos[2] < aos[1] + aos[3] ? [base, base + 1, base + 3, base + 1, base + 2, base + 3] : [base, base + 1, base + 2, base, base + 2, base + 3]
                out.byMat[m, default: []] += tri
            }
        } } }
        return out
    }

    func origin(_ key: PK, _ cell: Float) -> V3 { fromPlan(Float(key.i) * 32 * cell, Float(key.j) * 32 * cell, Float(key.k) * 32 * cell) }

    /// Could this city-grid chunk contain buildings?
    func planChunkMayHold(_ key: PK, cell: Float) -> Bool {
        let size = 32 * cell
        let u = (Float(key.i) + 0.5) * size, v = (Float(key.j) + 0.5) * size, h = (Float(key.k) + 0.5) * size
        if h < -size || h > maxH + size { return false }
        if sqrt(u * u + v * v) > radius + 30 * S + size { return false }
        let gk = SIMD2<Int32>(Int32(floor(u / gridMeters)), Int32(floor(v / gridMeters)))
        let reach = Int32(ceil(size / gridMeters)) + 1
        for dy in -reach...reach { for dx in -reach...reach where hasGridEntry(SIMD2(gk.x + dx, gk.y + dy)) { return true } }
        if abs(h) < size && shape.inside(SIMD2(u, v)) { return true }            // the plaza and streets
        return simd_length(SIMD2(u, v) - depotUV) < 6 * S + size
    }
}

extension CityPlan {
    /// Ceiling lights of the rooms around you, if you are inside a tower (planet-local positions).
    func roomLights(_ p: V3) -> [V3] {
        let (u, v, h) = toPlan(p)
        for t in towers {
            let du = u - t.u, dv = v - t.v
            let inner = t.half - shellT
            guard abs(du) < inner, abs(dv) < inner, h > 0, h < t.height else { continue }
            let lvl = floor(h / floorH)
            let rx = floor((du + inner) / room), ry = floor((dv + inner) / room)
            var out: [V3] = []
            for (ox, oy) in [(0, 0), (1, 0), (0, 1), (-1, 0), (0, -1)] as [(Float, Float)] {
                let cu = -inner + (rx + ox + 0.5) * room, cv = -inner + (ry + oy + 0.5) * room
                if abs(cu) > inner || abs(cv) > inner { continue }
                out.append(fromPlan(t.u + cu, t.v + cv, lvl * floorH + floorH - 0.6))
            }
            return out
        }
        return []
    }
}
