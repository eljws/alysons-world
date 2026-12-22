import SceneKit
import simd

// MARK: - Mesh kit: smooth, modelled geometry built in code (lathe, loft, sweep, boxes), like a small Blender

/// Material slots of the futuristic buildings.
enum FM: Int, CaseIterable { case glass = 0, white, metal, light, green, solar, lawn, warm, dark }

final class MeshKit {
    var pos: [Float] = [], nor: [Float] = [], uv: [Float] = []
    var idx: [[UInt32]] = Array(repeating: [], count: FM.allCases.count)
    var count: Int { pos.count / 3 }

    @inline(__always) func vert(_ p: V3, _ n: V3, _ u: Float, _ v: Float) -> UInt32 {
        pos += [p.x, p.y, p.z]; nor += [n.x, n.y, n.z]; uv += [u, -v]
        return UInt32(count - 1)
    }
    @inline(__always) func tri(_ m: FM, _ a: UInt32, _ b: UInt32, _ c: UInt32) { idx[m.rawValue] += [a, b, c] }

    /// Smooth surface through closed rings of points (all rings the same size). `centers` give the outward side.
    /// u runs along the ring in metres, v is given per ring (usually the height).
    func loft(_ m: FM, _ rings: [[V3]], _ centers: [V3], _ vs: [Float]) {
        guard rings.count >= 2, let n = rings.first?.count, n >= 3 else { return }
        let R = rings.count
        var base: [UInt32] = []
        for i in 0..<R {
            let ring = rings[i]
            var u: Float = 0
            base.append(UInt32(count))
            for j in 0...n {
                let jj = j % n
                let p = ring[jj]
                if j > 0 { u += simd_distance(ring[(j - 1) % n], p) }
                let ta = ring[(jj + 1) % n] - ring[(jj + n - 1) % n]
                let tv = rings[min(R - 1, i + 1)][jj] - rings[max(0, i - 1)][jj]
                var nn = simd_cross(tv, ta)
                let out = p - centers[i]
                if simd_dot(nn, out) < 0 { nn = -nn }
                let l = simd_length(nn)
                nn = l > 1e-6 ? nn / l : simd_normalize(out + V3(0, 1e-4, 0))
                _ = vert(p, nn, u, vs[i])
            }
        }
        for i in 0..<(R - 1) {
            for j in 0..<n {
                let a = base[i] + UInt32(j), b = base[i] + UInt32(j + 1), c = base[i + 1] + UInt32(j + 1), d = base[i + 1] + UInt32(j)
                let pa = rings[i][j % n], pb = rings[i][(j + 1) % n], pd = rings[i + 1][j % n]
                let g = simd_cross(pd - pa, pb - pa)
                if simd_dot(g, pa - centers[i]) >= 0 { tri(m, a, d, c); tri(m, a, c, b) } else { tri(m, a, b, c); tri(m, a, c, d) }
            }
        }
    }

    /// Flat cap over a closed ring, facing `up`.
    func cap(_ m: FM, _ ring: [V3], _ c: V3, _ up: V3) {
        let n = ring.count
        let ci = vert(c, up, c.x, c.z)
        var vi: [UInt32] = []
        for p in ring { vi.append(vert(p, up, p.x, p.z)) }
        for j in 0..<n {
            let a = vi[j], b = vi[(j + 1) % n]
            let g = simd_cross(ring[j] - c, ring[(j + 1) % n] - c)
            if simd_dot(g, up) >= 0 { tri(m, ci, a, b) } else { tri(m, ci, b, a) }
        }
    }

    /// Box with flat faces (centre, half sizes), optionally turned around y.
    func box(_ m: FM, _ c: V3, _ h: V3, rotY: Float = 0) {
        let cr = cos(rotY), sr = sin(rotY)
        func w(_ p: V3) -> V3 { V3(p.x * cr - p.z * sr, p.y, p.x * sr + p.z * cr) + c }
        func wn(_ p: V3) -> V3 { V3(p.x * cr - p.z * sr, p.y, p.x * sr + p.z * cr) }
        let faces: [(V3, V3, V3)] = [(V3(1, 0, 0), V3(0, 0, 1), V3(0, 1, 0)), (V3(-1, 0, 0), V3(0, 0, -1), V3(0, 1, 0)),
                                     (V3(0, 1, 0), V3(1, 0, 0), V3(0, 0, 1)), (V3(0, -1, 0), V3(1, 0, 0), V3(0, 0, -1)),
                                     (V3(0, 0, 1), V3(-1, 0, 0), V3(0, 1, 0)), (V3(0, 0, -1), V3(1, 0, 0), V3(0, 1, 0))]
        for (n, a, b) in faces {
            let fc = n * h
            let ea = a * h, eb = b * h
            let la = simd_length(ea), lb = simd_length(eb)
            let p0 = w(fc - ea - eb), p1 = w(fc + ea - eb), p2 = w(fc + ea + eb), p3 = w(fc - ea + eb)
            let nn = wn(n)
            let i0 = vert(p0, nn, 0, 0), i1 = vert(p1, nn, 2 * la, 0), i2 = vert(p2, nn, 2 * la, 2 * lb), i3 = vert(p3, nn, 0, 2 * lb)
            let g = simd_cross(p1 - p0, p2 - p0)
            if simd_dot(g, nn) >= 0 { tri(m, i0, i1, i2); tri(m, i0, i2, i3) } else { tri(m, i0, i2, i1); tri(m, i0, i3, i2) }
        }
    }

    /// Tube along a path (sweep of a circle).
    func tube(_ m: FM, _ path: [V3], _ r: Float, seg: Int) {
        guard path.count >= 2 else { return }
        var rings: [[V3]] = [], cs: [V3] = [], vs: [Float] = []
        var len: Float = 0
        var prevN: V3? = nil
        for i in 0..<path.count {
            let t = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)])
            var n = prevN.map { simd_normalize($0 - t * simd_dot($0, t)) } ?? simd_cross(t, abs(t.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0))
            if !n.x.isFinite || simd_length(n) < 1e-3 { n = simd_cross(t, V3(1, 0, 0)) }
            n = simd_normalize(n); prevN = n
            let b = simd_cross(t, n)
            if i > 0 { len += simd_distance(path[i - 1], path[i]) }
            rings.append((0..<seg).map { k in let a = Float(k) / Float(seg) * 2 * .pi; return path[i] + (n * cos(a) + b * sin(a)) * r })
            cs.append(path[i]); vs.append(len)
        }
        loft(m, rings, cs, vs)
    }

    /// Solid of revolution around the y axis through (cx, cz): profile of (radius, height).
    func lathe(_ m: FM, _ prof: [(Float, Float)], seg: Int, cx: Float = 0, cz: Float = 0, capTop: Bool = false, capBottom: Bool = false, sx: Float = 1, sz: Float = 1) {
        var rings: [[V3]] = [], cs: [V3] = [], vs: [Float] = []
        for (r, y) in prof {
            rings.append((0..<seg).map { k in let a = Float(k) / Float(seg) * 2 * .pi; return V3(cx + cos(a) * r * sx, y, cz + sin(a) * r * sz) })
            cs.append(V3(cx, y, cz)); vs.append(y)
        }
        loft(m, rings, cs, vs)
        if capTop, let r = rings.last { cap(m, r, cs.last!, V3(0, 1, 0)) }
        if capBottom, let r = rings.first { cap(m, r, cs.first!, V3(0, -1, 0)) }
    }

    /// Rounded rectangle ring (superellipse) of half sizes a, b, turned by rot, at height y.
    static func roundRing(_ a: Float, _ b: Float, _ e: Float, _ rot: Float, _ y: Float, _ n: Int, cx: Float = 0, cz: Float = 0) -> [V3] {
        let cr = cos(rot), sr = sin(rot)
        return (0..<n).map { k in
            let t = Float(k) / Float(n) * 2 * .pi
            let c = cos(t), s = sin(t)
            let x = a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / e), z = b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / e)
            return V3(cx + x * cr - z * sr, y, cz + x * sr + z * cr)
        }
    }

    func geometry(_ mats: [SCNMaterial]) -> SCNGeometry? {
        if count == 0 { return nil }
        let g0 = pos.withUnsafeBufferPointer { pp in nor.withUnsafeBufferPointer { np in uv.withUnsafeBufferPointer { up in
            buildGeometry(pos: pp.baseAddress!, nor: np.baseAddress!, col: nil, uv: up.baseAddress!, count: count, indices: [0, 0, 0])
        } } }
        var els: [SCNGeometryElement] = [], ms: [SCNMaterial] = []
        for (k, list) in idx.enumerated() where !list.isEmpty {
            els.append(list.withUnsafeBufferPointer { SCNGeometryElement(data: Data(buffer: $0), primitiveType: .triangles, primitiveCount: list.count / 3, bytesPerIndex: 4) })
            ms.append(mats[k])
        }
        let g = SCNGeometry(sources: g0.sources, elements: els)
        g.materials = ms
        return g
    }
}

// MARK: - Materials

/// Fog, plus a cut height in the building's own coordinates (everything above it is not built yet).
let FUT_MOD = """
#pragma arguments
float4 fogColor;
float4 fogParams;
float cutY;
#pragma body
if (cutY < 9000.0) {
    float3 wpos = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 mpos = (scn_node.inverseModelTransform * float4(wpos, 1.0)).xyz;
    if (mpos.y > cutY) { discard_fragment(); }
}
float fd = length(_surface.position);
float ff = clamp((fd - fogParams.x) / max(fogParams.y - fogParams.x, 1.0), 0.0, 1.0);
ff = ff * ff * (3.0 - 2.0 * ff) * fogParams.z;
_output.color.rgb = mix(_output.color.rgb, fogColor.rgb * _output.color.a, ff);
"""

final class FuturaMats {
    static let shared = FuturaMats()
    let base: [SCNMaterial]
    let glassEmit: NSImage

    private init() {
        let S = 512
        let nz = Noise(seed: 777)
        // glass curtain wall, 6 m tile: 1.5 m panes, a floor line every 3 m
        let glass = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 6, v = Float(y) / Float(S) * 6
            let fu = u.truncatingRemainder(dividingBy: 1.5), fv = v.truncatingRemainder(dividingBy: 3)
            if fv < 0.12 { return V4(0.2, 0.22, 0.25, 1) }
            if fu < 0.04 || fu > 1.46 { return V4(0.5, 0.53, 0.58, 1) }
            let g = 0.75 + 0.25 * (fv / 3) + 0.05 * nz.noise(u * 2, v * 2, 1)
            return V4(0.42 * g, 0.56 * g, 0.66 * g, 1)
        })
        glassEmit = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 6, v = Float(y) / Float(S) * 6
            let pu = Int(u / 1.5), pv = Int(v / 3)
            let fv = v.truncatingRemainder(dividingBy: 3), fu = u.truncatingRemainder(dividingBy: 1.5)
            if fv < 0.12 || fu < 0.04 || fu > 1.46 { return V4(0, 0, 0, 1) }
            let lit = hashF(pu, pv, 3, 55)
            if lit > 0.55 { return V4(0, 0, 0, 1) }
            let w = 0.5 + lit
            return lit < 0.15 ? V4(0.55 * w, 0.85 * w, 1.0 * w, 1) : V4(1.0 * w, 0.78 * w, 0.48 * w, 1)
        })
        // white composite panels, 3 × 1.5 m with fine seams
        let white = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 6, v = Float(y) / Float(S) * 6
            let fu = u.truncatingRemainder(dividingBy: 3), fv = v.truncatingRemainder(dividingBy: 1.5)
            if fu < 0.03 || fv < 0.03 { return V4(0.7, 0.72, 0.75, 1) }
            let g = 0.93 + 0.03 * nz.noise(u * 3, v * 3, 2)
            return V4(g, g, g * 1.01, 1)
        })
        let metal = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let g = 0.75 + 0.15 * nz.noise(u * 3, v * 260, 4)
            return V4(g, g, g, 1)
        })
        let tex = BuildingTex.shared.images
        func mk(_ img: NSImage?, _ tile: Float, _ rough: Float, _ metalness: Float, tint: NSColor? = nil) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            if let i = img {
                m.diffuse.contents = i
                m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
                m.diffuse.mipFilter = .linear
                m.diffuse.contentsTransform = SCNMatrix4MakeScale(CGFloat(1 / tile), CGFloat(1 / tile), 1)
            } else { m.diffuse.contents = tint }
            if let t = tint, img != nil { m.multiply.contents = t }
            m.roughness.contents = NSNumber(value: rough)
            m.metalness.contents = NSNumber(value: metalness)
            m.shaderModifiers = [.fragment: FUT_MOD]
            setV4(m, "fogColor", V4(0, 0, 0, 1)); setV4(m, "fogParams", V4(100, 200, 0, 0))
            m.setValue(NSNumber(value: 1e6), forKey: "cutY")
            return m
        }
        func glow(_ c: NSColor, _ i: CGFloat) -> SCNMaterial {
            let m = mk(nil, 1, 1, 0, tint: .black)
            m.lightingModel = .constant
            m.emission.contents = c
            m.emission.intensity = i
            return m
        }
        let g = mk(glass, 6, 0.06, 0.75)
        g.emission.contents = glassEmit
        g.emission.wrapS = .repeat; g.emission.wrapT = .repeat
        g.emission.contentsTransform = SCNMatrix4MakeScale(CGFloat(1.0 / 6), CGFloat(1.0 / 6), 1)
        g.emission.intensity = 0
        var list: [SCNMaterial] = []
        defer { for (i, m) in base.enumerated() { m.name = "fut\(i)" } }
        for f in FM.allCases {
            switch f {
            case .glass: list.append(g)
            case .white: list.append(mk(white, 6, 0.32, 0.05))
            case .metal: list.append(mk(metal, 2, 0.28, 0.9, tint: NSColor(white: 0.55, alpha: 1)))
            case .light: list.append(glow(NSColor(srgbRed: 0.55, green: 0.92, blue: 1, alpha: 1), 3))
            case .green: list.append(mk(tex[PLANTB], 1, 0.8, 0, tint: NSColor(srgbRed: 0.35, green: 0.7, blue: 0.3, alpha: 1)))
            case .solar: list.append(mk(tex[SOLAR], 2, 0.15, 0.6))
            case .lawn: list.append(mk(tex[GRASSB], 2, 0.9, 0))
            case .warm: list.append(glow(NSColor(srgbRed: 1, green: 0.8, blue: 0.5, alpha: 1), 3))
            case .dark: list.append(mk(metal, 2, 0.4, 0.6, tint: NSColor(white: 0.18, alpha: 1)))
            }
        }
        base = list
    }

    /// A private copy (for a building that is still being built: it has its own cut height).
    func copies() -> [SCNMaterial] { base.map { let c = $0.copy() as! SCNMaterial; c.name = $0.name; return c } }

    func setNight(_ n: Float) { base[FM.glass.rawValue].emission.intensity = CGFloat(n * 1.3) }
}

// MARK: - The buildings

/// One futuristic building of a city: where it stands, its design, and its place in the build order.
struct FBuild {
    enum Kind: Int { case twist = 0, diagrid, rings, terrace, dome, arcology, blob, twin, pad, pavilion, shards, park, wall, hangar, imported }
    var kind: Kind
    var c: SIMD2<Float>         // centre in plan coordinates
    var t: SIMD2<Float>         // its local x axis in plan coordinates (local z points to the front)
    var w: Float, d: Float, h: Float
    var seed: Int
    var start: Double = 0, len: Double = 1, lane: Int = 0
    /// Rough solid shape for walking and building into: (centre x, z, half x, half z, bottom, top, round?)
    var parts: [(Float, Float, Float, Float, Float, Float, Bool)] = []
    static let names = ["Twisting glass spire", "Diagrid tower", "Ring-stack tower", "Terrace garden tower", "Dome habitat", "Arcology",
                        "Ribbon blob tower", "Twin towers with sky bridges", "Landing pad pylon", "Wave pavilion", "Crystal shards",
                        "Solar tree park", "City ring", "Hangar", "Your Blender model"]
}

extension CityPlan {
    /// Turns the lots and the snowflake's towers into futuristic buildings.
    func makeFutura() -> [FBuild] {
        var out: [FBuild] = []
        func add(_ k: FBuild.Kind, _ c: SIMD2<Float>, _ t: SIMD2<Float>, _ w: Float, _ d: Float, _ h: Float, _ seed: Int) {
            var b = FBuild(kind: k, c: c, t: t, w: w, d: d, h: h, seed: seed)
            b.parts = futuraParts(b)
            out.append(b)
        }
        for (i, tw) in towers.enumerated() {
            let k: FBuild.Kind = tw.level < 0 ? .diagrid : (tw.level <= 1 ? .twist : (tw.level == 2 ? .rings : .blob))
            let dir = simd_length(SIMD2(tw.u, tw.v)) > 1 ? simd_normalize(SIMD2(tw.u, tw.v)) : SIMD2<Float>(1, 0)
            add(k, SIMD2(tw.u, tw.v), SIMD2(-dir.y, dir.x), tw.half, tw.half, tw.height, 1000 + i)
        }
        // your own Blender models (if any are in the sections folder) take about a quarter of the normal lots
        let lib = ModelLibrary.shared.models
        var used = 0
        for l in lots {
            let t = SIMD2(-l.n.y, l.n.x)
            if !lib.isEmpty && !l.whole && hashF(l.seed, 9, 22, seed) < 0.25 {
                let mi = used % lib.count
                used += 1
                let m = lib[mi]
                let half = SIMD2(l.hx - 1.5, l.hy - 1.5), maxH = Lot.baseH + Float(l.storeys) * 4
                let sc = min(1, half.x / max(m.footprint.x, 0.01), half.y / max(m.footprint.y, 0.01), maxH / max(m.height, 0.01))
                var b = FBuild(kind: .imported, c: l.c, t: t, w: m.footprint.x * sc, d: m.footprint.y * sc, h: m.height * sc, seed: mi)
                b.parts = [(0, 0, b.w, b.d, 0, b.h, false)]
                out.append(b)
                continue
            }
            let r = simd_length(l.c) / radius
            let hq = hashF(l.seed, 3, 21, seed)
            if l.whole {
                let k: FBuild.Kind = [.park, .shards, .dome, .arcology, .dome, .park, .pad, .arcology][Int(l.kind) % 8]
                let h: Float = k == .dome ? l.hx * 0.95 : (k == .arcology ? 28 + hq * 20 : (k == .pad ? 22 : (k == .shards ? 24 : 14)))
                add(k, l.c, t, l.hx, l.hy, h, l.seed)
                continue
            }
            let hgt = Lot.baseH + Float(l.storeys) * 3 * (r < 0.35 ? 1.6 : 1.2)
            let k: FBuild.Kind
            if r < 0.35 { k = [.twist, .diagrid, .twin, .rings, .blob][Int(hq * 5) % 5] }
            else if r < 0.65 { k = [.terrace, .blob, .rings, .twist, .terrace, .twin][Int(hq * 6) % 6] }
            else { k = [.pavilion, .shards, .terrace, .pad, .blob][Int(hq * 5) % 5] }
            let low = k == .pavilion ? Float(8) : (k == .pad ? Float(18) : hgt)
            add(k, l.c, t, l.hx - 1.5, l.hy - 1.5, low, l.seed)
        }
        add(.wall, .zero, SIMD2(1, 0), radius, radius, wallH, 1)
        add(.hangar, depotUV, SIMD2(-depotDir.y, depotDir.x), 3 * S, 2.2 * S, 2.6 * S, 2)
        return out
    }

    /// Solid shape of a building, for walking on and bumping into.
    func futuraParts(_ b: FBuild) -> [(Float, Float, Float, Float, Float, Float, Bool)] {
        let w = b.w, d = b.d, h = b.h
        switch b.kind {
        case .twist, .diagrid, .rings, .blob: return [(0, 0, w * 0.82, d * 0.82, 0, h, b.kind != .twist)]
        case .terrace: return [(0, 0, w * 0.9, d * 0.9, 0, h * 0.5, false), (0, 0, w * 0.62, d * 0.62, 0, h, false)]
        case .dome: return [(0, 0, w * 0.68, d * 0.68, 0, h * 0.72, true)]
        case .arcology: return [(0, 0, w * 0.85, d * 0.85, 0, h * 0.5, false), (0, 0, w * 0.5, d * 0.5, 0, h, false)]
        case .twin: return [(-w * 0.5, 0, w * 0.36, d * 0.36, 0, h, true), (w * 0.5, 0, w * 0.36, d * 0.36, 0, h * 0.8, true)]
        case .pad: return [(0, 0, 1.8, 1.8, 0, h, true), (0, 0, min(w, d) * 0.85, min(w, d) * 0.85, h, h + 0.8, true)]
        case .pavilion: return [(0, 0, w * 0.95, d * 0.95, 0, h, false)]
        case .shards: return [(0, 0, w * 0.45, d * 0.45, 0, h * 0.7, true)]
        case .park, .wall: return []
        case .hangar, .imported: return [(0, 0, w, d, 0, h, false)]
        }
    }

    /// How far building i is (0…1) at progress counter n.
    @inline(__always) func futBuilt(_ i: Int, _ n: Int) -> Float {
        let b = futs[i]
        let tau = Double(n - buildStart) / Double(lanes)
        return Float(max(0, min(1, (tau - b.start) / b.len)))
    }
    /// Height of the metal frame and of the finished skin of building i (fractions of its height).
    func futStage(_ i: Int, _ n: Int) -> (frame: Float, skin: Float, done: Bool) {
        let p = futBuilt(i, n)
        return (min(1, p / 0.7), max(0, min(1, (p - 0.2) / 0.8)), p >= 1)
    }
    /// Buildings going up right now.
    func futActive(_ n: Int) -> [Int] {
        if n < buildStart { return [] }
        return futs.indices.filter { let p = futBuilt($0, n); return p > 0 && p < 1 }
    }
    /// A spot on the top edge of a building under construction, for drone i.
    func futWorkPoint(_ i: Int, _ t: Float, _ n: Int) -> V3? {
        let act = futActive(n)
        guard !act.isEmpty else { return nil }
        let bi = act[i % act.count]
        let b = futs[bi]
        let st = futStage(bi, n)
        let a = hashF(i, Int(t * 0.5), 7, seed) * 2 * .pi
        let rr = (b.parts.first.map { max($0.2, $0.3) } ?? max(b.w, b.d)) * (0.3 + 0.6 * hashF(i, Int(t * 0.5), 8, seed))
        let off = b.t * cos(a) * rr + SIMD2(b.t.y, -b.t.x) * sin(a) * rr
        let q = b.c + off
        return fromPlan(q.x, q.y, st.frame * b.h + 1)
    }

    /// Plan point → building-local (x across, z towards the front).
    @inline(__always) func futLocal(_ b: FBuild, _ u: Float, _ v: Float) -> (Float, Float) {
        let q = SIMD2(u, v) - b.c
        return (simd_dot(q, b.t), simd_dot(q, SIMD2(b.t.y, -b.t.x)))
    }

    /// Solid at this plan point, up to the height built so far?
    @inline(__always) func futSolid(_ b: FBuild, _ u: Float, _ v: Float, _ h: Float, built: Float) -> Bool {
        if h > built { return false }
        let (x, z) = futLocal(b, u, v)
        for p in b.parts where h >= p.4 && h < p.5 {
            let dx = (x - p.0) / p.2, dz = (z - p.1) / p.3
            if p.6 ? (dx * dx + dz * dz < 1) : (abs(dx) < 1 && abs(dz) < 1) { return true }
        }
        return false
    }

    // MARK: Geometry of each design

    /// The finished building's mesh, in its own frame (y up, z towards the front). `lod` 0 = detailed, 1 = simple.
    func futuraMesh(_ b: FBuild, lod: Int) -> MeshKit {
        let k = MeshKit()
        let hi = lod == 0
        let seg = hi ? 48 : 14
        let w = b.w, d = b.d, h = b.h
        let rnd = { (i: Int) -> Float in hashF(b.seed, i, 41, self.seed) }
        func floorRings(_ m: FM, _ ring: (Float) -> (Float, Float, Float), every: Float, thick: Float, out: Float) {
            guard hi else { return }
            var y = every
            while y < h - 1 {
                let (a, bb, rot) = ring(y)
                let r0 = MeshKit.roundRing(a * out, bb * out, 4, rot, y, seg), r1 = MeshKit.roundRing(a * out, bb * out, 4, rot, y + thick, seg)
                k.loft(m, [r0, r1], [V3(0, y, 0), V3(0, y + thick, 0)], [y, y + thick])
                y += every
            }
        }
        func tree(_ x: Float, _ z: Float, _ y0: Float, _ s: Float) {
            k.lathe(.white, [(0.18 * s, y0), (0.12 * s, y0 + 2.6 * s)], seg: hi ? 8 : 4, cx: x, cz: z)
            let prof: [(Float, Float)] = (0...10).map { i in let a = Float(i) / 10 * .pi; return (sin(a) * 1.9 * s * (1 + 0.08 * sin(a * 3)), y0 + 2.4 * s + (1 - cos(a)) * 1.6 * s) }
            k.lathe(.green, prof, seg: hi ? 18 : 6, cx: x, cz: z)
        }
        switch b.kind {
        case .twist:
            let a = w * 0.85, bb = d * 0.85
            let twist = (0.6 + rnd(1) * 0.9) * (rnd(2) < 0.5 ? -1 : 1)
            let ring: (Float) -> (Float, Float, Float) = { y in let s = 1 - 0.42 * (y / h); return (a * s, bb * s, twist * y / h) }
            var rings: [[V3]] = [], cs: [V3] = [], vs: [Float] = []
            var y: Float = 0
            while y <= h + 0.01 { let (ra, rb, rot) = ring(y); rings.append(MeshKit.roundRing(ra, rb, 4, rot, y, seg)); cs.append(V3(0, y, 0)); vs.append(y); y += hi ? 3 : 12 }
            k.loft(.glass, rings, cs, vs)
            floorRings(.white, ring, every: 3, thick: 0.35, out: 1.02)
            let (ta, tb, trot) = ring(h)
            k.cap(.white, MeshKit.roundRing(ta, tb, 4, trot, h, seg), V3(0, h, 0), V3(0, 1, 0))
            k.lathe(.metal, [(min(ta, tb) * 0.25, h), (0.25, h + h * 0.18)], seg: hi ? 12 : 6)
            k.lathe(.light, [(0.6, h + h * 0.18), (0.6, h + h * 0.18 + 1.2)], seg: 8, capTop: true)
            if hi { var yy: Float = 6; while yy < h { let (ra, rb, rot) = ring(yy); let r0 = MeshKit.roundRing(ra * 1.035, rb * 1.035, 4, rot, yy, seg); k.loft(.light, [r0, r0.map { $0 + V3(0, 0.12, 0) }], [V3(0, yy, 0), V3(0, yy + 0.12, 0)], [yy, yy + 0.12]); yy += 30 } }
        case .diagrid:
            let r = min(w, d) * 0.85
            let rad: (Float) -> Float = { y in r * (1 - 0.14 * sin(.pi * y / h)) }
            var prof: [(Float, Float)] = []
            var y: Float = 0
            while y <= h + 0.01 { prof.append((rad(y), y)); y += hi ? 3 : 15 }
            k.lathe(.glass, prof, seg: seg)
            let nh = hi ? 16 : 6
            for dir in [Float(1), -1] {
                for i in 0..<nh {
                    var path: [V3] = []
                    var yy: Float = 0
                    while yy <= h + 0.01 {
                        let ang = Float(i) / Float(nh) * 2 * .pi + dir * yy / h * 2.4
                        let rr = rad(yy) * 1.02 + 0.4
                        path.append(V3(cos(ang) * rr, yy, sin(ang) * rr)); yy += hi ? 2.5 : 12
                    }
                    k.tube(.white, path, hi ? 0.5 : 0.8, seg: hi ? 6 : 3)
                }
            }
            k.lathe(.white, [(rad(h) * 1.06, h), (rad(h) * 1.06, h + 3), (rad(h) * 0.7, h + 6), (0, h + 7)], seg: seg)
            k.lathe(.light, [(rad(h) * 1.065, h + 1.2), (rad(h) * 1.065, h + 1.8)], seg: seg)
            k.lathe(.metal, [(1.0, h + 6), (0.2, h + 6 + h * 0.12)], seg: 8)
            k.lathe(.light, [(0.7, h + 6 + h * 0.12), (0.7, h + 7.4 + h * 0.12)], seg: 8, capTop: true)
        case .rings:
            let r = min(w, d) * 0.85
            k.lathe(.white, [(r * 0.38, 0), (r * 0.38, h)], seg: seg, capTop: true)
            var y: Float = 0, i = 0
            while y < h - 4 {
                let drumH = min(12, h - y - 2)
                let rr = r * (i % 2 == 0 ? 1 : 0.8)
                let rot = Float(i) * 0.4
                k.lathe(.white, [(rr * 1.06, y), (rr * 1.06, y + 0.7)], seg: seg, capBottom: true)
                k.lathe(.glass, [(rr, y + 0.7), (rr, y + drumH - 0.7)], seg: seg)
                k.lathe(.white, [(rr * 1.06, y + drumH - 0.7), (rr * 1.06, y + drumH)], seg: seg, capTop: true)
                if hi { k.lathe(.light, [(rr * 1.065, y + 0.25), (rr * 1.065, y + 0.4)], seg: seg) }
                // sky garden in the gap
                if y + drumH + 3 < h {
                    k.lathe(.lawn, [(r * 0.75, y + drumH + 0.05), (r * 0.75, y + drumH + 0.1)], seg: seg, capTop: true)
                    if hi { for t in 0..<5 { let a = Float(t) / 5 * 2 * .pi + rot; tree(cos(a) * r * 0.6, sin(a) * r * 0.6, y + drumH + 0.1, 0.5) } }
                }
                y += drumH + 3; i += 1
            }
        case .terrace:
            var a = w * 0.95, bb = d * 0.95
            var y: Float = 0
            let tiers = max(2, Int(h / 12))
            let th = h / Float(tiers)
            for t in 0..<tiers {
                let r0 = MeshKit.roundRing(a, bb, 6, 0, y, seg), r1 = MeshKit.roundRing(a, bb, 6, 0, y + th - 1, seg)
                k.loft(.glass, [r0, r1], [V3(0, y, 0), V3(0, y + th - 1, 0)], [y, y + th - 1])
                let s0 = MeshKit.roundRing(a * 1.03, bb * 1.03, 6, 0, y + th - 1, seg), s1 = MeshKit.roundRing(a * 1.03, bb * 1.03, 6, 0, y + th, seg)
                k.loft(.white, [s0, s1], [V3(0, y + th - 1, 0), V3(0, y + th, 0)], [y + th - 1, y + th])
                k.cap(.lawn, s1.map { $0 + V3(0, 0.02, 0) }, V3(0, y + th + 0.02, 0), V3(0, 1, 0))
                // planters and trees on the terrace edge
                let na = a * 0.8, nb = bb * 0.8
                if hi && t < tiers - 1 {
                    let n = 10
                    for j in 0..<n {
                        let q = MeshKit.roundRing(a * 0.9, bb * 0.9, 6, 0, y + th, n)[j]
                        tree(q.x, q.z, y + th, 0.45 + 0.2 * rnd(j + t * 20))
                    }
                }
                y += th; a = na; bb = nb
            }
            k.lathe(.light, [(0.4, y), (0.4, y + 2)], seg: 6, capTop: true)
        case .dome:
            let R = min(w, d) * 0.92
            k.lathe(.white, [(R * 1.02, 0), (R * 1.02, 2), (R, 2.2)], seg: seg)
            let n = hi ? 18 : 6
            let prof: [(Float, Float)] = (0...n).map { i in let a = Float(i) / Float(n) * .pi / 2; return (cos(a) * R, 2 + sin(a) * R * 0.72) }
            k.lathe(.glass, prof, seg: seg)
            if hi {
                for i in 0..<16 { let a = Float(i) / 16 * 2 * .pi; k.tube(.white, (0...12).map { j in let t = Float(j) / 12 * .pi / 2; return V3(cos(a) * cos(t) * R * 1.01, 2 + sin(t) * R * 0.72 * 1.01, sin(a) * cos(t) * R * 1.01) }, 0.35, seg: 5) }
                for j in 1..<5 { let t = Float(j) / 5 * .pi / 2; let rr = cos(t) * R * 1.01, yy = 2 + sin(t) * R * 0.72 * 1.01; k.tube(.white, (0...40).map { i in let a = Float(i) / 40 * 2 * .pi; return V3(cos(a) * rr, yy, sin(a) * rr) }, 0.3, seg: 5) }
                k.lathe(.lawn, [(R * 0.96, 0.25), (R * 0.96, 0.3)], seg: seg, capTop: true)
                for i in 0..<9 { let a = rnd(i) * 2 * .pi, rr = sqrt(rnd(i + 30)) * R * 0.6; tree(cos(a) * rr, sin(a) * rr, 0.3, 0.8 + rnd(i + 60) * 0.6) }
                k.lathe(.white, [(R * 0.16, 0.3), (R * 0.14, R * 0.45), (0, R * 0.5)], seg: 16)
            }
            k.lathe(.light, [(R * 1.025, 1.2), (R * 1.025, 1.5)], seg: seg)
        case .arcology:
            let tiers = 4
            var y: Float = 0
            for t in 0..<tiers {
                let s0 = 1 - Float(t) / Float(tiers) * 0.62, s1 = 1 - Float(t + 1) / Float(tiers) * 0.62
                let th = h / Float(tiers)
                let r0 = MeshKit.roundRing(w * 0.95 * s0, d * 0.95 * s0, 5, 0, y, seg), r1 = MeshKit.roundRing(w * 0.95 * s1 * 1.08, d * 0.95 * s1 * 1.08, 5, 0, y + th - 1.2, seg)
                k.loft(.glass, [r0, r1], [V3(0, y, 0), V3(0, y + th - 1.2, 0)], [y, y + th - 1.2])
                let b0 = MeshKit.roundRing(w * 0.95 * s1 * 1.1, d * 0.95 * s1 * 1.1, 5, 0, y + th - 1.2, seg), b1 = b0.map { $0 + V3(0, 1.2, 0) }
                k.loft(.white, [b0, b1], [V3(0, y + th - 1.2, 0), V3(0, y + th, 0)], [0, 1.2])
                if hi { k.loft(.light, [b0.map { $0 * V3(1.002, 1, 1.002) + V3(0, 0.4, 0) }, b0.map { $0 * V3(1.002, 1, 1.002) + V3(0, 0.6, 0) }], [V3(0, y + th - 0.8, 0), V3(0, y + th - 0.6, 0)], [0, 0.2]) }
                k.cap(.lawn, b1, V3(0, y + th, 0), V3(0, 1, 0))
                if hi { for j in 0..<8 { let q = MeshKit.roundRing(w * 0.95 * s1 * 0.95, d * 0.95 * s1 * 0.95, 5, 0, y + th, 8)[j]; tree(q.x, q.z, y + th, 0.7) } }
                y += th
            }
            k.lathe(.glass, [(w * 0.2, y), (w * 0.2, y + 3), (0, y + w * 0.16)], seg: seg)
        case .blob:
            let a = w * 0.85, bb = d * 0.85
            let prof: (Float) -> Float = { y in 0.72 + 0.32 * sin(.pi * pow(max(0, y / h), 0.75)) }
            var y: Float = 0
            let step: Float = hi ? 3 : 9
            while y < h - 0.01 {
                let y1 = min(h, y + step), ym = y + (y1 - y) * 0.35
                let r0 = MeshKit.roundRing(a * prof(y), bb * prof(y), 2.5, 0, y, seg), rm = MeshKit.roundRing(a * prof(ym), bb * prof(ym), 2.5, 0, ym, seg)
                let r1 = MeshKit.roundRing(a * prof(y1), bb * prof(y1), 2.5, 0, y1, seg)
                k.loft(.white, [r0, rm], [V3(0, y, 0), V3(0, ym, 0)], [y, ym])
                k.loft(.glass, [rm, r1], [V3(0, ym, 0), V3(0, y1, 0)], [ym, y1])
                y = y1
            }
            let st = prof(h)
            k.cap(.white, MeshKit.roundRing(a * st, bb * st, 2.5, 0, h, seg), V3(0, h, 0), V3(0, 1, 0))
            k.lathe(.solar, [(min(a, bb) * st * 0.7, h + 0.4), (min(a, bb) * st * 0.7, h + 0.6)], seg: seg, capTop: true)
        case .twin:
            let r = w * 0.34
            for (i, cx) in [-w * 0.5, w * 0.5].enumerated() {
                let hh = i == 0 ? h : h * 0.8
                var prof: [(Float, Float)] = []
                var y: Float = 0
                while y <= hh + 0.01 { prof.append((r * (1 - 0.15 * y / hh), y)); y += hi ? 3 : 12 }
                k.lathe(.glass, prof, seg: seg, cx: cx, sx: 1, sz: d / w)
                if hi { var yy: Float = 3; while yy < hh { let rr = r * (1 - 0.15 * yy / hh) * 1.03; k.lathe(.white, [(rr, yy), (rr, yy + 0.3)], seg: seg, cx: cx, sx: 1, sz: d / w); yy += 3 } }
                k.lathe(.white, [(r * 0.86, hh), (r * 0.5, hh + 4), (0, hh + 5)], seg: seg, cx: cx)
                k.lathe(.light, [(0.4, hh + 5), (0.4, hh + 6.5)], seg: 6, cx: cx, capTop: true)
            }
            var y: Float = 15
            while y < h * 0.78 {
                k.box(.white, V3(0, y - 0.3, 0), V3(w * 0.5, 0.3, 2.2))
                k.box(.glass, V3(0, y + 1.5, 0), V3(w * 0.5 - r * 0.6, 1.5, 2))
                k.box(.white, V3(0, y + 3.2, 0), V3(w * 0.5, 0.2, 2.2))
                if hi { k.box(.light, V3(0, y - 0.62, 0), V3(w * 0.5 - r * 0.6, 0.04, 1.4)) }
                y += 18 + rnd(Int(y)) * 10
            }
        case .pad:
            let R = min(w, d) * 0.9
            k.lathe(.white, [(3.2, 0), (2.2, h * 0.5), (1.8, h - 1.5), (3.5, h - 0.5)], seg: seg)
            k.lathe(.white, [(R * 0.6, h - 0.8), (R, h - 0.1), (R, h + 0.6), (0, h + 0.6)], seg: seg, capBottom: false)
            k.lathe(.light, [(R * 1.005, h), (R * 1.005, h + 0.35)], seg: seg)
            if hi {
                k.lathe(.warm, [(R * 0.62, h + 0.6), (R * 0.6, h + 0.62)], seg: seg)
                k.box(.light, V3(0, h + 0.62, 0), V3(R * 0.32, 0.02, 0.35))
                k.box(.light, V3(-R * 0.3, h + 0.62, 0), V3(0.35, 0.02, R * 0.32))
                k.box(.light, V3(R * 0.3, h + 0.62, 0), V3(0.35, 0.02, R * 0.32))
                // a parked shuttle pod
                k.lathe(.white, [(0.01, h + 0.6), (1.4, h + 1.0), (1.7, h + 1.9), (1.2, h + 2.7), (0.01, h + 3.1)], seg: 14, cx: R * 0.45)
                k.lathe(.glass, [(1.72, h + 1.7), (1.5, h + 2.3)], seg: 14, cx: R * 0.45)
            }
            k.lathe(.glass, [(2.6, h * 0.35), (2.6, h * 0.35 + 4)], seg: 16)
        case .pavilion:
            // glass walls under a wavy white roof on slim columns
            k.box(.glass, V3(0, h * 0.42, 0), V3(w * 0.8, h * 0.42, d * 0.8))
            let nx = hi ? 24 : 8, nzc = hi ? 24 : 8
            var top: [[V3]] = []
            for i in 0...nx {
                var row: [V3] = []
                for j in 0...nzc {
                    let x = -w + 2 * w * Float(i) / Float(nx), z = -d + 2 * d * Float(j) / Float(nzc)
                    row.append(V3(x, h + 1.3 * sin(x / w * 3.1 + rnd(1) * 6) * cos(z / d * 2.2), z))
                }
                top.append(row)
            }
            for (m, off, up) in [(FM.white, Float(0.5), V3(0, 1, 0)), (FM.white, Float(0), V3(0, -1, 0))] {
                var vi: [[UInt32]] = []
                for i in 0...nx { vi.append((0...nzc).map { j in k.vert(top[i][j] + V3(0, off, 0), up, top[i][j].x, top[i][j].z) }) }
                for i in 0..<nx { for j in 0..<nzc {
                    let a = vi[i][j], bq = vi[i + 1][j], c = vi[i + 1][j + 1], dq = vi[i][j + 1]
                    if up.y > 0 { k.tri(m, a, dq, c); k.tri(m, a, c, bq) } else { k.tri(m, a, bq, c); k.tri(m, a, c, dq) }
                } }
            }
            for i in 0..<6 { for j in 0..<4 {
                let x = -w * 0.85 + w * 1.7 * Float(i) / 5, z = -d * 0.85 + d * 1.7 * Float(j) / 3
                k.lathe(.metal, [(0.22, 0), (0.15, h + 0.2)], seg: hi ? 8 : 4, cx: x, cz: z)
            } }
            if hi { k.box(.light, V3(0, 0.05, d * 0.81), V3(w * 0.8, 0.05, 0.05)) }
        case .shards:
            let n = 3 + Int(rnd(1) * 3)
            for i in 0..<n {
                let a = Float(i) / Float(n) * 2 * .pi + rnd(i + 5)
                let rr = min(w, d) * 0.35 * (i == 0 ? 0 : 1)
                let cx = cos(a) * rr, cz = sin(a) * rr
                let hh = h * (i == 0 ? 1.3 : 0.55 + 0.4 * rnd(i + 10))
                let s = min(w, d) * (i == 0 ? 0.3 : 0.2)
                let lean = V3(cos(a) * 0.12, 0, sin(a) * 0.12) * hh
                let sides = 5
                let ring = { (y: Float, sc: Float) -> [V3] in (0..<sides).map { j in let t = Float(j) / Float(sides) * 2 * .pi + a; return V3(cx + cos(t) * s * sc, y, cz + sin(t) * s * sc) + lean * (y / hh) } }
                k.loft(.glass, [ring(0, 1), ring(hh * 0.8, 0.85)], [V3(cx, 0, cz), V3(cx, hh * 0.8, cz) + lean * 0.8], [0, hh * 0.8])
                let tip = V3(cx, hh, cz) + lean
                let top = ring(hh * 0.8, 0.85)
                for j in 0..<sides {
                    let p0 = top[j], p1 = top[(j + 1) % sides]
                    let nn = simd_normalize(simd_cross(p1 - p0, tip - p0))
                    let outN = simd_dot(nn, p0 - V3(cx, p0.y, cz)) >= 0 ? nn : -nn
                    let i0 = k.vert(p0, outN, 0, 0), i1 = k.vert(p1, outN, 1, 0), i2 = k.vert(tip, outN, 0.5, 1)
                    if simd_dot(simd_cross(p1 - p0, tip - p0), outN) >= 0 { k.tri(.glass, i0, i1, i2) } else { k.tri(.glass, i0, i2, i1) }
                }
                if hi { for j in 0..<sides { k.tube(.light, [ring(0.2, 1.01)[j], ring(hh * 0.8, 0.86)[j]], 0.12, seg: 4) } }
            }
            k.lathe(.white, [(min(w, d) * 0.75, 0.2), (min(w, d) * 0.75, 0.6), (min(w, d) * 0.7, 0.8)], seg: seg, capTop: true)
        case .park:
            // lawn, glowing paths, solar trees and ordinary trees
            let lawn = MeshKit.roundRing(w * 0.98, d * 0.98, 8, 0, 0.24, seg)
            k.cap(.lawn, lawn, V3(0, 0.24, 0), V3(0, 1, 0))
            k.loft(.white, [MeshKit.roundRing(w * 0.98, d * 0.98, 8, 0, 0.2, seg), lawn], [V3(0, 0.2, 0), V3(0, 0.24, 0)], [0, 0.04])
            if hi {
                k.box(.white, V3(0, 0.26, 0), V3(w * 0.95, 0.02, 1.2))
                k.box(.white, V3(0, 0.26, 0), V3(1.2, 0.02, d * 0.95))
                k.box(.light, V3(0, 0.28, 1.25), V3(w * 0.95, 0.02, 0.06))
                k.box(.light, V3(1.25, 0.28, 0), V3(0.06, 0.02, d * 0.95))
            }
            for i in 0..<4 {
                let sx: Float = i % 2 == 0 ? -1 : 1, sz: Float = i < 2 ? -1 : 1
                let x = sx * w * 0.5, z = sz * d * 0.5
                let th: Float = 9 + rnd(i) * 6
                k.lathe(.white, [(0.6, 0.24), (0.35, th)], seg: hi ? 10 : 5, cx: x, cz: z)
                for f in 0..<(hi ? 7 : 3) {
                    let a = Float(f) / Float(hi ? 7 : 3) * 2 * .pi
                    let tipP = V3(x + cos(a) * 5, th + 1.2, z + sin(a) * 5)
                    k.tube(.metal, [V3(x, th, z), tipP], 0.12, seg: 4)
                    k.box(.solar, (V3(x, th + 0.6, z) + tipP) * 0.5, V3(2.4, 0.06, 0.9), rotY: -a)
                }
                if hi { k.lathe(.light, [(0.4, th), (0.4, th + 0.5)], seg: 6, cx: x, cz: z, capTop: true) }
            }
            for i in 0..<(hi ? 14 : 6) {
                let x = (rnd(i + 100) - 0.5) * w * 1.7, z = (rnd(i + 200) - 0.5) * d * 1.7
                if abs(x) < 3 || abs(z) < 3 { continue }
                tree(x, z, 0.24, 0.9 + rnd(i + 300) * 0.5)
            }
        case .wall:
            // the city ring: a white wall with a glass band and a light line, following the snowflake (local z = -v)
            let pts = outline.map { SIMD2<Float>($0.x, -$0.y) }
            let H = h * 0.45, T: Float = 1.0
            let n = pts.count
            func side(_ i: Int) -> SIMD2<Float> {
                let tdir = simd_normalize(pts[(i + 1) % n] - pts[(i + n - 1) % n])
                return SIMD2(-tdir.y, tdir.x)
            }
            func face(_ y0: Float, _ y1: Float, _ m: FM, _ off: Float) {
                for sgn in [Float(1), -1] {
                    for i in 0..<n {
                        let j = (i + 1) % n
                        let ni = side(i) * sgn, nj = side(j) * sgn
                        let a0 = V3(pts[i].x + ni.x * off, y0, pts[i].y + ni.y * off), a1 = V3(pts[j].x + nj.x * off, y0, pts[j].y + nj.y * off)
                        let b0 = a0 + V3(0, y1 - y0, 0), b1 = a1 + V3(0, y1 - y0, 0)
                        let nn = simd_normalize(V3(ni.x + nj.x, 0, ni.y + nj.y))
                        let L = simd_distance(a0, a1)
                        let i0 = k.vert(a0, nn, 0, y0), i1 = k.vert(a1, nn, L, y0), i2 = k.vert(b1, nn, L, y1), i3 = k.vert(b0, nn, 0, y1)
                        let g = simd_cross(a1 - a0, b0 - a0)
                        if simd_dot(g, nn) >= 0 { k.tri(m, i0, i1, i2); k.tri(m, i0, i2, i3) } else { k.tri(m, i0, i2, i1); k.tri(m, i0, i3, i2) }
                    }
                }
            }
            face(-1, H * 0.55, .white, T)
            face(H * 0.55, H * 0.8, .glass, T * 0.9)
            face(H * 0.8, H, .white, T)
            if hi { face(H * 0.55 - 0.4, H * 0.55 - 0.2, .light, T * 1.05) }
            for i in 0..<n {
                let j = (i + 1) % n
                let ni = side(i), nj = side(j)
                let p0 = V3(pts[i].x + ni.x * T, H, pts[i].y + ni.y * T), p1 = V3(pts[j].x + nj.x * T, H, pts[j].y + nj.y * T)
                let q0 = V3(pts[i].x - ni.x * T, H, pts[i].y - ni.y * T), q1 = V3(pts[j].x - nj.x * T, H, pts[j].y - nj.y * T)
                let up = V3(0, 1, 0)
                let a = k.vert(p0, up, 0, 0), bq = k.vert(p1, up, 1, 0), c = k.vert(q1, up, 1, 1), dq = k.vert(q0, up, 0, 1)
                let g = simd_cross(p1 - p0, q0 - p0)
                if g.y >= 0 { k.tri(.white, a, bq, c); k.tri(.white, a, c, dq) } else { k.tri(.white, a, c, bq); k.tri(.white, a, dq, c) }
            }
        case .imported:
            break       // drawn from the model file (see GameFutura)
        case .hangar:
            // a ribbed half-cylinder along its length (x), open at the front end
            let R = d
            let n = hi ? 20 : 8
            var rings: [[V3]] = []
            let len = w
            for e in [-len, len] {
                rings.append((0...n).map { i in let a = Float(i) / Float(n) * .pi; return V3(e, sin(a) * h, cos(a) * R) })
            }
            // open arc: loft as a strip (not closed) — build manually
            var vi: [[UInt32]] = []
            for r in rings { vi.append(r.map { p in k.vert(p, simd_normalize(V3(0, p.y, p.z)), p.z, p.x) }) }
            for i in 0..<n {
                k.tri(.white, vi[0][i], vi[0][i + 1], vi[1][i + 1]); k.tri(.white, vi[0][i], vi[1][i + 1], vi[1][i])
                k.tri(.white, vi[0][i], vi[1][i + 1], vi[0][i + 1]); k.tri(.white, vi[0][i], vi[1][i], vi[1][i + 1])
            }
            if hi { for x in stride(from: -len, through: len, by: 6) { k.tube(.metal, (0...n).map { i in let a = Float(i) / Float(n) * .pi; return V3(x, sin(a) * h * 1.02, cos(a) * R * 1.02) }, 0.3, seg: 5) } }
            k.box(.glass, V3(-len + 0.2, h * 0.4, 0), V3(0.2, h * 0.4, R * 0.7))
            k.box(.light, V3(len, h * 0.05, 0), V3(0.1, 0.05, R * 0.8))
        }
        return k
    }

    /// The construction skeleton: columns and floor edges in metal, from the building's solid shape.
    func futuraFrame(_ b: FBuild) -> MeshKit {
        let k = MeshKit()
        for p in b.parts {
            let n = p.6 ? 10 : 8
            for i in 0..<n {
                let a = Float(i) / Float(n) * 2 * .pi
                let x: Float, z: Float
                if p.6 { x = p.0 + cos(a) * p.2 * 0.95; z = p.1 + sin(a) * p.3 * 0.95 }
                else { let c = cos(a), s = sin(a); let m = max(abs(c), abs(s)); x = p.0 + c / m * p.2 * 0.95; z = p.1 + s / m * p.3 * 0.95 }
                k.box(.metal, V3(x, (p.4 + p.5) / 2, z), V3(0.35, (p.5 - p.4) / 2, 0.35))
            }
            var y = p.4 + 3
            while y < p.5 {
                if p.6 { k.lathe(.dark, [(max(p.2, p.3) * 0.96, y), (max(p.2, p.3) * 0.96, y + 0.3)], seg: 24, cx: p.0, cz: p.1, capTop: true, sx: p.2 / max(p.2, p.3), sz: p.3 / max(p.2, p.3)) }
                else { k.box(.dark, V3(p.0, y + 0.15, p.1), V3(p.2 * 0.96, 0.15, p.3 * 0.96)) }
                y += 3
            }
            k.box(.light, V3(p.0, p.4 + 0.5, p.1), V3(0.4, 0.5, 0.4))
        }
        return k
    }
}
