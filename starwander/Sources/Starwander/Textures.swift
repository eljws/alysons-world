import AppKit
import SceneKit
import simd

let SRGB = CGColorSpace(name: CGColorSpace.sRGB)!

/// Makes a bitmap by calling `fill` for every pixel (in parallel). Row 0 is the top of the image.
func makeContext(_ w: Int, _ h: Int, _ fill: (Int, Int) -> V4) -> CGContext {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: SRGB,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let bpr = ctx.bytesPerRow
    let buf = ctx.data!.bindMemory(to: UInt8.self, capacity: bpr * h)
    DispatchQueue.concurrentPerform(iterations: h) { y in
        for x in 0..<w {
            let c = simd_clamp(fill(x, y), V4(repeating: 0), V4(repeating: 1))
            let o = y * bpr + x * 4
            buf[o] = UInt8(c.x * c.w * 255 + 0.5)
            buf[o + 1] = UInt8(c.y * c.w * 255 + 0.5)
            buf[o + 2] = UInt8(c.z * c.w * 255 + 0.5)
            buf[o + 3] = UInt8(c.w * 255 + 0.5)
        }
    }
    return ctx
}

func image(_ ctx: CGContext) -> NSImage {
    let cg = ctx.makeImage()!
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}

func cubeDir(_ f: Int, _ sc: Float, _ tc: Float) -> V3 {
    switch f {
    case 0: return V3(1, -tc, -sc)
    case 1: return V3(-1, -tc, sc)
    case 2: return V3(sc, 1, tc)
    case 3: return V3(sc, -1, -tc)
    case 4: return V3(sc, -tc, 1)
    default: return V3(-sc, -tc, -1)
    }
}

/// Six cube-map faces of stars, nebula clouds and a milky band.
func skyboxImages(seed: UInt64, a: V3, b: V3, size: Int = 1024) -> [NSImage] {
    let nz = Noise(seed: seed)
    var r = RNG(seed: seed ^ 0xABCDEF)
    let band = r.dir()
    let low = 256
    var out: [NSImage] = []
    for f in 0..<6 {
        let neb = makeContext(low, low) { x, y in
            let sc = 2 * (Float(x) + 0.5) / Float(low) - 1
            let tc = 2 * (Float(y) + 0.5) / Float(low) - 1
            let d = simd_normalize(cubeDir(f, sc, tc))
            let n1 = nz.fbm(d * 1.6, octaves: 5)
            let n2 = nz.fbm(d * 3.1 + V3(17, 3, 9), octaves: 4)
            let nebAmt = smooth(-0.05, 0.55, n1)
            var col = mix3(a, b, clamp01(n2 * 0.9 + 0.5)) * nebAmt * 0.3
            let bd = simd_dot(d, band)
            let milky = exp(-bd * bd / 0.025) * (0.5 + 0.5 * nz.fbm(d * 7, octaves: 4))
            col += V3(0.78, 0.76, 0.9) * milky * 0.12
            col += V3(0.006, 0.007, 0.016)
            return V4(col.x, col.y, col.z, 1)
        }.makeImage()!
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: SRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(neb, in: CGRect(x: 0, y: 0, width: size, height: size))
        var sr = RNG(seed: seed &+ UInt64(f) &* 1013)
        for _ in 0..<2400 {
            let x = CGFloat(sr.float()) * CGFloat(size)
            let y = CGFloat(sr.float()) * CGFloat(size)
            let big = sr.chance(0.025)
            let rr = CGFloat(big ? sr.range(1.3, 2.4) : sr.range(0.35, 1.05))
            let tint = sr.float()
            let c: (CGFloat, CGFloat, CGFloat) = tint < 0.18 ? (1, 0.82, 0.62) : tint < 0.36 ? (0.72, 0.82, 1) : (1, 1, 1)
            let br = CGFloat(sr.range(0.3, 1.0))
            if big {
                ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 0.07))
                ctx.fillEllipse(in: CGRect(x: x - rr * 2.2, y: y - rr * 2.2, width: rr * 4.4, height: rr * 4.4))
            }
            ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: br))
            ctx.fillEllipse(in: CGRect(x: x - rr, y: y - rr, width: rr * 2, height: rr * 2))
        }
        out.append(image(ctx))
    }
    return out
}

/// Equirectangular cloud layer with alpha.
func cloudImage(seed: UInt64, cover: Float, tint: V3) -> NSImage {
    let nz = Noise(seed: seed ^ 0x5555)
    let w = 1024, h = 512
    return image(makeContext(w, h) { x, y in
        let lon = (Float(x) + 0.5) / Float(w) * 2 * .pi
        let lat = .pi / 2 - (Float(y) + 0.5) / Float(h) * .pi
        let d = V3(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
        let warp = V3(nz.noise(d.x * 2, d.y * 2, d.z * 2), nz.noise(d.x * 2 + 5, d.y * 2, d.z * 2), nz.noise(d.x * 2, d.y * 2 + 9, d.z * 2)) * 0.3
        let n = nz.fbm(d * 2.8 + warp, octaves: 6) * 0.5 + 0.5
        let a = smooth(0.72 - cover * 0.5, 0.86 - cover * 0.5, n) * 0.92
        let shade = 0.8 + 0.2 * smooth(0.4, 0.8, n)
        return V4(tint.x * shade, tint.y * shade, tint.z * shade, a)
    })
}

/// Tileable rocky detail texture plus matching normal map.
final class DetailTex {
    static let shared = DetailTex()
    let diffuse: NSImage
    let normal: NSImage
    let glow: NSImage
    let water: NSImage

    private init() {
        let S = 512
        var hgt = [Float](repeating: 0, count: S * S)
        hgt.withUnsafeMutableBufferPointer { hp in
            DispatchQueue.concurrentPerform(iterations: S) { y in
                for x in 0..<S {
                    var v: Float = 0, amp: Float = 0.5, per = 8
                    for o in 0..<6 {
                        v += amp * pvalue(Float(x) / Float(S) * Float(per), Float(y) / Float(S) * Float(per), per, 77 &+ UInt64(o))
                        amp *= 0.5
                        per *= 2
                    }
                    hp[y * S + x] = v
                }
            }
        }
        diffuse = image(makeContext(S, S) { x, y in
            let g = 0.74 + 0.5 * (hgt[y * S + x] - 0.48)
            return V4(g, g, g, 1)
        })
        normal = image(makeContext(S, S) { x, y in
            let hx = hgt[y * S + (x + 1) % S] - hgt[y * S + (x + S - 1) % S]
            let hy = hgt[((y + 1) % S) * S + x] - hgt[((y + S - 1) % S) * S + x]
            let n = simd_normalize(V3(-hx * 7, hy * 7, 1)) * 0.5 + 0.5
            return V4(n.x, n.y, n.z, 1)
        })
        // gentle waves normal map
        var wh = [Float](repeating: 0, count: 256 * 256)
        for y in 0..<256 {
            for x in 0..<256 {
                var v: Float = 0, amp: Float = 0.5, per = 4
                for o in 0..<4 {
                    v += amp * pvalue(Float(x) / 256 * Float(per), Float(y) / 256 * Float(per), per, 900 &+ UInt64(o))
                    amp *= 0.5; per *= 2
                }
                wh[y * 256 + x] = v
            }
        }
        water = image(makeContext(256, 256) { x, y in
            let hx = wh[y * 256 + (x + 1) % 256] - wh[y * 256 + (x + 255) % 256]
            let hy = wh[((y + 1) % 256) * 256 + x] - wh[((y + 255) % 256) * 256 + x]
            let n = simd_normalize(V3(-hx * 5, hy * 5, 1)) * 0.5 + 0.5
            return V4(n.x, n.y, n.z, 1)
        })
        glow = image(makeContext(64, 64) { x, y in
            let dx = (Float(x) - 31.5) / 32, dy = (Float(y) - 31.5) / 32
            let d = sqrt(dx * dx + dy * dy)
            let a = powf(max(0, 1 - d), 2.2)
            return V4(1, 1, 1, a)
        })
    }
}

/// Banded gas giant texture.
func giantImage(_ g: GiantSpec, seed: UInt64) -> NSImage {
    let nz = Noise(seed: seed ^ 0x77)
    let w = 1024, h = 512
    return image(makeContext(w, h) { x, y in
        let lon = (Float(x) + 0.5) / Float(w) * 2 * .pi
        let lat = .pi / 2 - (Float(y) + 0.5) / Float(h) * .pi
        let d = V3(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
        let warp = nz.fbm(d * V3(3, 9, 3), octaves: 4) * 0.35
        let t = d.y * 5 + warp
        let b1 = 0.5 + 0.5 * sin(t * 3.1)
        let b2 = 0.5 + 0.5 * sin(t * 7.3 + 1.7)
        var c = mix3(g.c1, g.c2, b1)
        c = mix3(c, g.c3, b2 * 0.45)
        // a big storm
        let sd = simd_distance(d, simd_normalize(V3(0.6, -0.35, 0.7)))
        c = mix3(c, g.c2 * 0.75 + V3(0.2, 0.05, 0), smooth(0.2, 0.08, sd) * 0.8)
        c *= 0.88 + 0.12 * nz.noise(d.x * 20, d.y * 60, d.z * 20)
        return V4(c.x, c.y, c.z, 1)
    })
}

func ringImage(color: V3, seed: UInt64) -> NSImage {
    var r = RNG(seed: seed)
    let w = 512
    var bands = [Float](repeating: 0, count: w)
    for i in 0..<w { bands[i] = r.float() }
    return image(makeContext(w, 4) { x, _ in
        let u = Float(x) / Float(w)
        var a: Float = 0
        for k in 0..<5 {
            let idx = min(w - 1, (x / (1 << k)) * (1 << k))
            a += bands[idx] * (0.5 / Float(k + 1))
        }
        a = clamp01(a * 0.9) * smooth(0, 0.08, u) * smooth(1, 0.85, u)
        if u > 0.55 && u < 0.6 { a *= 0.1 }
        let c = color * (0.75 + 0.5 * bands[x])
        return V4(c.x, c.y, c.z, a * 0.85)
    })
}

// MARK: - Geometry helpers

func buildGeometry(pos: UnsafePointer<Float>, nor: UnsafePointer<Float>, col: UnsafePointer<Float>?, uv: UnsafePointer<Float>?,
                   count: Int, indices: [UInt32]) -> SCNGeometry {
    var sources: [SCNGeometrySource] = []
    sources.append(SCNGeometrySource(data: Data(bytes: pos, count: count * 12), semantic: .vertex, vectorCount: count,
                                     usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
    sources.append(SCNGeometrySource(data: Data(bytes: nor, count: count * 12), semantic: .normal, vectorCount: count,
                                     usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
    if let col = col {
        sources.append(SCNGeometrySource(data: Data(bytes: col, count: count * 12), semantic: .color, vectorCount: count,
                                         usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
    }
    if let uv = uv {
        sources.append(SCNGeometrySource(data: Data(bytes: uv, count: count * 8), semantic: .texcoord, vectorCount: count,
                                         usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8))
    }
    let el = indices.withUnsafeBufferPointer { ib in
        SCNGeometryElement(data: Data(buffer: ib), primitiveType: .triangles, primitiveCount: indices.count / 3, bytesPerIndex: 4)
    }
    return SCNGeometry(sources: sources, elements: [el])
}

/// Flat-shaded mesh from a triangle soup; each triangle is turned to face away from the y axis.
func flatMesh(_ tris: [V3]) -> SCNGeometry {
    var pos: [Float] = []
    var nor: [Float] = []
    var idx: [UInt32] = []
    var i = 0
    while i + 2 < tris.count {
        let a = tris[i]
        var b = tris[i + 1], c = tris[i + 2]
        var n = simd_normalize(simd_cross(b - a, c - a))
        let cen = (a + b + c) / 3
        if simd_dot(n, V3(cen.x, 0, cen.z)) < 0 { swap(&b, &c); n = -n }
        for v in [a, b, c] {
            pos += [v.x, v.y, v.z]
            nor += [n.x, n.y, n.z]
            idx.append(UInt32(idx.count))
        }
        i += 3
    }
    return pos.withUnsafeBufferPointer { pp in
        nor.withUnsafeBufferPointer { np in
            buildGeometry(pos: pp.baseAddress!, nor: np.baseAddress!, col: nil, uv: nil, count: pos.count / 3, indices: idx)
        }
    }
}

/// A crystal: hexagonal bipyramid standing on y=0.
func crystalGeometry(height h: Float, radius r: Float, sides: Int = 6) -> SCNGeometry {
    var tris: [V3] = []
    let top = V3(0, h, 0), bot = V3(0, 0, 0)
    let ringY = h * 0.28
    for i in 0..<sides {
        let a0 = Float(i) / Float(sides) * 2 * .pi, a1 = Float(i + 1) / Float(sides) * 2 * .pi
        let p0 = V3(cos(a0) * r, ringY, sin(a0) * r), p1 = V3(cos(a1) * r, ringY, sin(a1) * r)
        tris += [top, p0, p1, bot, p1, p0]
    }
    return flatMesh(tris)
}

/// A lumpy rock: noise-displaced sphere.
func rockGeometry(seed: UInt64, squash: Float = 0.65) -> SCNGeometry {
    let nz = Noise(seed: seed)
    let seg = 14, rings = 9
    var verts: [V3] = []
    for r in 0...rings {
        for s in 0...seg {
            let th = Float.pi * Float(r) / Float(rings)
            let ph = 2 * Float.pi * Float(s % seg) / Float(seg)
            let d = V3(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
            let rad = 1 + 0.38 * nz.fbm(d * 1.4, octaves: 3)
            var p = d * rad
            p.y *= squash
            if p.y < -0.15 { p.y = -0.15 }
            verts.append(p + V3(0, 0.15, 0))
        }
    }
    var idx: [UInt32] = []
    let W = seg + 1
    for r in 0..<rings {
        for s in 0..<seg {
            let a = UInt32(r * W + s), b = UInt32(r * W + s + 1), c = UInt32((r + 1) * W + s), d = UInt32((r + 1) * W + s + 1)
            idx += [a, b, c, b, d, c]
        }
    }
    var nrm = [V3](repeating: .zero, count: verts.count)
    var i = 0
    while i < idx.count {
        let a = Int(idx[i]), b = Int(idx[i + 1]), c = Int(idx[i + 2])
        let n = simd_cross(verts[b] - verts[a], verts[c] - verts[a])
        nrm[a] += n; nrm[b] += n; nrm[c] += n
        i += 3
    }
    var pos: [Float] = [], nor: [Float] = []
    for (k, v) in verts.enumerated() {
        let n = simd_length(nrm[k]) > 0 ? simd_normalize(nrm[k]) : V3(0, 1, 0)
        pos += [v.x, v.y, v.z]
        nor += [n.x, n.y, n.z]
    }
    return pos.withUnsafeBufferPointer { pp in
        nor.withUnsafeBufferPointer { np in
            buildGeometry(pos: pp.baseAddress!, nor: np.baseAddress!, col: nil, uv: nil, count: verts.count, indices: idx)
        }
    }
}

/// Flat ring (annulus) in the XZ plane, u goes from inner to outer edge.
func ringGeometry(inner: Float, outer: Float, segments: Int = 160) -> SCNGeometry {
    var pos: [Float] = [], nor: [Float] = [], uv: [Float] = []
    var idx: [UInt32] = []
    for s in 0...segments {
        let a = Float(s) / Float(segments) * 2 * .pi
        let c = cos(a), sn = sin(a)
        pos += [c * inner, 0, sn * inner, c * outer, 0, sn * outer]
        nor += [0, 1, 0, 0, 1, 0]
        uv += [0, 0.5, 1, 0.5]
        if s < segments {
            let b = UInt32(s * 2)
            idx += [b, b + 2, b + 1, b + 1, b + 2, b + 3]
        }
    }
    return pos.withUnsafeBufferPointer { pp in
        nor.withUnsafeBufferPointer { np in
            uv.withUnsafeBufferPointer { up in
                buildGeometry(pos: pp.baseAddress!, nor: np.baseAddress!, col: nil, uv: up.baseAddress!, count: pos.count / 3, indices: idx)
            }
        }
    }
}

// MARK: - Building textures (grey detail; the block colour tints them). One texture = `tile` metres of wall.

final class BuildingTex {
    static let shared = BuildingTex()
    let images: [UInt8: NSImage]
    static let tile: [UInt8: Float] = [CONCRETE: 2, METAL: 2, GLASS: 2, WOOD: 1, CARPET: 1, CARPET2: 1, PAINT: 2, PLANTB: 1, LIGHTB: 1, PAVER: 2,
                                         ASPHALT: 4, BRICK: 2, GRASSB: 2, SOLAR: 2, ROOFTILE: 2, STONE: 3, WATERB: 4, FACADE1: 2, FACADE2: 2, FACADE3: 2, FACADE4: 2]

    private init() {
        let S = 512
        let nz = Noise(seed: 4242)
        func fbm2(_ x: Float, _ y: Float, _ o: Int, _ f: Float) -> Float { nz.fbm(V3(x * f, y * f, 0.37), octaves: o) }
        var im: [UInt8: NSImage] = [:]
        // concrete: 1 m panels with joints and small speckles
        im[CONCRETE] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            var g = 0.86 + 0.08 * fbm2(u, v, 5, 9) + 0.05 * nz.noise(u * 220, v * 220, 1)
            let jx = min(abs((u * 2).truncatingRemainder(dividingBy: 1)), 1 - (u * 2).truncatingRemainder(dividingBy: 1))
            let jy = min(abs((v * 2).truncatingRemainder(dividingBy: 1)), 1 - (v * 2).truncatingRemainder(dividingBy: 1))
            if min(jx, jy) < 0.006 { g *= 0.62 }
            return V4(g, g, g, 1)
        })
        // glass: panes with frames every metre, a soft sky reflection
        im[GLASS] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let fu = (u * 2).truncatingRemainder(dividingBy: 1), fv = (v * 2).truncatingRemainder(dividingBy: 1)
            if min(fu, 1 - fu) < 0.025 || min(fv, 1 - fv) < 0.025 { return V4(0.32, 0.33, 0.36, 1) }
            let refl = 0.75 + 0.35 * (1 - fv) + 0.08 * fbm2(u, v, 3, 3)
            let streak = max(0, 1 - abs(fu - fv * 0.5 - 0.3) * 8) * 0.25
            return V4(refl * 0.85 + streak, refl * 0.92 + streak, refl + streak, 1)
        })
        // brushed metal
        im[METAL] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let g = 0.8 + 0.12 * nz.noise(u * 4, v * 400, 2) + 0.06 * fbm2(u, v, 3, 6)
            let bolt = (abs((u * 4).truncatingRemainder(dividingBy: 1) - 0.5) < 0.02 && abs((v * 4).truncatingRemainder(dividingBy: 1) - 0.5) < 0.02) ? 0.5 : 1
            return V4(g * Float(bolt), g * Float(bolt), g * Float(bolt), 1)
        })
        // wood grain
        im[WOOD] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let warp = fbm2(u, v, 4, 3) * 2
            let ring = 0.5 + 0.5 * sin((u * 40 + warp * 6) )
            let g = 0.72 + 0.25 * ring + 0.06 * nz.noise(u * 300, v * 20, 4)
            let plank = (v * 6).truncatingRemainder(dividingBy: 1) < 0.02 ? 0.55 : 1
            return V4(g * Float(plank), g * 0.95 * Float(plank), g * 0.9 * Float(plank), 1)
        })
        // carpet fabric
        let carpet = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let weave = 0.5 + 0.5 * sin(u * 600) * sin(v * 600)
            let g = 0.8 + 0.1 * weave + 0.1 * fbm2(u, v, 4, 12)
            return V4(g, g, g, 1)
        })
        im[CARPET] = carpet; im[CARPET2] = carpet
        // plaster paint with a skirting board at the bottom of each 2 m tile... (subtle)
        im[PAINT] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let g = 0.93 + 0.05 * fbm2(u, v, 5, 14)
            return V4(g, g, g, 1)
        })
        im[PLANTB] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let leaf = 0.5 + 0.5 * nz.noise(u * 30, v * 30, 5)
            let g = 0.55 + 0.5 * leaf * leaf
            return V4(g * 0.85, g, g * 0.8, 1)
        })
        im[LIGHTB] = carpet
        // stone paving: 50 cm tiles in a running bond, each a slightly different shade
        im[PAVER] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 4, v = Float(y) / Float(S) * 4
            let row = floor(v)
            let uu = u + (Int(row) % 2 == 0 ? 0 : 0.5)
            let cx = floor(uu)
            let fu = uu - cx, fv = v - row
            if fu < 0.03 || fu > 0.97 || fv < 0.03 || fv > 0.97 { return V4(0.5, 0.48, 0.46, 1) }
            let t = hashF(Int(cx), Int(row), 9, 77)
            let g = 0.8 + 0.18 * t + 0.06 * fbm2(u / 4, v / 4, 4, 20)
            return V4(g, g * 0.98, g * 0.95, 1)
        })
        // asphalt: fine dark grain with a few patches
        im[ASPHALT] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let g = 0.82 + 0.12 * nz.noise(u * 300, v * 300, 3) + 0.1 * fbm2(u, v, 4, 5)
            return V4(g, g, g, 1)
        })
        // brick: 25 × 8 cm bricks in running bond, each a slightly different red, light mortar
        im[BRICK] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 8, v = Float(y) / Float(S) * 24
            let row = floor(v)
            let uu = u + (Int(row) % 2 == 0 ? 0 : 0.5)
            let cx = floor(uu)
            let fu = uu - cx, fv = v - row
            if fu < 0.05 || fv < 0.14 { return V4(0.78, 0.75, 0.7, 1) }
            let t = hashF(Int(cx), Int(row), 3, 91)
            let g = 0.85 + 0.15 * t + 0.08 * nz.noise(u * 9, v * 3, 2)
            return V4(0.66 * g, 0.3 * g, 0.22 * g, 1)
        })
        // grass: green with blades and darker patches
        im[GRASSB] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let blades = 0.5 + 0.5 * nz.noise(u * 260, v * 90, 7)
            let g = 0.7 + 0.25 * blades + 0.12 * fbm2(u, v, 4, 4)
            return V4(0.26 * g, 0.52 * g, 0.2 * g, 1)
        })
        // solar panels: dark blue cells with silver lines
        im[SOLAR] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 12, v = Float(y) / Float(S) * 12
            let fu = u - floor(u), fv = v - floor(v)
            if fu < 0.05 || fv < 0.05 { return V4(0.62, 0.65, 0.7, 1) }
            let g = 0.9 + 0.1 * nz.noise(u, v, 4)
            return V4(0.08 * g, 0.14 * g, 0.32 * g, 1)
        })
        // roof tiles: terracotta rows with a shadow at each overlap
        im[ROOFTILE] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 10, v = Float(y) / Float(S) * 7
            let row = floor(v), fv = v - row
            let uu = u + (Int(row) % 2 == 0 ? 0 : 0.5)
            let fu = uu - floor(uu)
            let curve = 0.85 + 0.15 * sin(fu * .pi)
            let shade = fv < 0.15 ? 0.6 : (0.8 + 0.2 * fv)
            let t = 0.9 + 0.1 * hashF(Int(floor(uu)), Int(row), 5, 13)
            let g = curve * shade * t
            return V4(0.72 * g, 0.34 * g, 0.2 * g, 1)
        })
        // stone: sandstone blocks 60 × 30 cm
        im[STONE] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S) * 5, v = Float(y) / Float(S) * 10
            let row = floor(v)
            let uu = u + (Int(row) % 2 == 0 ? 0 : 0.5)
            let fu = uu - floor(uu), fv = v - row
            if fu < 0.02 || fv < 0.04 { return V4(0.55, 0.5, 0.42, 1) }
            let t = 0.9 + 0.1 * hashF(Int(floor(uu)), Int(row), 6, 17)
            let g = t * (0.86 + 0.1 * fbm2(u / 5, v / 10, 5, 12))
            return V4(0.86 * g, 0.78 * g, 0.62 * g, 1)
        })
        // water: blue with soft ripples
        im[WATERB] = image(makeContext(S, S) { x, y in
            let u = Float(x) / Float(S), v = Float(y) / Float(S)
            let r = 0.5 + 0.5 * sin((u * 9 + fbm2(u, v, 3, 3) * 2) * 6.283)
            let g = 0.8 + 0.2 * r
            return V4(0.2 * g, 0.45 * g, 0.62 * g, 1)
        })
        for f in FACADES { im[f] = im[PAINT] }
        images = im
    }
}
