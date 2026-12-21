import SceneKit
import simd

let CAT_WORLD = 1
let CAT_MINE = 2
let CAT_CRIT = 4

let FACES: [(n: V3, u: V3, v: V3)] = [
    (V3(1, 0, 0), V3(0, 0, -1), V3(0, 1, 0)),
    (V3(-1, 0, 0), V3(0, 0, 1), V3(0, 1, 0)),
    (V3(0, 1, 0), V3(1, 0, 0), V3(0, 0, -1)),
    (V3(0, -1, 0), V3(1, 0, 0), V3(0, 0, 1)),
    (V3(0, 0, 1), V3(1, 0, 0), V3(0, 1, 0)),
    (V3(0, 0, -1), V3(-1, 0, 0), V3(0, 1, 0)),
]

@inline(__always) func dirOf(_ f: Int, _ a: Float, _ b: Float) -> V3 {
    let F = FACES[f]
    return simd_normalize(F.n + F.u * a + F.v * b)
}

/// The shape of a planet: a cube-sphere height grid built from noise.
final class PlanetSurface {
    let spec: PlanetSpec
    let noise: Noise
    let N: Int
    let W: Int
    private(set) var g: [Float] = []

    init(spec: PlanetSpec, N: Int = 256) {
        self.spec = spec
        self.noise = Noise(seed: spec.seed)
        self.N = N
        self.W = N + 3
        g = sampleGrid(n: N)
    }

    func sampleGrid(n: Int) -> [Float] {
        let Wn = n + 3
        var arr = [Float](repeating: 0, count: 6 * Wn * Wn)
        arr.withUnsafeMutableBufferPointer { bp in
            DispatchQueue.concurrentPerform(iterations: 6 * Wn) { it in
                let f = it / Wn, row = it % Wn
                let j = row - 1
                let b = -1 + 2 * Float(j) / Float(n)
                for col in 0..<Wn {
                    let i = col - 1
                    let a = -1 + 2 * Float(i) / Float(n)
                    bp[f * Wn * Wn + row * Wn + col] = self.raw(dirOf(f, a, b))
                }
            }
        }
        return arr
    }

    /// Height above the base radius for a unit direction (straight from noise).
    func raw(_ d: V3) -> Float {
        let s = spec
        let p = d * 1.7
        let c = noise.fbm(p, octaves: 5)
        var h = c * s.ampCont
        let m = noise.ridged(p * 2.4 + V3(11, 3, 7), octaves: 5)
        let mask = smooth(-0.1, 0.28, c + noise.noise(d.x * 4, d.y * 4, d.z * 4) * 0.15)
        h += m * m * s.ampMount * mask
        h += noise.fbm(d * 26 + V3(5, 1, 2), octaves: 3) * s.ampHills
        h += noise.noise(d.x * 90, d.y * 90, d.z * 90) * 0.6
        if s.dunes > 0 {
            let dn = 1 - abs(noise.noise(d.x * 38 + 3, d.y * 38, d.z * 38))
            h += dn * dn * s.dunes
        }
        if s.terrace > 0 && h > s.seaLevel + 2 {
            let tt = h / s.terrace
            let fl = floor(tt)
            h = (fl + smooth(0.3, 0.7, tt - fl)) * s.terrace
        }
        return h
    }

    @inline(__always) func gh(_ f: Int, _ i: Int, _ j: Int) -> Float { g[f * W * W + (j + 1) * W + (i + 1)] }

    func faceCoords(_ d: V3) -> (Int, Float, Float) {
        let ax = abs(d.x), ay = abs(d.y), az = abs(d.z)
        let f: Int
        if ax >= ay && ax >= az { f = d.x > 0 ? 0 : 1 }
        else if ay >= az { f = d.y > 0 ? 2 : 3 }
        else { f = d.z > 0 ? 4 : 5 }
        let F = FACES[f]
        let dn = simd_dot(d, F.n)
        return (f, simd_dot(d, F.u) / dn, simd_dot(d, F.v) / dn)
    }

    /// Height matching the high-detail mesh triangles exactly.
    func height(_ d: V3) -> Float {
        let (f, a, b) = faceCoords(d)
        let x = (a + 1) * 0.5 * Float(N), y = (b + 1) * 0.5 * Float(N)
        let i = max(0, min(N - 1, Int(x))), j = max(0, min(N - 1, Int(y)))
        let fx = x - Float(i), fy = y - Float(j)
        let h00 = gh(f, i, j), h10 = gh(f, i + 1, j), h01 = gh(f, i, j + 1), h11 = gh(f, i + 1, j + 1)
        if fx >= fy { return h00 + (h10 - h00) * fx + (h11 - h10) * fy }
        return h00 + (h01 - h00) * fy + (h11 - h01) * fx
    }

    func color(_ h: Float, _ slope: Float, _ d: V3) -> V3 {
        let s = spec
        let v = noise.noise(d.x * 35, d.y * 35, d.z * 35)
        let v2 = noise.noise(d.x * 9 + 4, d.y * 9, d.z * 9)
        let e = h - (s.hasOcean || s.lavaSea ? s.seaLevel : -10)
        let t = clamp01(e / (s.ampMount * 0.75))
        var c = t < 0.5 ? mix3(s.low, s.mid, t * 2) : mix3(s.mid, s.high, (t - 0.5) * 2)
        c = mix3(c, s.mid, clamp01(v2 * 0.6 + 0.3) * 0.45)
        if s.hasOcean || s.lavaSea {
            let beach = 1 - smooth(0.7, 2.4, e + v * 0.6)
            c = mix3(c, s.sand, beach)
            if e < 0 { c = mix3(s.sand, s.sand * 0.5, clamp01(-e / 12)) }
        }
        let r = smooth(0.1, 0.24, slope + v * 0.03)
        c = mix3(c, s.rock * (0.88 + 0.24 * v2), r)
        let sn = smooth(s.snowLine, s.snowLine + 6, e + v * 4) * (1 - smooth(0.2, 0.36, slope))
        c = mix3(c, s.peak, sn)
        if s.polarCaps {
            let cap = smooth(0.84, 0.9, abs(d.y) + v * 0.03) * (1 - r * 0.6)
            c = mix3(c, s.peak, cap)
        }
        return c * (0.9 + 0.14 * v)
    }

    /// Builds the terrain mesh at resolution n (n == N reuses the stored grid).
    func mesh(res n: Int, extra: ((V3) -> Float)? = nil) -> SCNGeometry {
        let Wn = n + 3
        let hs = n == N ? g : sampleGrid(n: n)
        let vpf = (n + 1) * (n + 1)
        let count = 6 * vpf
        let pos = UnsafeMutablePointer<Float>.allocate(capacity: count * 3)
        let nor = UnsafeMutablePointer<Float>.allocate(capacity: count * 3)
        let col = UnsafeMutablePointer<Float>.allocate(capacity: count * 3)
        let uv = UnsafeMutablePointer<Float>.allocate(capacity: count * 2)
        defer { pos.deallocate(); nor.deallocate(); col.deallocate(); uv.deallocate() }
        let R = spec.radius
        let uvScale = R / 7
        hs.withUnsafeBufferPointer { hp in
            DispatchQueue.concurrentPerform(iterations: 6 * (n + 1)) { it in
                let f = it / (n + 1), j = it % (n + 1)
                @inline(__always) func P(_ ii: Int, _ jj: Int) -> V3 {
                    let a = -1 + 2 * Float(ii) / Float(n), b = -1 + 2 * Float(jj) / Float(n)
                    let dd = dirOf(f, a, b)
                    return dd * (R + hp[f * Wn * Wn + (jj + 1) * Wn + ii + 1] + (extra?(dd) ?? 0))
                }
                for i in 0...n {
                    let p = P(i, j)
                    let nr = simd_normalize(simd_cross(P(i + 1, j) - P(i - 1, j), P(i, j + 1) - P(i, j - 1)))
                    let d = simd_normalize(p)
                    let h = hp[f * Wn * Wn + (j + 1) * Wn + i + 1] + (extra?(d) ?? 0)
                    let c = linear(self.color(h, 1 - simd_dot(nr, d), d))
                    let k = f * vpf + j * (n + 1) + i
                    pos[k * 3] = p.x; pos[k * 3 + 1] = p.y; pos[k * 3 + 2] = p.z
                    nor[k * 3] = nr.x; nor[k * 3 + 1] = nr.y; nor[k * 3 + 2] = nr.z
                    col[k * 3] = c.x; col[k * 3 + 1] = c.y; col[k * 3 + 2] = c.z
                    uv[k * 2] = (-1 + 2 * Float(i) / Float(n)) * uvScale
                    uv[k * 2 + 1] = (-1 + 2 * Float(j) / Float(n)) * uvScale
                }
            }
        }
        var idx = [UInt32]()
        idx.reserveCapacity(6 * n * n * 6)
        for f in 0..<6 {
            for j in 0..<n {
                for i in 0..<n {
                    let a = UInt32(f * vpf + j * (n + 1) + i)
                    let b = a + 1
                    let c = a + UInt32(n + 1)
                    let d = c + 1
                    idx += [a, b, d, a, d, c]
                }
            }
        }
        return buildGeometry(pos: pos, nor: nor, col: col, uv: uv, count: count, indices: idx)
    }
}

// MARK: - Flora

enum ObjKind: String { case decor, rock, crystal, pod }

struct Proto {
    let node: SCNNode
    let kind: ObjKind
    let prob: Float
    let minS: Float
    let maxS: Float
    let maxSlope: Float
    var parts: [MeshPart] = []
}

struct ChunkKey: Hashable { let f: Int; let ci: Int; let cj: Int }

final class Chunk {
    var decor: SCNNode?
    var minables: [SCNNode]
    var mats: [SCNMaterial]
    init(decor: SCNNode?, minables: [SCNNode], mats: [SCNMaterial]) {
        self.decor = decor; self.minables = minables; self.mats = mats
    }
}

// MARK: - A whole planet

final class PlanetObj {
    let spec: PlanetSpec
    let surf: PlanetSurface
    let node = SCNNode()
    var mats: [SCNMaterial] = []
    var waterMat: SCNMaterial?
    var terrainMat: SCNMaterial?
    var cutMats: [SCNMaterial] = []      // other materials hidden inside the real-block area (the far city)
    var waterNode: SCNNode?
    var cloudNode: SCNNode?
    var atmoMat: SCNMaterial?
    var protos: [Proto] = []
    var species: [Species] = []
    var critProtos: [SCNNode] = []
    var chunks: [ChunkKey: Chunk] = [:]
    var building = Set<ChunkKey>()
    static let CS = 16

    var center: V3 { spec.position }
    var R: Float { spec.radius }
    var hasSea: Bool { spec.hasOcean || spec.lavaSea }
    var seaR: Float { spec.radius + spec.seaLevel }
    /// Everything that shapes the ground, frozen for fast lookups: terrain edits (L2) and city ground plans.
    struct Ground { let es: TerrainEdits.Sampler; let city: CityGround? }
    private let groundLock = NSLock()
    private var _city: CityGround?
    var cityGround: CityGround? {
        get { groundLock.lock(); defer { groundLock.unlock() }; return _city }
        set { groundLock.lock(); _city = newValue; groundLock.unlock() }
    }
    func ground() -> Ground { Ground(es: edits.sampler(), city: cityGround) }

    /// Natural ground: the planet formula plus the re-compressed edits (no city).
    func natR(_ d: V3, _ s: TerrainEdits.Sampler) -> Float { spec.radius + surf.height(d) + s.delta(d) }
    func surfR(_ d: V3, _ g: Ground) -> Float {
        let n = natR(d, g.es)
        guard let c = g.city else { return n }
        return n + c.adjust(d, n)
    }
    func surfR(_ d: V3) -> Float { surfR(d, ground()) }
    /// Height above the base radius, everything included.
    func height(_ d: V3) -> Float { surfR(d) - spec.radius }

    /// No plants or rocks inside these areas (direction, cos of angular radius).
    private var _noFlora: [(V3, Float)] = []
    var noFlora: [(V3, Float)] {
        get { groundLock.lock(); defer { groundLock.unlock() }; return _noFlora }
        set { groundLock.lock(); _noFlora = newValue; groundLock.unlock() }
    }
    func groundR(_ d: V3) -> Float { hasSea ? max(surfR(d), seaR) : surfR(d) }

    let edits: TerrainEdits
    var terrainNode = SCNNode()
    var meshVersion = 0

    init(spec: PlanetSpec, systemIndex: Int) {
        let st = SettingsStore.shared.current
        edits = TerrainEdits(radius: spec.radius, res: Float(st.l2Detail), tile: Float(st.l2Tile),
                             url: SaveDir.system(systemIndex).appendingPathComponent("\(spec.seed).l2"))
        self.spec = spec
        surf = PlanetSurface(spec: spec)
        node.simdPosition = spec.position
        let tex = DetailTex.shared

        let tm = SCNMaterial()
        tm.lightingModel = .physicallyBased
        tm.diffuse.contents = tex.diffuse
        tm.diffuse.wrapS = .repeat; tm.diffuse.wrapT = .repeat
        tm.diffuse.mipFilter = .linear
        tm.normal.contents = tex.normal
        tm.normal.wrapS = .repeat; tm.normal.wrapT = .repeat
        tm.normal.mipFilter = .linear
        tm.normal.intensity = 0.9
        tm.roughness.contents = NSNumber(value: 0.92)
        tm.metalness.contents = NSNumber(value: 0.0)
        tm.shaderModifiers = [.fragment: TERRAIN_MOD]
        setV4(tm, "cutMin", V4(1e9, 1e9, 1e9, 0))
        setV4(tm, "cutMax", V4(-1e9, -1e9, -1e9, 0))
        terrainMat = tm
        mats.append(tm)

        let tn = SCNNode(geometry: buildTerrainGeometry())
        terrainNode = tn
        tn.castsShadow = true
        tn.categoryBitMask = CAT_WORLD
        node.addChildNode(tn)

        if hasSea {
            let ws = SCNSphere(radius: CGFloat(seaR))
            ws.segmentCount = 180
            let wm = SCNMaterial()
            wm.lightingModel = .physicallyBased
            if spec.lavaSea {
                wm.diffuse.contents = NSColor(srgbRed: 0.2, green: 0.04, blue: 0.0, alpha: 1)
                wm.emission.contents = nsColor(spec.sea)
                wm.emission.intensity = 2.2
                wm.roughness.contents = NSNumber(value: 0.6)
                wm.shaderModifiers = [.fragment: FOG_MOD]
            } else {
                wm.diffuse.contents = nsColor(spec.sea)
                wm.roughness.contents = NSNumber(value: 0.08)
                wm.metalness.contents = NSNumber(value: 0.0)
                wm.normal.contents = tex.water
                wm.normal.wrapS = .repeat; wm.normal.wrapT = .repeat
                wm.normal.intensity = 0.6
                wm.normal.contentsTransform = SCNMatrix4MakeScale(220, 110, 1)
                wm.transparency = 0.9
                wm.shaderModifiers = [.fragment: WATER_MOD]
                setV4(wm, "skyTint", V4(spec.horizon.x, spec.horizon.y, spec.horizon.z, 0.7))
            }
            wm.isDoubleSided = true
            ws.materials = [wm]
            let wn = SCNNode(geometry: ws)
            wn.castsShadow = false
            node.addChildNode(wn)
            waterNode = wn
            waterMat = wm
            mats.append(wm)
        }

        if spec.cloudCover > 0.01 {
            let cs = SCNSphere(radius: CGFloat(spec.radius + spec.ampMount + 45))
            cs.segmentCount = 96
            let cm = SCNMaterial()
            cm.lightingModel = .physicallyBased
            cm.diffuse.contents = cloudImage(seed: spec.seed, cover: spec.cloudCover, tint: spec.cloudTint)
            cm.roughness.contents = NSNumber(value: 1.0)
            cm.isDoubleSided = true
            cm.writesToDepthBuffer = false
            cm.transparencyMode = .aOne
            cs.materials = [cm]
            let cn = SCNNode(geometry: cs)
            cn.castsShadow = false
            cn.renderingOrder = 5
            node.addChildNode(cn)
            cloudNode = cn
        }

        let asph = SCNSphere(radius: CGFloat(spec.radius * 1.14))
        asph.segmentCount = 96
        let am = SCNMaterial()
        am.lightingModel = .constant
        am.blendMode = .add
        am.writesToDepthBuffer = false
        am.cullMode = .back
        am.shaderModifiers = [.fragment: ATMO_MOD]
        let ac = mix3(spec.sky, spec.horizon, 0.4)
        setV4(am, "atmoCol", V4(ac.x, ac.y, ac.z, spec.atmo))
        setV4(am, "sunW", V4(0, 1, 0, 0))
        asph.materials = [am]
        let an = SCNNode(geometry: asph)
        an.castsShadow = false
        an.renderingOrder = 6
        node.addChildNode(an)
        atmoMat = am

        var r = RNG(seed: spec.seed ^ 0xF10A)
        protos = buildFlora(spec: spec, r: &r)
        for i in protos.indices where protos[i].kind == .decor { protos[i].parts = extractParts(protos[i].node) }
        for i in 0..<3 {
            let sp = makeSpecies(seed: spec.seed &+ UInt64(i) &* 31, planet: spec, index: i)
            species.append(sp)
            critProtos.append(buildCreature(sp))
        }
        // creatures and plants share their materials with these designs, so fog reaches them too
        var ms: [SCNMaterial] = []
        for c in critProtos { allMaterials(c, into: &ms) }
        for pr in protos { allMaterials(pr.node, into: &ms) }
        for m in ms where !mats.contains(where: { $0 === m }) { mats.append(m) }
    }

    /// The smooth planet mesh (with level-of-detail versions), including the terrain edits.
    func buildTerrainGeometry() -> SCNGeometry {
        let ed = edits
        let ver = ed.version
        let g = ground()
        let R = spec.radius
        let surf = self.surf
        let extra: ((V3) -> Float)? = (g.es.isEmpty && g.city == nil) ? nil : { d in
            let n = R + surf.height(d) + g.es.delta(d)
            return g.es.delta(d) + (g.city?.adjust(d, n) ?? 0)
        }
        let high = surf.mesh(res: surf.N, extra: extra)
        let mid = surf.mesh(res: 96, extra: extra)
        let low = surf.mesh(res: 40)
        if let tm = terrainMat { for g in [high, mid, low] { g.materials = [tm] } }
        high.levelsOfDetail = [SCNLevelOfDetail(geometry: mid, worldSpaceDistance: CGFloat(spec.radius * 2.6)),
                               SCNLevelOfDetail(geometry: low, worldSpaceDistance: CGFloat(spec.radius * 9))]
        meshVersion = ver
        return high
    }

    // MARK: Chunks of plants and rocks

    func buildChunk(_ k: ChunkKey, mined: Set<String>) -> Chunk {
        let n = surf.N
        let batch = MeshBatch()
        var mins: [SCNNode] = []
        let i0 = k.ci * PlanetObj.CS, j0 = k.cj * PlanetObj.CS
        let seed = spec.seed
        let total = protos.reduce(Float(0)) { $0 + $1.prob }
        let zones = noFlora
        for j in j0..<min(j0 + PlanetObj.CS, n) {
            for i in i0..<min(i0 + PlanetObj.CS, n) {
                let hv = hashF(k.f * 100_000 + i, j, 1, seed)
                if hv >= total { continue }
                var acc: Float = 0
                var proto: Proto? = nil
                for p in protos {
                    acc += p.prob
                    if hv < acc { proto = p; break }
                }
                guard let pr = proto else { continue }
                let ja = hashF(i, j, k.f + 10, seed), jb = hashF(i, j, k.f + 20, seed)
                let a = -1 + 2 * (Float(i) + ja) / Float(n), b = -1 + 2 * (Float(j) + jb) / Float(n)
                let d = dirOf(k.f, a, b)
                if zones.contains(where: { simd_dot($0.0, d) > $0.1 }) { continue }
                let h = height(d)
                if hasSea && h < spec.seaLevel + 0.7 { continue }
                let e: Float = 0.003
                let h1 = height(simd_normalize(d + FACES[k.f].u * e))
                let h2 = height(simd_normalize(d + FACES[k.f].v * e))
                let slope = max(abs(h1 - h), abs(h2 - h)) / (spec.radius * e)
                if slope > pr.maxSlope { continue }
                let key = "\(seed)-\(k.f)-\(i)-\(j)"
                if pr.kind != .decor && mined.contains(key) { continue }
                let sc = pr.minS + (pr.maxS - pr.minS) * hashF(i, j, k.f + 30, seed)
                let at = d * (spec.radius + h - 0.12 * sc)
                let q = upQuat(d) * simd_quatf(angle: hashF(i, j, k.f + 40, seed) * 6.283, axis: V3(0, 1, 0))
                if pr.kind == .decor {
                    var m = simd_float4x4(q)
                    m.columns.0 *= sc; m.columns.1 *= sc; m.columns.2 *= sc
                    m.columns.3 = SIMD4<Float>(at, 1)
                    batch.add(pr.parts, transform: m)
                } else {
                    let nd = pr.node.clone()
                    nd.simdPosition = at
                    nd.simdOrientation = q
                    nd.simdScale = V3(repeating: sc)
                    nd.name = "mine|\(key)|\(pr.kind.rawValue)"
                    setCategory(nd, CAT_MINE)
                    mins.append(nd)
                }
            }
        }
        var decor: SCNNode? = nil
        var ms: [SCNMaterial] = []
        if let g = batch.geometry() {
            let dn = SCNNode(geometry: g)
            dn.castsShadow = true
            dn.categoryBitMask = CAT_WORLD
            ms += g.materials
            decor = dn
        }
        for m in mins { allMaterials(m, into: &ms) }
        return Chunk(decor: decor, minables: mins, mats: ms)
    }

    /// Chunks that should exist around a planet-local point.
    func wantedChunks(near local: V3, radius: Float) -> [(ChunkKey, Float)] {
        let d = simd_normalize(local)
        let n = surf.N
        let nc = n / PlanetObj.CS
        let chunkW = Float(PlanetObj.CS) * 2 * spec.radius / Float(n) * 0.55
        let rc = Int(ceil(radius / chunkW)) + 1
        var out: [(ChunkKey, Float)] = []
        for f in 0..<6 {
            let F = FACES[f]
            let dn = simd_dot(d, F.n)
            if dn < 0.2 { continue }
            let a = simd_dot(d, F.u) / dn, b = simd_dot(d, F.v) / dn
            if abs(a) > 1.5 || abs(b) > 1.5 { continue }
            let cx = Int((a + 1) * 0.5 * Float(nc)), cy = Int((b + 1) * 0.5 * Float(nc))
            for cj in max(0, cy - rc)...min(nc - 1, cy + rc) {
                for ci in max(0, cx - rc)...min(nc - 1, cx + rc) {
                    let ca = -1 + 2 * (Float(ci) + 0.5) / Float(nc), cb = -1 + 2 * (Float(cj) + 0.5) / Float(nc)
                    let cd = dirOf(f, ca, cb)
                    let arc = acos(max(-1, min(1, simd_dot(cd, d)))) * spec.radius
                    if arc < radius { out.append((ChunkKey(f: f, ci: ci, cj: cj), arc)) }
                }
            }
        }
        return out
    }
}

// MARK: - Plant and rock designs for each biome

func buildFlora(spec: PlanetSpec, r: inout RNG) -> [Proto] {
    let h = spec.hue
    var list: [Proto] = []
    let f = spec.flora
    func add(_ n: SCNNode, _ k: ObjKind, _ p: Float, _ a: Float, _ b: Float, slope: Float = 0.7) {
        list.append(Proto(node: n, kind: k, prob: p * (k == .decor ? f * 2.2 : 1), minS: a, maxS: b, maxSlope: slope))
    }
    let rockM = pbr(spec.rock * 0.9, rough: 0.9)
    let rockG = rockGeometry(seed: spec.seed ^ 0x40C)
    rockG.materials = [rockM]
    let rock = SCNNode(geometry: rockG)
    let rockG2 = rockGeometry(seed: spec.seed ^ 0x40D, squash: 0.9)
    rockG2.materials = [rockM]
    let boulder = SCNNode(geometry: rockG2)

    // the special glowing star crystal (fuel for the warp drive)
    let cg = crystalGeometry(height: 2.6, radius: 0.55)
    let cmat = pbr(V3(0.4, 0.95, 1.0), rough: 0.15, metal: 0.2, emit: V3(0.2, 0.85, 1.0), emitI: 2.5)
    cg.materials = [cmat]
    let crystal = SCNNode()
    for k in 0..<3 {
        let c = SCNNode(geometry: cg)
        c.simdPosition = V3(Float(k - 1) * 0.5, 0, Float(k % 2) * 0.4)
        c.simdEulerAngles = V3(Float(k - 1) * 0.3, Float(k) * 1.2, Float(k - 1) * 0.25)
        c.simdScale = V3(repeating: k == 1 ? 1 : 0.65)
        crystal.addChildNode(c)
    }
    let beamG = SCNCylinder(radius: 0.35, height: 120)
    let bm = SCNMaterial()
    bm.lightingModel = .constant
    bm.diffuse.contents = NSColor(srgbRed: 0.3, green: 0.9, blue: 1.0, alpha: 0.18)
    bm.blendMode = .add
    bm.writesToDepthBuffer = false
    beamG.materials = [bm]
    let beam = SCNNode(geometry: beamG)
    beam.simdPosition = V3(0, 60, 0)
    beam.castsShadow = false
    crystal.addChildNode(beam)

    // glowing pods: collect them for "bio"
    let pod = SCNNode()
    let podM = pbr(hsv(h + 0.5, 0.6, 0.9), rough: 0.35, emit: hsv(h + 0.5, 0.7, 1), emitI: 0.9)
    let stemM = pbr(hsv(h, 0.5, 0.35), rough: 0.8)
    let stemG = SCNCylinder(radius: 0.06, height: 0.8); stemG.materials = [stemM]
    let st = SCNNode(geometry: stemG); st.simdPosition = V3(0, 0.4, 0); pod.addChildNode(st)
    let pg = SCNSphere(radius: 0.38); pg.segmentCount = 16; pg.materials = [podM]
    let pb = SCNNode(geometry: pg); pb.simdPosition = V3(0, 0.95, 0); pb.simdScale = V3(1, 1.3, 1); pod.addChildNode(pb)

    func tree(trunk: V3, leaves: V3, round: Bool) -> SCNNode {
        let n = SCNNode()
        let tg = SCNCylinder(radius: 0.28, height: 4.2); tg.radialSegmentCount = 8
        tg.materials = [pbr(trunk, rough: 0.9)]
        let t = SCNNode(geometry: tg); t.simdPosition = V3(0, 2.1, 0); n.addChildNode(t)
        let lm = pbr(leaves, rough: 0.8)
        if round {
            for (p, s) in [(V3(0, 5.0, 0), Float(2.0)), (V3(1.0, 4.2, 0.3), 1.4), (V3(-0.9, 4.4, -0.4), 1.5), (V3(0.2, 6.1, -0.2), 1.3)] {
                let sg = SCNSphere(radius: CGFloat(s)); sg.segmentCount = 12; sg.materials = [lm]
                let sn = SCNNode(geometry: sg); sn.simdPosition = p; n.addChildNode(sn)
            }
        } else {
            for k in 0..<4 {
                let cg = SCNCone(topRadius: 0, bottomRadius: CGFloat(2.3 - Float(k) * 0.45), height: 2.6); cg.radialSegmentCount = 9
                cg.materials = [lm]
                let cn = SCNNode(geometry: cg); cn.simdPosition = V3(0, 3.0 + Float(k) * 1.4, 0); n.addChildNode(cn)
            }
        }
        return n
    }
    func bush(_ c: V3) -> SCNNode {
        let n = SCNNode()
        let m = pbr(c, rough: 0.85)
        for (p, s) in [(V3(0, 0.5, 0), Float(0.75)), (V3(0.55, 0.4, 0.2), 0.55), (V3(-0.5, 0.38, -0.2), 0.6)] {
            let g = SCNSphere(radius: CGFloat(s)); g.segmentCount = 10; g.materials = [m]
            let sn = SCNNode(geometry: g); sn.simdPosition = p; n.addChildNode(sn)
        }
        return n
    }
    func flower(_ c: V3) -> SCNNode {
        let n = SCNNode()
        let sg = SCNCylinder(radius: 0.04, height: 0.9); sg.radialSegmentCount = 5; sg.materials = [stemM]
        let s = SCNNode(geometry: sg); s.simdPosition = V3(0, 0.45, 0); n.addChildNode(s)
        let pm = pbr(c, rough: 0.5, emit: c, emitI: 0.15)
        let pg = SCNSphere(radius: 0.22); pg.segmentCount = 8; pg.materials = [pm]
        for k in 0..<5 {
            let a = Float(k) / 5 * 2 * .pi
            let p = SCNNode(geometry: pg)
            p.simdPosition = V3(cos(a) * 0.2, 0.92, sin(a) * 0.2)
            p.simdScale = V3(1, 0.35, 1)
            n.addChildNode(p)
        }
        let cg = SCNSphere(radius: 0.12); cg.materials = [pbr(V3(1, 0.85, 0.2), rough: 0.6)]
        let cn = SCNNode(geometry: cg); cn.simdPosition = V3(0, 0.95, 0); n.addChildNode(cn)
        return n
    }

    switch spec.biome {
    case .lush:
        add(tree(trunk: V3(0.35, 0.24, 0.15), leaves: hsv(h + 0.02, 0.6, 0.45), round: true), .decor, 0.03, 0.8, 1.6)
        add(tree(trunk: V3(0.3, 0.22, 0.15), leaves: hsv(h + 0.06, 0.55, 0.35), round: false), .decor, 0.012, 0.8, 1.4)
        add(bush(hsv(h, 0.55, 0.42)), .decor, 0.04, 0.7, 1.4)
        add(flower(hsv(r.range(0.85, 1.05), 0.65, 1)), .decor, 0.03, 0.8, 1.3)
        add(flower(hsv(r.range(0.1, 0.17), 0.7, 1)), .decor, 0.025, 0.8, 1.3)
        add(rock, .rock, 0.01, 0.6, 1.8)
        add(pod, .pod, 0.004, 0.9, 1.3)
    case .desert:
        let cact = SCNNode()
        let cm = pbr(hsv(0.3, 0.5, 0.42), rough: 0.7)
        let body = SCNCapsule(capRadius: 0.45, height: 4.2); body.materials = [cm]
        let b = SCNNode(geometry: body); b.simdPosition = V3(0, 2.1, 0); cact.addChildNode(b)
        for s: Float in [-1, 1] {
            let arm = SCNCapsule(capRadius: 0.3, height: 1.8); arm.materials = [cm]
            let an = SCNNode(geometry: arm); an.simdPosition = V3(s * 0.85, 2.5 + s * 0.3, 0); cact.addChildNode(an)
            let link = SCNCapsule(capRadius: 0.25, height: 1.0); link.materials = [cm]
            let ln = SCNNode(geometry: link); ln.simdPosition = V3(s * 0.5, 1.9 + s * 0.3, 0); ln.simdEulerAngles = V3(0, 0, .pi / 2); cact.addChildNode(ln)
        }
        add(cact, .decor, 0.012, 0.8, 1.5, slope: 0.4)
        add(bush(hsv(0.12, 0.35, 0.45)), .decor, 0.015, 0.5, 1.0)
        add(rock, .rock, 0.025, 0.6, 2.2)
        add(boulder, .decor, 0.006, 2, 4)
        add(pod, .pod, 0.002, 0.9, 1.3)
    case .frozen:
        add(tree(trunk: V3(0.28, 0.2, 0.15), leaves: V3(0.2, 0.38, 0.3), round: false), .decor, 0.035, 0.8, 1.6)
        let ice = SCNNode(geometry: crystalGeometry(height: 2.5, radius: 0.6, sides: 5))
        ice.geometry!.materials = [pbr(V3(0.75, 0.88, 1.0), rough: 0.1, metal: 0.1)]
        add(ice, .decor, 0.01, 0.6, 1.6)
        add(bush(V3(0.85, 0.9, 0.95)), .decor, 0.015, 0.5, 1.0)
        add(rock, .rock, 0.012, 0.6, 1.8)
        add(pod, .pod, 0.002, 0.9, 1.3)
    case .toxic:
        func mush(_ cap: V3, _ glow: Float) -> SCNNode {
            let n = SCNNode()
            let sg = SCNCylinder(radius: 0.35, height: 3.5); sg.materials = [pbr(V3(0.9, 0.88, 0.78), rough: 0.7)]
            let s = SCNNode(geometry: sg); s.simdPosition = V3(0, 1.75, 0); n.addChildNode(s)
            let cgm = SCNSphere(radius: 2.0); cgm.segmentCount = 16
            cgm.materials = [pbr(cap, rough: 0.5, emit: cap, emitI: glow)]
            let c = SCNNode(geometry: cgm); c.simdPosition = V3(0, 3.6, 0); c.simdScale = V3(1, 0.5, 1); n.addChildNode(c)
            return n
        }
        add(mush(hsv(h + 0.6, 0.6, 0.75), 0.4), .decor, 0.03, 0.6, 1.8)
        add(mush(hsv(h + 0.45, 0.6, 0.8), 0.25), .decor, 0.015, 0.5, 1.2)
        add(bush(hsv(h + 0.1, 0.6, 0.5)), .decor, 0.03, 0.6, 1.2)
        add(rock, .rock, 0.01, 0.6, 1.6)
        add(pod, .pod, 0.006, 0.9, 1.4)
    case .ocean:
        let palm = SCNNode()
        let tm = pbr(V3(0.5, 0.38, 0.25), rough: 0.9)
        for k in 0..<5 {
            let sg = SCNCylinder(radius: CGFloat(0.26 - Float(k) * 0.03), height: 1.3); sg.radialSegmentCount = 7; sg.materials = [tm]
            let s = SCNNode(geometry: sg); s.simdPosition = V3(Float(k * k) * 0.05, 0.65 + Float(k) * 1.2, 0)
            s.simdEulerAngles = V3(0, 0, -Float(k) * 0.06); palm.addChildNode(s)
        }
        let lm = pbr(hsv(0.3, 0.65, 0.45), rough: 0.7)
        for k in 0..<7 {
            let a = Float(k) / 7 * 2 * .pi
            let fg = SCNBox(width: 3.2, height: 0.06, length: 0.7, chamferRadius: 0.03); fg.materials = [lm]
            let fp = SCNNode(); fp.simdPosition = V3(0.8, 6.3, 0); fp.simdEulerAngles = V3(0, a, 0)
            let fn = SCNNode(geometry: fg); fn.simdPosition = V3(1.5, -0.35, 0); fn.simdEulerAngles = V3(0, 0, -0.35)
            fp.addChildNode(fn); palm.addChildNode(fp)
        }
        add(palm, .decor, 0.025, 0.8, 1.3, slope: 0.5)
        add(bush(hsv(0.32, 0.6, 0.45)), .decor, 0.03, 0.6, 1.2)
        add(flower(hsv(r.range(0.9, 1.0), 0.6, 1)), .decor, 0.035, 0.8, 1.3)
        add(rock, .rock, 0.008, 0.6, 1.6)
        add(pod, .pod, 0.004, 0.9, 1.3)
    case .lava:
        let spikeG = crystalGeometry(height: 4, radius: 0.7, sides: 5)
        spikeG.materials = [pbr(V3(0.08, 0.07, 0.08), rough: 0.2, metal: 0.3)]
        add(SCNNode(geometry: spikeG), .decor, 0.02, 0.6, 2.0)
        let ember = SCNNode(geometry: crystalGeometry(height: 1.6, radius: 0.4))
        ember.geometry!.materials = [pbr(V3(1, 0.4, 0.1), rough: 0.3, emit: V3(1, 0.35, 0.05), emitI: 2.0)]
        add(ember, .decor, 0.01, 0.6, 1.3)
        add(rock, .rock, 0.03, 0.6, 2.0)
        add(boulder, .decor, 0.008, 2, 4)
        add(pod, .pod, 0.0015, 0.9, 1.3)
    case .crystal:
        func spire(_ c: V3) -> SCNNode {
            let n = SCNNode()
            let g = crystalGeometry(height: 6, radius: 0.9)
            g.materials = [pbr(c, rough: 0.1, metal: 0.25, emit: c, emitI: 0.35)]
            for k in 0..<3 {
                let s = SCNNode(geometry: g)
                s.simdPosition = V3(Float(k - 1) * 0.8, 0, Float(k % 2) * 0.6)
                s.simdEulerAngles = V3(Float(k - 1) * 0.25, Float(k) * 0.9, Float(1 - k) * 0.2)
                s.simdScale = V3(repeating: k == 1 ? 1 : 0.6)
                n.addChildNode(s)
            }
            return n
        }
        add(spire(hsv(h + 0.05, 0.45, 0.95)), .decor, 0.025, 0.6, 1.6)
        add(spire(hsv(h - 0.25, 0.45, 0.95)), .decor, 0.015, 0.5, 1.2)
        add(bush(hsv(h + 0.4, 0.4, 0.55)), .decor, 0.03, 0.6, 1.2)
        add(flower(hsv(h + 0.2, 0.5, 1)), .decor, 0.03, 0.8, 1.3)
        add(rock, .rock, 0.01, 0.6, 1.6)
        add(pod, .pod, 0.004, 0.9, 1.3)
    case .barren:
        add(rock, .rock, 0.04, 0.6, 2.4)
        add(boulder, .decor, 0.012, 2, 5)
        add(pod, .pod, 0.001, 0.9, 1.3)
    }
    add(crystal, .crystal, spec.biome == .lush ? 0.0012 : 0.0009, 0.9, 1.2, slope: 0.9)
    return list
}
