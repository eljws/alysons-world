import Foundation
import simd

// Building materials
let CONCRETE: UInt8 = 5
let METAL: UInt8 = 6
let GLASS: UInt8 = 7
let LIGHTB: UInt8 = 8

/// A city blueprint built by robots. Saved as its few parameters + one progress counter:
/// the world is "the blueprint with its first `done` jobs finished" (jobs are in a fixed order).
final class CityPlan {
    struct Phase { let name: String; let emoji: String; let start: Int; let end: Int }

    // saved parameters
    let center: V3          // planet-local point on the ground
    let radius: Float
    let seed: UInt64
    let created: Double

    // derived (rebuilt from the parameters, never saved)
    private(set) var cells: [SIMD3<Int32>] = []
    private(set) var mats: [UInt8] = []
    private(set) var outline: [SIMD2<Float>] = []
    private(set) var qcUV = SIMD2<Float>(0, 0)
    let qr: Float = 7
    var structStart: Int { phases.count > 2 ? phases[2].start : 0 }
    private(set) var phases: [Phase] = []
    private var byChunk: [CK: [(UInt16, Int32)]] = [:]
    private var byCell: [SIMD3<Int32>: Int32] = [:]
    private(set) var virtualJobs = 0
    private(set) var nMine = 0, nCut = 0, nFill = 0, nRoad = 0
    private(set) var qTop: Float = 0, qBottom: Float = 0, hMax: Float = 0, hMin: Float = 0
    private(set) var roadA = SIMD2<Float>(0, 0), roadB = SIMD2<Float>(0, 0)
    private(set) var groundChunks = Set<CK>()
    let up: V3, east: V3, north: V3
    private(set) var quarry = V3.zero
    private(set) var depot = V3.zero
    private(set) var road: [V3] = []
    private(set) var padTop: Float = 0
    let bs: Float

    private let lock = NSLock()
    private var _done: Int = 0
    var done: Int {
        get { lock.lock(); defer { lock.unlock() }; return _done }
        set { lock.lock(); _done = max(0, min(newValue, virtualJobs + cells.count)); lock.unlock() }
    }
    var total: Int { virtualJobs + cells.count }
    var finished: Bool { done >= total }

    init(center: V3, radius: Float, seed: UInt64, created: Double, done: Int, planet: PlanetObj, bs: Float) {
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
        build(planet)
        _done = min(done, virtualJobs + cells.count)
    }

    func phaseIndex(_ n: Int) -> Int { phases.firstIndex { n < $0.end } ?? phases.count - 1 }

    /// World position (planet-local) of tangent-plane coordinates.
    @inline(__always) func at(_ u: Float, _ v: Float, _ h: Float) -> V3 { center + east * u + north * v + up * h }

    // MARK: Blueprint → ordered jobs

    private func build(_ planet: PlanetObj) {
        let es = planet.edits.sampler()
        func groundH(_ u: Float, _ v: Float) -> Float {
            let p = center + east * u + north * v
            let d = simd_normalize(p)
            return planet.natR(d, es) - simd_length(p)
        }
        // --- Koch snowflake outline (3 iterations), remembering every outward tip and its level
        let R = radius
        var pts: [SIMD2<Float>] = (0..<3).map { k in
            let a = Float(k) / 3 * 2 * .pi + .pi / 2
            return SIMD2(cos(a) * R, sin(a) * R)
        }
        var tips: [(SIMD2<Float>, Int)] = pts.map { ($0, 0) }
        for level in 1...3 {
            var next: [SIMD2<Float>] = []
            for i in 0..<pts.count {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                let d = b - a
                let p1 = a + d / 3, p2 = a + d * 2 / 3
                // apex sticks outwards (outline goes counter-clockwise)
                let m = (p1 + p2) / 2
                let nrm = SIMD2<Float>(d.y, -d.x) / simd_length(d)
                let apex = m + nrm * simd_length(d) / 3 * sqrt(3) / 2
                next += [a, p1, apex, p2]
                tips.append((apex, level))
            }
            pts = next
        }
        func inside(_ q: SIMD2<Float>) -> Bool {
            var c = false
            var j = pts.count - 1
            for i in 0..<pts.count {
                let a = pts[i], b = pts[j]
                if (a.y > q.y) != (b.y > q.y) && q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { c.toggle() }
                j = i
            }
            return c
        }
        // pad level: average ground inside the snowflake
        var sum: Float = 0, cnt: Float = 0
        for gy in stride(from: -R, through: R, by: 2) { for gx in stride(from: -R, through: R, by: 2) where inside(SIMD2(gx, gy)) {
            sum += groundH(gx, gy); cnt += 1
        } }
        padTop = cnt > 0 ? (sum / cnt).rounded() + 0.2 : 0.2

        // --- job lists, one per phase
        var phaseCells: [[(SIMD3<Int32>, UInt8, Float, Float)]] = []   // cell, material, sort height, sort angle
        var taken = Set<SIMD3<Int32>>()       // cells already given a final material in a build phase
        let step = bs * 0.7
        func cellOf(_ p: V3) -> SIMD3<Int32> { SIMD3(Int32(floor(p.x / bs)), Int32(floor(p.y / bs)), Int32(floor(p.z / bs))) }
        func ang(_ u: Float, _ v: Float) -> Float { atan2(v, u) }

        /// Solid box in tangent coordinates: centre (u,v), along direction t, half length/width, heights h0...h1.
        func box(_ list: inout [(SIMD3<Int32>, UInt8, Float, Float)], _ seen: inout Set<SIMD3<Int32>>,
                 u: Float, v: Float, t: SIMD2<Float>, hl: Float, hw: Float, h0: Float, h1: Float, mat: UInt8,
                 hollow: Float = 0, skip: ((Float, Float, Float) -> Bool)? = nil) {
            let n = SIMD2<Float>(-t.y, t.x)
            for h in stride(from: h0, to: h1, by: step) {
                for a in stride(from: -hl, through: hl, by: step) {
                    for b in stride(from: -hw, through: hw, by: step) {
                        if hollow > 0 && abs(a) < hl - hollow && abs(b) < hw - hollow { continue }
                        if let sk = skip, sk(a, b, h) { continue }
                        let q = SIMD2(u, v) + t * a + n * b
                        let c = cellOf(at(q.x, q.y, h))
                        if taken.contains(c) || !seen.insert(c).inserted { continue }
                        list.append((c, mat, h, ang(q.x, q.y)))
                    }
                }
            }
        }

        // Phases 1 and 2 (mining the quarry, levelling the site, foundation pad, road) change the ground itself,
        // so they are pure formula (CityGround): only their volumes are counted here, no individual blocks.
        let qDir = SIMD2<Float>(1, 0.35) / simd_length(SIMD2<Float>(1, 0.35))
        let qc = qDir * (R + 16)
        qcUV = qc
        quarry = at(qc.x, qc.y, groundH(qc.x, qc.y))
        let blockVol = bs * bs * bs
        let cellA: Float = 0.25
        var vm: Float = 0
        qTop = -.infinity; qBottom = .infinity
        for b in stride(from: -qr, through: qr, by: 0.5) { for a in stride(from: -qr, through: qr, by: 0.5) where a * a + b * b <= qr * qr {
            let g = groundH(qc.x + a, qc.y + b)
            let dep = CityGround.bowl(sqrt(a * a + b * b), qr)
            vm += dep * cellA
            qTop = max(qTop, g); qBottom = min(qBottom, g - dep)
        } }
        var vc: Float = 0, vf: Float = 0
        hMax = padTop; hMin = padTop
        for b in stride(from: -R, through: R, by: 0.5) { for a in stride(from: -R, through: R, by: 0.5) where inside(SIMD2(a, b)) {
            let g = groundH(a, b)
            if g > padTop { vc += (g - padTop) * cellA } else { vf += (padTop - g) * cellA }
            vf += 0.3 * cellA                                   // the concrete slab
            hMax = max(hMax, g); hMin = min(hMin, g)
        } }
        let roadStart = qDir * (R * 0.55)
        let roadEnd = qc * (R + 9) / (R + 16)
        roadA = roadStart; roadB = roadEnd
        let L = simd_length(roadEnd - roadStart)
        road = stride(from: Float(0), through: L, by: 3).map { s in
            let q = roadStart + (roadEnd - roadStart) * (s / L)
            return at(q.x, q.y, groundH(q.x, q.y) + 0.2)
        }
        let vr = L * 1.8 * 0.1
        // big digging machines: one ground job moves 10 blocks' worth
        let scoop = blockVol * 10
        nMine = Int(vm / scoop); nCut = Int(vc / scoop); nFill = Int(vf / scoop); nRoad = Int(vr / scoop)
        let dq = SIMD2<Float>(qc.x * 0.8 - qDir.y * 7, qc.y * 0.8 + qDir.x * 7)
        depot = at(dq.x, dq.y, groundH(dq.x, dq.y))
        phaseCells.append([])
        phaseCells.append([])

        // Phase 3: Logistics: a depot hall beside the quarry
        var logi: [(SIMD3<Int32>, UInt8, Float, Float)] = []
        var seenL = Set<SIMD3<Int32>>()
        let dg = groundH(dq.x, dq.y)
        box(&logi, &seenL, u: dq.x, v: dq.y, t: qDir, hl: 3, hw: 2.2, h0: dg - 0.3, h1: dg, mat: CONCRETE)
        box(&logi, &seenL, u: dq.x, v: dq.y, t: qDir, hl: 3, hw: 2.2, h0: dg, h1: dg + 3, mat: METAL, hollow: 0.25) { a, b, h in
            abs(b) < 1.0 && a > 2.7 && h < dg + 2.2      // a door facing the road
        }
        box(&logi, &seenL, u: dq.x, v: dq.y, t: qDir, hl: 3.2, hw: 2.4, h0: dg + 3, h1: dg + 3.3, mat: METAL)
        for c in seenL { taken.insert(c) }
        phaseCells.append(logi)

        // the buildings: walls on the outline, towers on the tips (height by fractal level), a big centre tower
        let H0 = padTop
        struct Tower { var u: Float; var v: Float; var half: Float; var height: Float }
        var towers: [Tower] = [Tower(u: 0, v: 0, half: 3, height: 18)]
        for (p, lvl) in tips {
            let inward = -simd_normalize(p) * (lvl <= 1 ? 1.6 : (lvl == 2 ? 1.0 : 0.6))
            let q = p + inward
            switch lvl {
            case 0, 1: towers.append(Tower(u: q.x, v: q.y, half: 1.5, height: 10))
            case 2: towers.append(Tower(u: q.x, v: q.y, half: 1.0, height: 6))
            default: towers.append(Tower(u: q.x, v: q.y, half: 0.6, height: 3.5))
            }
        }
        let wallH: Float = 2.6, wallT: Float = 0.2
        var frame: [(SIMD3<Int32>, UInt8, Float, Float)] = [], shell: [(SIMD3<Int32>, UInt8, Float, Float)] = []
        var interior: [(SIMD3<Int32>, UInt8, Float, Float)] = [], furnish: [(SIMD3<Int32>, UInt8, Float, Float)] = []
        var seenF = Set<SIMD3<Int32>>(), seenS = Set<SIMD3<Int32>>(), seenIn = Set<SIMD3<Int32>>(), seenFu = Set<SIMD3<Int32>>()
        // Phase 4: Frame: wall posts every 2 m + top beams, tower corner columns + ring beams every 3 m
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let d = b - a
            let len = simd_length(d)
            let t = d / len
            var s: Float = 0
            while s <= len {
                let q = a + t * s
                box(&frame, &seenF, u: q.x, v: q.y, t: t, hl: 0.15, hw: 0.15, h0: H0, h1: H0 + wallH, mat: METAL)
                s += 2
            }
            let m = (a + b) / 2
            box(&frame, &seenF, u: m.x, v: m.y, t: t, hl: len / 2 + 0.15, hw: 0.15, h0: H0 + wallH - 0.3, h1: H0 + wallH, mat: METAL)
        }
        for tw in towers {
            for (sx, sy) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                box(&frame, &seenF, u: tw.u + sx * (tw.half - 0.15), v: tw.v + sy * (tw.half - 0.15), t: SIMD2(1, 0), hl: 0.15, hw: 0.15, h0: H0, h1: H0 + tw.height, mat: METAL)
            }
            var h = H0 + 3
            while h < H0 + tw.height {
                box(&frame, &seenF, u: tw.u, v: tw.v, t: SIMD2(1, 0), hl: tw.half, hw: tw.half, h0: h - 0.2, h1: h, mat: METAL, hollow: 0.3)
                h += 3
            }
        }
        for c in seenF { taken.insert(c) }
        // Phase 5: Shell: wall infill with a window band, tower walls with glass bands, roofs
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let d = b - a
            let len = simd_length(d)
            let t = d / len
            let m = (a + b) / 2
            box(&shell, &seenS, u: m.x, v: m.y, t: t, hl: len / 2, hw: wallT / 2, h0: H0, h1: H0 + wallH - 0.3, mat: CONCRETE)
        }
        for k in shell.indices {
            let hh = shell[k].2 - H0
            if hh > 1.1 && hh < 1.7 && Int((shell[k].3 + 4) * 6) % 2 == 0 { shell[k].1 = GLASS }
        }
        for tw in towers {
            box(&shell, &seenS, u: tw.u, v: tw.v, t: SIMD2(1, 0), hl: tw.half, hw: tw.half, h0: H0, h1: H0 + tw.height, mat: CONCRETE, hollow: 0.2)
            box(&shell, &seenS, u: tw.u, v: tw.v, t: SIMD2(1, 0), hl: tw.half + 0.2, hw: tw.half + 0.2, h0: H0 + tw.height, h1: H0 + tw.height + 0.3, mat: METAL)
        }
        for k in shell.indices where shell[k].1 == CONCRETE {
            let hh = shell[k].2 - H0
            let band = hh.truncatingRemainder(dividingBy: 3)
            if hh > 2.6 && band > 1.0 && band < 2.0 { shell[k].1 = GLASS }
        }
        for (c, _, _, _) in shell { taken.insert(c) }
        // Phase 6: Interior: floors every 3 m inside the towers
        for tw in towers where tw.height >= 6 {
            var h = H0 + 3
            while h < H0 + tw.height {
                box(&interior, &seenIn, u: tw.u, v: tw.v, t: SIMD2(1, 0), hl: tw.half - 0.3, hw: tw.half - 0.3, h0: h - 0.2, h1: h, mat: CONCRETE)
                h += 3
            }
        }
        for (c, _, _, _) in interior { taken.insert(c) }
        // Phase 7: Furnishing: lights on every floor, beacons on the tower tops, lamps along the walls
        for tw in towers {
            var h = H0
            while h < H0 + tw.height - 1 {
                box(&furnish, &seenFu, u: tw.u, v: tw.v, t: SIMD2(1, 0), hl: 0.2, hw: 0.2, h0: h + 2.4, h1: h + 2.7, mat: LIGHTB)
                h += 3
            }
            box(&furnish, &seenFu, u: tw.u, v: tw.v, t: SIMD2(1, 0), hl: 0.25, hw: 0.25, h0: H0 + tw.height + 0.3, h1: H0 + tw.height + 0.8, mat: LIGHTB)
        }
        for i in stride(from: 0, to: pts.count, by: 2) {
            let q = pts[i]
            box(&furnish, &seenFu, u: q.x, v: q.y, t: SIMD2(1, 0), hl: 0.15, hw: 0.15, h0: H0 + wallH, h1: H0 + wallH + 0.3, mat: LIGHTB)
        }
        phaseCells += [frame, shell, interior, furnish]

        // --- order each phase like a real site: bottom-up (removals top-down), sweeping around the centre
        let names = [("Mining", "⛏️"), ("Infrastructure", "🛤️"), ("Logistics", "📦"), ("Frame", "🏗️"), ("Shell", "🧱"), ("Interior", "🪜"), ("Furnishing", "💡")]
        virtualJobs = nMine + nCut + nFill + nRoad
        phases.append(Phase(name: names[0].0, emoji: names[0].1, start: 0, end: nMine))
        phases.append(Phase(name: names[1].0, emoji: names[1].1, start: nMine, end: virtualJobs))
        var start = virtualJobs
        for k in 2..<phaseCells.count {
            let sorted = phaseCells[k].sorted { a, b in
                let ha = (a.2 / 0.3).rounded(.down), hb = (b.2 / 0.3).rounded(.down)
                return ha != hb ? ha < hb : a.3 < b.3
            }
            for (c, m, _, _) in sorted { cells.append(c); mats.append(m) }
            phases.append(Phase(name: names[k].0, emoji: names[k].1, start: start, end: virtualJobs + cells.count))
            start = virtualJobs + cells.count
        }
        outline = pts
        for (g, c) in cells.enumerated() {
            let (ck, i) = VoxelWorld.split(c.x, c.y, c.z)
            byChunk[ck, default: []].append((i, Int32(g)))
            byCell[c] = Int32(g)
        }
        // chunks whose ground the robots reshape (rebuilt as the work front moves)
        let reach = R + 4
        let lo = at(-reach, -reach, hMin - 3), hi = at(reach, reach, hMax + 3)
        let q0 = at(qc.x, qc.y, 0)
        let cm = bs * 32
        var gc = Set<CK>()
        let pts3 = [lo, hi, at(-reach, reach, hMin - 3), at(reach, -reach, hMax + 3), q0 + up * (qTop + 2), q0 + up * (qBottom - 2), at(qc.x + qr, qc.y + qr, 0), at(qc.x - qr, qc.y - qr, 0)]
        var mn = pts3[0], mx = pts3[0]
        for p in pts3 { mn = simd_min(mn, p); mx = simd_max(mx, p) }
        for z in Int32(floor(mn.z / cm))...Int32(floor(mx.z / cm)) { for y in Int32(floor(mn.y / cm))...Int32(floor(mx.y / cm)) { for x in Int32(floor(mn.x / cm))...Int32(floor(mx.x / cm)) {
            let cc = (V3(Float(x), Float(y), Float(z)) + 0.5) * cm - center
            let u = simd_dot(cc, east), v = simd_dot(cc, north), h = simd_dot(cc, up)
            let nearSite = sqrt(u * u + v * v) < R + 4 && h > hMin - 3 && h < hMax + 3
            let nearQ = simd_length(SIMD2(u, v) - qc) < qr + 3 && h > qBottom - 3 && h < qTop + 3
            let nearRoad = h > hMin - 4 && h < hMax + 4 && CityGround.segDist(SIMD2(u, v), roadStart, roadEnd) < 3.5
            if nearSite || nearQ || nearRoad { gc.insert(CK(x: x, y: y, z: z)) }
        } } }
        groundChunks = gc
    }

    // MARK: Lookups

    func hasChunk(_ c: CK) -> Bool { byChunk[c] != nil }
    var allChunks: Set<CK> { Set(byChunk.keys) }

    /// Finished building jobs (depot, walls, towers...) in one chunk: for the meshes seen from far away.
    func doneStructure(_ c: CK) -> [(UInt16, UInt8)] {
        guard let list = byChunk[c] else { return [] }
        let n = done - virtualJobs
        return list.filter { Int($0.1) < n }.map { ($0.0, mats[Int($0.1)]) }
    }
    var structureChunks: Set<CK> {
        Set(byChunk.keys)
    }

    /// The ground shape the robots have made so far (pure maths from the progress counter).
    func groundState() -> CityGround {
        var g = CityGround(center: center, up: up, east: east, north: north, pts: outline, siteR: radius * 1.02, padTop: padTop, qc: qcUV, qr: qr)
        g.roadA = roadA; g.roadB = roadB
        let n = done
        func frac(_ x: Int, _ size: Int) -> Float { size <= 0 ? 1 : Float(min(max(0, x), size)) / Float(size) }
        let fm = frac(n, nMine)
        if fm >= 1 { g.mineDone = true } else if fm > 0 { g.mineFront = qTop - fm * (qTop - qBottom) }
        let n2 = n - nMine
        let fc = frac(n2, nCut), ff = frac(n2 - nCut, nFill), fr = frac(n2 - nCut - nFill, nRoad)
        if fc >= 1 { g.cutDone = true } else if fc > 0 { g.cutFront = hMax - fc * (hMax - padTop) }
        if ff >= 1 { g.fillDone = true } else if ff > 0 { g.fillFront = hMin + ff * (padTop - hMin) }
        g.roadProgress = fr
        return g
    }

    /// The material the city has put here so far, if any.
    func mat(_ c: SIMD3<Int32>) -> UInt8? {
        guard let g = byCell[c], Int(g) + virtualJobs < done else { return nil }
        return mats[Int(g)]
    }

    func contains(_ c: SIMD3<Int32>) -> Bool { byCell[c] != nil }

    /// Finished building jobs in one chunk, in build order.
    func doneCells(_ c: CK) -> [(UInt16, UInt8)] {
        guard let list = byChunk[c] else { return [] }
        let n = done - virtualJobs
        return list.filter { Int($0.1) < n }.map { ($0.0, mats[Int($0.1)]) }
    }

    /// Chunks touched by jobs in [a, b).
    func chunks(from a: Int, to b: Int) -> Set<CK> {
        var s = Set<CK>()
        if a < virtualJobs { s = groundChunks }
        let lo = max(0, a - virtualJobs), hi = min(b - virtualJobs, cells.count)
        if lo >= hi { return s }
        for g in lo..<hi { let c = cells[g]; VoxelWorld.touched(c.x, c.y, c.z, into: &s) }
        return s
    }

    /// Where job number `g` happens (ground jobs: somewhere in the quarry or on the site).
    func cellCenter(_ g: Int) -> V3 {
        if g >= virtualJobs, g - virtualJobs < cells.count {
            let c = cells[g - virtualJobs]
            return (V3(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * bs
        }
        let gs = groundState()
        let h1 = hashF(g, 3, 1, seed), h2 = hashF(g, 7, 2, seed)
        if g < nMine {
            let a = h1 * 2 * .pi, r = sqrt(h2) * qr * 0.9
            let q = qcUV + SIMD2(cos(a), sin(a)) * r
            return at(q.x, q.y, gs.mineFront.isFinite ? gs.mineFront : qTop)
        }
        let a = h1 * 2 * .pi, r = sqrt(h2) * radius * 0.8
        let h = gs.cutFront.isFinite ? gs.cutFront : (gs.fillFront.isFinite ? gs.fillFront : padTop)
        return at(cos(a) * r, sin(a) * r, min(h, padTop + 2))
    }

    // MARK: Saving (parameters + progress only)

    struct Record: Codable { var center: [Float]; var radius: Float; var seed: UInt64; var created: Double; var done: Int }
    var record: Record { Record(center: [center.x, center.y, center.z], radius: radius, seed: seed, created: created, done: done) }
}

/// The city's effect on the ground, as maths: the quarry bowl and the levelled pad, following the robots' work front.
struct CityGround {
    var center: V3, up: V3, east: V3, north: V3
    var pts: [SIMD2<Float>]
    var siteR: Float
    var padTop: Float
    var qc: SIMD2<Float>, qr: Float
    var mineFront: Float = .infinity, mineDone = false
    var cutFront: Float = .infinity, cutDone = false
    var fillFront: Float = -.infinity, fillDone = false
    var roadA = SIMD2<Float>(0, 0), roadB = SIMD2<Float>(0, 0)
    var roadProgress: Float = 0

    static func segDist(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let ab = b - a
        let t = max(0, min(1, simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-6)))
        return simd_length(p - (a + ab * t))
    }

    /// True where the top of the ground is concrete (finished pad, or road built so far).
    func paved(_ d: V3, _ natR: Float) -> Bool {
        let g = d * natR - center
        let q = SIMD2(simd_dot(g, east), simd_dot(g, north))
        if simd_length(q) > siteR + 40 { return false }
        if fillDone && inside(q) { return true }
        if roadProgress > 0 {
            let ab = roadB - roadA
            let t = simd_dot(q - roadA, ab) / max(simd_dot(ab, ab), 1e-6)
            if t >= 0 && t <= roadProgress && CityGround.segDist(q, roadA, roadB) < 0.9 && !inside(q) { return true }
        }
        return false
    }

    static func bowl(_ dist: Float, _ qr: Float) -> Float { 5 * (1 - dist * dist / (qr * qr)) + 1 }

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

    /// Change to the natural ground radius `natR` in direction `d`.
    func adjust(_ d: V3, _ natR: Float) -> Float {
        let g = d * natR - center
        let u = simd_dot(g, east), v = simd_dot(g, north)
        let q = SIMD2(u, v)
        if simd_length(q) > siteR + 40 { return 0 }
        let h = simd_dot(g, up)
        // quarry
        let qd = simd_length(q - qc)
        if qd < qr && (mineDone || mineFront.isFinite) {
            let bottom = h - CityGround.bowl(qd, qr)
            let s = mineDone ? bottom : max(bottom, min(h, mineFront))
            return s - h
        }
        // site: cut down then fill up to the pad
        if (cutDone || cutFront.isFinite || fillDone || fillFront.isFinite) && inside(q) {
            var s = h
            if h > padTop { s = cutDone ? padTop : max(padTop, min(h, cutFront)) }
            if s < padTop { s = fillDone ? padTop : max(s, min(padTop, fillFront)) }
            return s - h
        }
        return 0
    }
}
