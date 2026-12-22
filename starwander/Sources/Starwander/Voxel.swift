import Foundation
import SceneKit
import simd

// Block materials (0 = air)
let AIR: UInt8 = 0
let TOP: UInt8 = 1
let SOIL: UInt8 = 2
let ROCK: UInt8 = 3
let SAND: UInt8 = 4
let MAT_NAMES: [UInt8: String] = [TOP: "Turf", SOIL: "Soil", ROCK: "Rock", SAND: "Sand", 5: "Concrete", 6: "Metal", 7: "Glass", 8: "Light",
                                  9: "Wood", 10: "Carpet", 11: "Plant", 12: "Carpet", 13: "Paint"]

/// A chunk of 32 × 32 × 32 blocks, addressed in the planet's own (unrotated) axes.
struct CK: Hashable { var x: Int32; var y: Int32; var z: Int32 }

@inline(__always) func fdiv(_ a: Int32, _ b: Int32) -> Int32 { a >= 0 ? a / b : -((-a + b - 1) / b) }

/// The differences of one chunk: block index → absolute material. Only blocks that differ from the formula.
final class ChunkDiff {
    var cells: [UInt16: UInt8] = [:]
    var editTime: Double = 0 { didSet { nextCheck = 0 } }
    var nextCheck: Double = 0      // erosion: nothing in this chunk expires before this game time
}

struct VoxMesh {
    var pos: [Float] = []
    var nor: [Float] = []
    var col: [Float] = []
    var uv: [Float] = []
    var idx: [UInt32] = []
    var idxLight: [UInt32] = []
    var byMat: [UInt8: [UInt32]] = [:]
    var count: Int { pos.count / 3 }
}

/// The block layer of one planet: World = Formula + Differences.
final class VoxelWorld {
    static let CS: Int32 = 32
    let planet: PlanetObj
    let bs: Float
    let fileURL: URL
    let material = SCNMaterial()
    let lightMaterial = SCNMaterial()
    let farMaterial = SCNMaterial()
    let farLight = SCNMaterial()
    var city: CityPlan?
    private(set) var cityMats: [UInt8: SCNMaterial] = [:]
    private(set) var cityFarMats: [UInt8: SCNMaterial] = [:]
    private var diffs: [CK: ChunkDiff] = [:]
    private let lock = NSLock()
    private(set) var dirty = false
    private(set) var savedBytes = 0
    private let soilC: V3, rockC: V3, sandC: V3

    var chunkM: Float { Float(VoxelWorld.CS) * bs }

    init(planet: PlanetObj, systemIndex: Int, blockSize: Float) {
        self.planet = planet
        fileURL = SaveDir.system(systemIndex).appendingPathComponent("\(planet.spec.seed).vox")
        let loaded = VoxelWorld.read(fileURL)
        bs = loaded?.bs ?? blockSize
        diffs = loaded?.diffs ?? [:]
        savedBytes = loaded?.bytes ?? 0
        let s = planet.spec
        soilC = linear(mix3(s.rock, V3(0.52, 0.38, 0.24), 0.6))
        rockC = linear(s.rock)
        sandC = linear(s.sand)
        material.lightingModel = .physicallyBased
        material.diffuse.contents = DetailTex.shared.diffuse
        material.roughness.contents = NSNumber(value: 0.92)
        material.metalness.contents = NSNumber(value: 0.0)
        material.shaderModifiers = [.fragment: FOG_MOD]
        planet.mats.append(material)
        lightMaterial.lightingModel = .constant
        lightMaterial.diffuse.contents = NSColor.black
        lightMaterial.emission.contents = NSColor(srgbRed: 1, green: 0.85, blue: 0.55, alpha: 1)
        lightMaterial.emission.intensity = 4
        // the far-away city: same look, but cut out where the real blocks are drawn
        farMaterial.lightingModel = .physicallyBased
        farMaterial.diffuse.contents = DetailTex.shared.diffuse
        farMaterial.roughness.contents = NSNumber(value: 0.85)
        farMaterial.shaderModifiers = [.fragment: TERRAIN_MOD]
        farLight.lightingModel = .constant
        farLight.diffuse.contents = NSColor.black
        farLight.emission.contents = NSColor(srgbRed: 1, green: 0.85, blue: 0.55, alpha: 1)
        farLight.emission.intensity = 4
        farLight.shaderModifiers = [.fragment: TERRAIN_MOD]
        for m in [farMaterial, farLight] {
            setV4(m, "cutMin", V4(1e9, 1e9, 1e9, 0)); setV4(m, "cutMax", V4(-1e9, -1e9, -1e9, 0))
            setV4(m, "fogColor", V4(0, 0, 0, 1)); setV4(m, "fogParams", V4(100, 200, 0, 0))
        }
        planet.cutMats += [farMaterial, farLight]
        planet.mats.append(farMaterial)
        // building materials: real textures and physical properties per material
        for m in [CONCRETE, METAL, GLASS, LIGHTB, WOOD, CARPET, CARPET2, PLANTB, PAINT, PAVER, ASPHALT, BRICK, GRASSB, SOLAR, ROOFTILE, STONE, WATERB] + FACADES {
            for far in [false, true] {
                let mt = SCNMaterial()
                if m == LIGHTB {
                    mt.lightingModel = .constant
                    mt.diffuse.contents = NSColor.black
                    mt.emission.contents = NSColor(srgbRed: 1, green: 0.86, blue: 0.6, alpha: 1)
                    mt.emission.intensity = 4
                } else {
                    mt.lightingModel = .physicallyBased
                    mt.diffuse.contents = BuildingTex.shared.images[m]
                    mt.diffuse.wrapS = .repeat; mt.diffuse.wrapT = .repeat
                    mt.diffuse.mipFilter = .linear
                    let t = 1 / (BuildingTex.tile[m] ?? 2)
                    mt.diffuse.contentsTransform = SCNMatrix4MakeScale(CGFloat(t), CGFloat(t), 1)
                    let (rough, metal): (Float, Float) = m == GLASS ? (0.06, 0.65) : m == METAL ? (0.32, 0.85) : m == WOOD ? (0.55, 0) : m == PAINT ? (0.8, 0)
                        : m == SOLAR ? (0.18, 0.6) : m == WATERB ? (0.05, 0.4) : m == ROOFTILE ? (0.7, 0) : m == ASPHALT ? (0.95, 0) : (0.85, 0)
                    mt.roughness.contents = NSNumber(value: rough)
                    mt.metalness.contents = NSNumber(value: metal)
                    if m == GLASS {
                        mt.emission.contents = NSColor(srgbRed: 1, green: 0.78, blue: 0.45, alpha: 1)    // lit windows at night
                        mt.emission.intensity = 0
                    }
                }
                mt.shaderModifiers = [.fragment: far ? TERRAIN_MOD : FOG_MOD]
                setV4(mt, "fogColor", V4(0, 0, 0, 1)); setV4(mt, "fogParams", V4(100, 200, 0, 0))
                if far {
                    setV4(mt, "cutMin", V4(1e9, 1e9, 1e9, 0)); setV4(mt, "cutMax", V4(-1e9, -1e9, -1e9, 0))
                    planet.cutMats.append(mt)
                    cityFarMats[m] = mt
                } else {
                    cityMats[m] = mt
                }
                planet.mats.append(mt)
            }
        }
    }

    // MARK: Formula and differences

    /// The formula: what this block is when nobody has changed it.
    func baseMat(_ x: Int32, _ y: Int32, _ z: Int32) -> UInt8 { baseMat(x, y, z, planet.ground()) }

    func baseMat(_ x: Int32, _ y: Int32, _ z: Int32, _ es: PlanetObj.Ground) -> UInt8 {
        let p = V3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5) * bs
        let r = simd_length(p)
        let d = p / r
        let sr = planet.surfR(d, es)
        let depth = sr - r
        if depth < 0 { return AIR }
        if depth < 0.35, let c = es.city, c.paved(d, planet.natR(d, es.es)) { return CONCRETE }
        let sandy = planet.spec.biome == .desert || (planet.hasSea && sr < planet.seaR + 0.8)
        if depth < bs * 1.01 { return sandy ? SAND : TOP }
        if depth < 0.9 { return sandy ? SAND : SOIL }
        return ROCK
    }

    @inline(__always) static func split(_ x: Int32, _ y: Int32, _ z: Int32) -> (CK, UInt16) {
        let ck = CK(x: fdiv(x, CS), y: fdiv(y, CS), z: fdiv(z, CS))
        let lx = x - ck.x * CS, ly = y - ck.y * CS, lz = z - ck.z * CS
        return (ck, UInt16(lx + ly * CS + lz * CS * CS))
    }

    /// The formula including plans: what a city has built here so far, else the natural ground.
    func formulaMat(_ x: Int32, _ y: Int32, _ z: Int32) -> UInt8 {
        if let c = city, let m = c.mat(SIMD3(x, y, z)) { return m }
        return baseMat(x, y, z)
    }

    /// What the block really is: the difference if there is one, else the formula.
    func mat(_ x: Int32, _ y: Int32, _ z: Int32) -> UInt8 {
        let (ck, i) = VoxelWorld.split(x, y, z)
        lock.lock()
        let m = diffs[ck]?.cells[i]
        lock.unlock()
        return m ?? formulaMat(x, y, z)
    }

    func solidAt(_ local: V3) -> Bool {
        let c = local / bs
        return mat(Int32(floor(c.x)), Int32(floor(c.y)), Int32(floor(c.z))) != AIR
    }

    /// Sets a block. A difference that equals the formula is deleted straight away.
    @discardableResult
    func set(_ x: Int32, _ y: Int32, _ z: Int32, _ m: UInt8, time: Double) -> Bool {
        let base = formulaMat(x, y, z)
        let (ck, i) = VoxelWorld.split(x, y, z)
        lock.lock(); defer { lock.unlock() }
        let cd = diffs[ck]
        let cur = cd?.cells[i] ?? base
        if cur == m { return false }
        if m == base {
            cd?.cells[i] = nil
            if cd?.cells.isEmpty == true { diffs[ck] = nil }
        } else {
            let d = cd ?? ChunkDiff()
            d.cells[i] = m
            d.editTime = time
            diffs[ck] = d
        }
        dirty = true
        return true
    }

    var stats: (blocks: Int, chunks: Int) {
        lock.lock(); defer { lock.unlock() }
        return (diffs.values.reduce(0) { $0 + $1.cells.count }, diffs.count)
    }

    /// Returns all chunks a changed block touches (its own plus neighbours whose faces change).
    static func touched(_ x: Int32, _ y: Int32, _ z: Int32, into s: inout Set<CK>) {
        let (ck, _) = split(x, y, z)
        s.insert(ck)
        let lx = x - ck.x * CS, ly = y - ck.y * CS, lz = z - ck.z * CS
        if lx == 0 { s.insert(CK(x: ck.x - 1, y: ck.y, z: ck.z)) }
        if lx == CS - 1 { s.insert(CK(x: ck.x + 1, y: ck.y, z: ck.z)) }
        if ly == 0 { s.insert(CK(x: ck.x, y: ck.y - 1, z: ck.z)) }
        if ly == CS - 1 { s.insert(CK(x: ck.x, y: ck.y + 1, z: ck.z)) }
        if lz == 0 { s.insert(CK(x: ck.x, y: ck.y, z: ck.z - 1)) }
        if lz == CS - 1 { s.insert(CK(x: ck.x, y: ck.y, z: ck.z + 1)) }
    }

    // MARK: Chunks

    enum Kind { case air, solid, surface }

    func classify(_ c: CK) -> Kind {
        lock.lock(); let has = diffs[c] != nil; lock.unlock()
        if has { return .surface }
        let s = chunkM
        let o = V3(Float(c.x), Float(c.y), Float(c.z)) * s
        let margin = s * 0.9 + 0.6
        let es = planet.ground()
        var allAir = true, allSolid = true
        for k in 0..<27 {
            let p = o + V3(Float(k % 3), Float((k / 3) % 3), Float(k / 9)) * (s * 0.5)
            let r = simd_length(p)
            let sr = planet.surfR(p / r, es)
            if r - sr < margin { allAir = false }
            if sr - r < margin { allSolid = false }
        }
        return allAir ? .air : (allSolid ? .solid : .surface)
    }

    private static let faces: [(n: SIMD3<Int32>, c: [V3])] = {
        let raw: [(SIMD3<Int32>, [V3])] = [
            (SIMD3(1, 0, 0), [V3(1, 0, 0), V3(1, 1, 0), V3(1, 1, 1), V3(1, 0, 1)]),
            (SIMD3(-1, 0, 0), [V3(0, 0, 0), V3(0, 0, 1), V3(0, 1, 1), V3(0, 1, 0)]),
            (SIMD3(0, 1, 0), [V3(0, 1, 0), V3(0, 1, 1), V3(1, 1, 1), V3(1, 1, 0)]),
            (SIMD3(0, -1, 0), [V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1)]),
            (SIMD3(0, 0, 1), [V3(0, 0, 1), V3(1, 0, 1), V3(1, 1, 1), V3(0, 1, 1)]),
            (SIMD3(0, 0, -1), [V3(0, 0, 0), V3(0, 1, 0), V3(1, 1, 0), V3(1, 0, 0)]),
        ]
        // make every face counter-clockwise seen from outside
        return raw.map { n, c in
            let nv = V3(Float(n.x), Float(n.y), Float(n.z))
            let cr = simd_cross(c[1] - c[0], c[2] - c[0])
            return simd_dot(cr, nv) > 0 ? (n, c) : (n, Array(c.reversed()))
        }
    }()

    /// Builds the visible faces of one chunk (positions relative to the chunk corner).
    func mesh(_ c: CK) -> VoxMesh {
        let CS = Int(VoxelWorld.CS)
        let P = CS + 2
        var pad = [UInt8](repeating: 0, count: P * P * P)
        let ox = c.x * VoxelWorld.CS, oy = c.y * VoxelWorld.CS, oz = c.z * VoxelWorld.CS
        // one thread per chunk (many chunks are built side by side)
        let es = planet.ground()
        for zi in 0..<P {
            for yi in 0..<P {
                for xi in 0..<P {
                    pad[zi * P * P + yi * P + xi] = baseMat(ox + Int32(xi) - 1, oy + Int32(yi) - 1, oz + Int32(zi) - 1, es)
                }
            }
        }
        // lay the city's finished jobs, then the differences, of this chunk and its 6 neighbours over the formula

        lock.lock()
        var snaps: [(SIMD3<Int32>, [UInt16: UInt8])] = []
        for d in [SIMD3<Int32>(0, 0, 0), SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)] {
            if let cd = diffs[CK(x: c.x + d.x, y: c.y + d.y, z: c.z + d.z)] { snaps.append((d, cd.cells)) }
        }
        lock.unlock()
        for (d, cells) in snaps {
            for (i, m) in cells {
                let ii = Int(i)
                let lx = ii % CS + Int(d.x) * CS, ly = (ii / CS) % CS + Int(d.y) * CS, lz = ii / (CS * CS) + Int(d.z) * CS
                if lx < -1 || ly < -1 || lz < -1 || lx > CS || ly > CS || lz > CS { continue }
                pad[(lz + 1) * P * P + (ly + 1) * P + (lx + 1)] = m
            }
        }
        return emit(pad, c)
    }

    private func emit(_ pad: [UInt8], _ c: CK, skip: UInt8 = 250, cell: Float? = nil) -> VoxMesh {
        let CS = Int(VoxelWorld.CS)
        let P = CS + 2
        let ox = c.x * VoxelWorld.CS, oy = c.y * VoxelWorld.CS, oz = c.z * VoxelWorld.CS
        var out = VoxMesh()
        let bs = cell ?? self.bs
        let seed = planet.spec.seed
        for lz in 0..<CS {
            for ly in 0..<CS {
                for lx in 0..<CS {
                    let m = pad[(lz + 1) * P * P + (ly + 1) * P + (lx + 1)]
                    if m == AIR || m == skip { continue }
                    var topC: V3? = nil
                    for f in VoxelWorld.faces {
                        let nx = lx + Int(f.n.x), ny = ly + Int(f.n.y), nz = lz + Int(f.n.z)
                        if pad[(nz + 1) * P * P + (ny + 1) * P + (nx + 1)] != AIR { continue }
                        let gx = ox + Int32(lx), gy = oy + Int32(ly), gz = oz + Int32(lz)
                        var col: V3
                        switch m {
                        case TOP:
                            if topC == nil {
                                let p = V3(Float(gx) + 0.5, Float(gy) + 0.5, Float(gz) + 0.5) * bs
                                let d = simd_normalize(p)
                                let h = planet.height(d)
                                let e: Float = 0.004
                                let F = FACES[planet.surf.faceCoords(d).0]
                                let h1 = planet.height(simd_normalize(d + F.u * e)), h2 = planet.height(simd_normalize(d + F.v * e))
                                let slope = min(1, (abs(h1 - h) + abs(h2 - h)) / (planet.R * e) * 0.5)
                                topC = linear(planet.surf.color(h, slope * slope, d))
                            }
                            col = topC!
                        case SOIL: col = soilC
                        case SAND: col = sandC
                        case CONCRETE: col = V3(0.62, 0.62, 0.65)
                        case METAL: col = V3(0.16, 0.18, 0.22)
                        case GLASS: col = V3(0.18, 0.42, 0.62)
                        case LIGHTB: col = V3(1, 1, 1)
                        case WOOD: col = V3(0.5, 0.32, 0.18)
                        case CARPET: col = V3(0.55, 0.14, 0.17)
                        case CARPET2: col = V3(0.18, 0.3, 0.55)
                        case PLANTB: col = V3(0.16, 0.5, 0.18)
                        case PAINT: col = V3(0.86, 0.83, 0.76)
                        default: col = rockC
                        }
                        let hv = hashF(Int(gx), Int(gy), Int(gz), seed)
                        var shade: Float = 0.9 + 0.16 * hv
                        let fn = V3(Float(f.n.x), Float(f.n.y), Float(f.n.z))
                        let up = simd_normalize(V3(Float(gx), Float(gy), Float(gz)))
                        let facing = simd_dot(fn, up)
                        shade *= facing > 0.5 ? 1.0 : (facing < -0.5 ? 0.75 : 0.97)
                        col *= shade
                        let base = UInt32(out.count)
                        let uo = V3(Float(hashU(Int(gx), Int(gy), Int(gz), 7) & 3), Float(hashU(Int(gz), Int(gx), Int(gy), 9) & 3), 0) * 0.25
                        for (k, cv) in f.c.enumerated() {
                            let v = (V3(Float(lx), Float(ly), Float(lz)) + cv) * bs
                            out.pos += [v.x, v.y, v.z]
                            out.nor += [fn.x, fn.y, fn.z]
                            out.col += [col.x, col.y, col.z]
                            let uvk: [(Float, Float)] = [(0, 0), (1, 0), (1, 1), (0, 1)]
                            out.uv += [uo.x + uvk[k].0 * 0.25, uo.y + uvk[k].1 * 0.25]
                        }
                        if m == LIGHTB { out.idxLight += [base, base + 1, base + 2, base, base + 2, base + 3] }
                        else { out.idx += [base, base + 1, base + 2, base, base + 2, base + 3] }
                    }
                }
            }
        }
        return out
    }

    /// City meshes: one part per material, each with its own textured material.
    func cityGeometry(_ m: VoxMesh, far: Bool) -> SCNGeometry? {
        if m.count == 0 || m.byMat.isEmpty { return nil }
        let g0 = m.pos.withUnsafeBufferPointer { pp in
            m.nor.withUnsafeBufferPointer { np in
                m.col.withUnsafeBufferPointer { cp in
                    m.uv.withUnsafeBufferPointer { up in
                        buildGeometry(pos: pp.baseAddress!, nor: np.baseAddress!, col: cp.baseAddress!, uv: up.baseAddress!, count: m.count, indices: [0, 0, 0])
                    }
                }
            }
        }
        var els: [SCNGeometryElement] = []
        var mats: [SCNMaterial] = []
        for (mat, idx) in m.byMat.sorted(by: { $0.key < $1.key }) where !idx.isEmpty {
            els.append(idx.withUnsafeBufferPointer { SCNGeometryElement(data: Data(buffer: $0), primitiveType: .triangles, primitiveCount: idx.count / 3, bytesPerIndex: 4) })
            mats.append((far ? cityFarMats[mat] : cityMats[mat]) ?? material)
        }
        let g = SCNGeometry(sources: g0.sources, elements: els)
        g.materials = mats
        return g
    }

    /// Windows glow at night.
    func setNight(_ n: Float) {
        for m in [cityMats[GLASS], cityFarMats[GLASS]] { m?.emission.intensity = CGFloat(n * 1.6) }
    }

    func geometry(_ m: VoxMesh, far: Bool = false) -> SCNGeometry? {
        if m.count == 0 { return nil }
        let g = m.pos.withUnsafeBufferPointer { pp in
            m.nor.withUnsafeBufferPointer { np in
                m.col.withUnsafeBufferPointer { cp in
                    m.uv.withUnsafeBufferPointer { up in
                        buildGeometry(pos: pp.baseAddress!, nor: np.baseAddress!, col: cp.baseAddress!, uv: up.baseAddress!, count: m.count, indices: m.idx)
                    }
                }
            }
        }
        if m.idxLight.isEmpty {
            g.materials = [far ? farMaterial : material]
            return g
        }
        // a second part for glowing light blocks
        let el = m.idxLight.withUnsafeBufferPointer { SCNGeometryElement(data: Data(buffer: $0), primitiveType: .triangles, primitiveCount: m.idxLight.count / 3, bytesPerIndex: 4) }
        let g2 = SCNGeometry(sources: g.sources, elements: g.elements + [el])
        g2.materials = far ? [farMaterial, farLight] : [material, lightMaterial]
        return g2
    }

    // MARK: Pointing, digging and building

    /// Steps through the blocks along a ray. Returns the first solid block, the side it was entered from, and the distance.
    func raycast(from o: V3, dir: V3, maxDist: Float) -> (cell: SIMD3<Int32>, normal: SIMD3<Int32>, dist: Float)? {
        let p = o / bs
        var cell = SIMD3<Int32>(Int32(floor(p.x)), Int32(floor(p.y)), Int32(floor(p.z)))
        let step = SIMD3<Int32>(dir.x > 0 ? 1 : -1, dir.y > 0 ? 1 : -1, dir.z > 0 ? 1 : -1)
        var tMax = V3.zero, tDelta = V3.zero
        for k in 0..<3 {
            let dk = dir[k]
            if abs(dk) < 1e-6 { tMax[k] = .infinity; tDelta[k] = .infinity; continue }
            let next = dk > 0 ? floor(p[k]) + 1 : floor(p[k])
            tMax[k] = (next - p[k]) / dk
            tDelta[k] = abs(1 / dk)
        }
        var normal = SIMD3<Int32>(0, 0, 0)
        var t: Float = 0
        let maxT = maxDist / bs
        while t <= maxT {
            if mat(cell.x, cell.y, cell.z) != AIR { return (cell, normal, t * bs) }
            if tMax.x < tMax.y && tMax.x < tMax.z {
                t = tMax.x; tMax.x += tDelta.x; cell.x += step.x; normal = SIMD3(-step.x, 0, 0)
            } else if tMax.y < tMax.z {
                t = tMax.y; tMax.y += tDelta.y; cell.y += step.y; normal = SIMD3(0, -step.y, 0)
            } else {
                t = tMax.z; tMax.z += tDelta.z; cell.z += step.z; normal = SIMD3(0, 0, -step.z)
            }
        }
        return nil
    }

    func cellCenter(_ c: SIMD3<Int32>) -> V3 { (V3(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * bs }

    /// Removes a ball of blocks. Returns how many of each material came out, and the chunks to rebuild.
    func dig(center: V3, radius: Float, time: Double) -> ([UInt8: Int], Set<CK>) {
        var got: [UInt8: Int] = [:]
        var ch = Set<CK>()
        let r = max(radius, bs * 0.5)
        let lo = SIMD3<Int32>(Int32(floor((center.x - r) / bs)), Int32(floor((center.y - r) / bs)), Int32(floor((center.z - r) / bs)))
        let hi = SIMD3<Int32>(Int32(floor((center.x + r) / bs)), Int32(floor((center.y + r) / bs)), Int32(floor((center.z + r) / bs)))
        for z in lo.z...hi.z { for y in lo.y...hi.y { for x in lo.x...hi.x {
            let c = cellCenter(SIMD3(x, y, z))
            if simd_distance(c, center) > r { continue }
            let m = mat(x, y, z)
            if m == AIR { continue }
            if city?.contains(SIMD3(x, y, z)) == true { continue }      // the robots' city can't be dug (yet)
            if set(x, y, z, AIR, time: time) {
                got[m, default: 0] += 1
                VoxelWorld.touched(x, y, z, into: &ch)
            }
        } } }
        return (got, ch)
    }

    /// Fills a ball of air with a material, skipping blocks where `blocked` says no. Uses at most `budget` blocks.
    func place(center: V3, radius: Float, mat m: UInt8, budget: Int, time: Double, blocked: (V3) -> Bool) -> (Int, Set<CK>) {
        var n = 0
        var ch = Set<CK>()
        let r = max(radius, bs * 0.5)
        let lo = SIMD3<Int32>(Int32(floor((center.x - r) / bs)), Int32(floor((center.y - r) / bs)), Int32(floor((center.z - r) / bs)))
        let hi = SIMD3<Int32>(Int32(floor((center.x + r) / bs)), Int32(floor((center.y + r) / bs)), Int32(floor((center.z + r) / bs)))
        outer: for z in lo.z...hi.z { for y in lo.y...hi.y { for x in lo.x...hi.x {
            if n >= budget { break outer }
            let c = cellCenter(SIMD3(x, y, z))
            if simd_distance(c, center) > r || blocked(c) { continue }
            if mat(x, y, z) != AIR { continue }
            if set(x, y, z, m, time: time) {
                n += 1
                VoxelWorld.touched(x, y, z, into: &ch)
            }
        } } }
        return (n, ch)
    }

    // MARK: Erosion: the natural process pulling differences back to the formula

    /// Every difference has a lifetime (a pure function of its position), so this gives the same
    /// answer whether it runs every few seconds or once after a long time away.
    func erode(now: Double, settings s: WorldSettings) -> (Set<CK>, [V3]) {
        guard s.erosionOn else { return ([], []) }
        let es = planet.ground()
        let halfLife = s.erosionHalfLifeDays * 86400
        let mean = halfLife / log(2.0)
        let seed = planet.spec.seed ^ 0xE20
        lock.lock()
        let snap = diffs.filter { $0.value.nextCheck <= now }.map { ($0.key, $0.value.cells, $0.value.editTime) }
        lock.unlock()
        var remove: [(CK, UInt16)] = []
        var nextChecks: [(CK, Double, Double)] = []
        for (ck, cells, t0) in snap {
            let age = now - t0
            if age <= 0 { continue }
            var soonest = Double.infinity
            for (i, m) in cells {
                let ii = Int32(i)
                let x = ck.x * VoxelWorld.CS + ii % VoxelWorld.CS
                let y = ck.y * VoxelWorld.CS + (ii / VoxelWorld.CS) % VoxelWorld.CS
                let z = ck.z * VoxelWorld.CS + ii / (VoxelWorld.CS * VoxelWorld.CS)
                let u = Double(max(1e-6, hashF(Int(x), Int(y), Int(z), seed)))
                let base = baseMat(x, y, z, es)
                let factor = (m != AIR && base == AIR) ? s.erosionPlacedFactor : ((m == AIR && base != AIR) ? s.erosionHoleFactor : 1)
                let life = mean * -log(u) * factor
                if age > life { remove.append((ck, i)) } else { soonest = min(soonest, life) }
            }
            nextChecks.append((ck, t0, t0 + soonest))
        }
        lock.lock()
        for (ck, t0, nc) in nextChecks where diffs[ck]?.editTime == t0 { diffs[ck]?.nextCheck = nc }
        lock.unlock()
        if remove.isEmpty { return ([], []) }
        var ch = Set<CK>()
        var foldDirs: [V3] = []
        if s.recompressOn {
            // re-compression: fold the old changes into the terrain formula (L2), keeping the material
            let vol = bs * bs * bs
            var items: [(V3, Float)] = []
            var folded = Set<CK>()
            for (ck, i) in remove {
                let ii = Int32(i)
                let x = ck.x * VoxelWorld.CS + ii % VoxelWorld.CS
                let y = ck.y * VoxelWorld.CS + (ii / VoxelWorld.CS) % VoxelWorld.CS
                let z = ck.z * VoxelWorld.CS + ii / (VoxelWorld.CS * VoxelWorld.CS)
                lock.lock(); let m = diffs[ck]?.cells[i]; lock.unlock()
                guard let mm = m else { continue }
                if city?.contains(SIMD3(x, y, z)) == true { folded.insert(ck); continue }   // robots repair their city
                let base = baseMat(x, y, z, es)
                let dir = simd_normalize(cellCenter(SIMD3(x, y, z)))
                if mm != AIR && base == AIR { items.append((dir, vol)) }
                else if mm == AIR && base != AIR { items.append((dir, -vol)) }
                folded.insert(ck)
            }
            let keys = planet.edits.addVolume(items)
            planet.edits.smooth(keys, strength: 0.35)
            // the ground shape changed around the folded blocks: rebuild those chunks and their neighbours
            for c in folded { for dz: Int32 in -1...1 { for dy: Int32 in -1...1 { for dx: Int32 in -1...1 {
                ch.insert(CK(x: c.x + dx, y: c.y + dy, z: c.z + dz))
            } } } }
            // a few representative directions (about one per 2 m) so plants nearby can be refreshed
            var seen = Set<SIMD3<Int32>>()
            var dirs: [V3] = []
            for (d, _) in items {
                let q = d * (planet.R / 2)
                let key = SIMD3<Int32>(Int32(q.x.rounded()), Int32(q.y.rounded()), Int32(q.z.rounded()))
                if seen.insert(key).inserted { dirs.append(d) }
            }
            foldDirs = dirs
        }
        lock.lock()
        for (ck, i) in remove {
            diffs[ck]?.cells[i] = nil
            if diffs[ck]?.cells.isEmpty == true { diffs[ck] = nil }
            let ii = Int32(i)
            VoxelWorld.touched(ck.x * VoxelWorld.CS + ii % VoxelWorld.CS, ck.y * VoxelWorld.CS + (ii / VoxelWorld.CS) % VoxelWorld.CS,
                               ck.z * VoxelWorld.CS + ii / (VoxelWorld.CS * VoxelWorld.CS), into: &ch)
        }
        dirty = true
        lock.unlock()
        return (ch, foldDirs)
    }

    /// Admin: throw away every difference (the planet becomes pure formula again).
    func resetToFormula() -> Set<CK> {
        lock.lock()
        let keys = Set(diffs.keys)
        diffs.removeAll()
        dirty = true
        lock.unlock()
        var ch = keys
        for k in keys { for d in [SIMD3<Int32>(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)] {
            ch.insert(CK(x: k.x + d.x, y: k.y + d.y, z: k.z + d.z))
        } }
        return ch
    }

    // MARK: Saving (absolute values, LZFSE-compressed)

    func save() {
        lock.lock()
        let snap = diffs.map { ($0.key, $0.value.cells, $0.value.editTime) }
        dirty = false
        lock.unlock()
        if snap.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            savedBytes = 0
            return
        }
        var d = Data("SWV1".utf8)
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(bs)
        put(UInt32(snap.count))
        for (ck, cells, t) in snap {
            put(ck.x); put(ck.y); put(ck.z); put(t); put(UInt32(cells.count))
            for (i, m) in cells.sorted(by: { $0.key < $1.key }) { put(i); put(m) }
        }
        guard let z = try? (d as NSData).compressed(using: .lzfse) as Data else { return }
        try? z.write(to: fileURL, options: .atomic)
        savedBytes = z.count
    }

    static func read(_ url: URL) -> (bs: Float, diffs: [CK: ChunkDiff], bytes: Int)? {
        guard let z = try? Data(contentsOf: url), let d = try? (z as NSData).decompressed(using: .lzfse) as Data,
              d.count > 12, String(data: d.prefix(4), encoding: .utf8) == "SWV1" else { return nil }
        var o = 4
        func get<T>(_ t: T.Type) -> T {
            let v = d.subdata(in: o..<(o + MemoryLayout<T>.size)).withUnsafeBytes { $0.loadUnaligned(as: T.self) }
            o += MemoryLayout<T>.size
            return v
        }
        let bs = get(Float.self)
        let n = get(UInt32.self)
        var out: [CK: ChunkDiff] = [:]
        for _ in 0..<n {
            let ck = CK(x: get(Int32.self), y: get(Int32.self), z: get(Int32.self))
            let cd = ChunkDiff()
            cd.editTime = get(Double.self)
            let k = get(UInt32.self)
            for _ in 0..<k {
                let i = get(UInt16.self)
                cd.cells[i] = get(UInt8.self)
            }
            out[ck] = cd
        }
        return (bs, out, z.count)
    }
}
