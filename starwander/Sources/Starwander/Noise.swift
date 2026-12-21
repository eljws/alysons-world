import Foundation
import simd

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>

// MARK: - Random numbers

struct RNG {
    var s: UInt64
    init(seed: UInt64) { s = seed &* 0x9E3779B97F4A7C15 &+ 0x632BE59BD9B4E019 }
    mutating func next() -> UInt64 {
        s = s &+ 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func float() -> Float { Float(next() >> 40) / 16777216.0 }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * float() }
    mutating func int(_ n: Int) -> Int { n <= 1 ? 0 : Int(next() % UInt64(n)) }
    mutating func chance(_ p: Float) -> Bool { float() < p }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
    mutating func dir() -> V3 {
        while true {
            let v = V3(range(-1, 1), range(-1, 1), range(-1, 1))
            let l = simd_length(v)
            if l > 0.1 && l < 1 { return v / l }
        }
    }
}

func hashU(_ a: Int, _ b: Int, _ c: Int, _ seed: UInt64) -> UInt64 {
    let x = UInt64(bitPattern: Int64(a)) &* 0x8CB92BA72F3D8DD7
    let y = UInt64(bitPattern: Int64(b)) &* 0x9E3779B185EBCA87
    let z = UInt64(bitPattern: Int64(c)) &* 0xC2B2AE3D27D4EB4F
    var r = RNG(seed: seed ^ x ^ (y >> 1) ^ (z << 1))
    return r.next()
}

func hashF(_ a: Int, _ b: Int, _ c: Int, _ seed: UInt64) -> Float {
    Float(hashU(a, b, c, seed) >> 40) / 16777216.0
}

// MARK: - Small math helpers

func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - e0) / (e1 - e0)))
    return t * t * (3 - 2 * t)
}
func clamp01(_ x: Float) -> Float { max(0, min(1, x)) }
func mix3(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }
func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

func hsv(_ h: Float, _ s: Float, _ v: Float) -> V3 {
    let hh = (h - floor(h)) * 6
    let i = Int(hh) % 6
    let f = hh - floor(hh)
    let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
    switch i {
    case 0: return V3(v, t, p)
    case 1: return V3(q, v, p)
    case 2: return V3(p, v, t)
    case 3: return V3(p, q, v)
    case 4: return V3(t, p, v)
    default: return V3(v, p, q)
    }
}

/// sRGB colour -> linear, for vertex colours.
func linear(_ c: V3) -> V3 { V3(powf(max(c.x, 0), 2.2), powf(max(c.y, 0), 2.2), powf(max(c.z, 0), 2.2)) }

// MARK: - Simplex noise

final class Noise {
    private var perm = [Int](repeating: 0, count: 512)

    init(seed: UInt64) {
        var p = Array(0..<256)
        var rng = RNG(seed: seed)
        for i in stride(from: 255, to: 0, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            p.swapAt(i, j)
        }
        for i in 0..<512 { perm[i] = p[i & 255] }
    }

    @inline(__always) private func grad(_ h: Int, _ x: Float, _ y: Float, _ z: Float) -> Float {
        switch h % 12 {
        case 0: return x + y
        case 1: return -x + y
        case 2: return x - y
        case 3: return -x - y
        case 4: return x + z
        case 5: return -x + z
        case 6: return x - z
        case 7: return -x - z
        case 8: return y + z
        case 9: return -y + z
        case 10: return y - z
        default: return -y - z
        }
    }

    func noise(_ xin: Float, _ yin: Float, _ zin: Float) -> Float {
        let F3: Float = 1.0 / 3.0
        let G3: Float = 1.0 / 6.0
        let s = (xin + yin + zin) * F3
        let fi = (xin + s).rounded(.down)
        let fj = (yin + s).rounded(.down)
        let fk = (zin + s).rounded(.down)
        let t = (fi + fj + fk) * G3
        let x0 = xin - (fi - t)
        let y0 = yin - (fj - t)
        let z0 = zin - (fk - t)
        var i1 = 0, j1 = 0, k1 = 0, i2 = 0, j2 = 0, k2 = 0
        if x0 >= y0 {
            if y0 >= z0 { i1 = 1; i2 = 1; j2 = 1 }
            else if x0 >= z0 { i1 = 1; i2 = 1; k2 = 1 }
            else { k1 = 1; i2 = 1; k2 = 1 }
        } else {
            if y0 < z0 { k1 = 1; j2 = 1; k2 = 1 }
            else if x0 < z0 { j1 = 1; j2 = 1; k2 = 1 }
            else { j1 = 1; i2 = 1; j2 = 1 }
        }
        let x1 = x0 - Float(i1) + G3
        let y1 = y0 - Float(j1) + G3
        let z1 = z0 - Float(k1) + G3
        let x2 = x0 - Float(i2) + 2 * G3
        let y2 = y0 - Float(j2) + 2 * G3
        let z2 = z0 - Float(k2) + 2 * G3
        let x3 = x0 - 1 + 3 * G3
        let y3 = y0 - 1 + 3 * G3
        let z3 = z0 - 1 + 3 * G3
        let ii = Int(fi) & 255
        let jj = Int(fj) & 255
        let kk = Int(fk) & 255
        let gi0 = perm[ii + perm[jj + perm[kk]]]
        let gi1 = perm[ii + i1 + perm[jj + j1 + perm[kk + k1]]]
        let gi2 = perm[ii + i2 + perm[jj + j2 + perm[kk + k2]]]
        let gi3 = perm[ii + 1 + perm[jj + 1 + perm[kk + 1]]]
        var n: Float = 0
        var t0 = 0.6 - x0 * x0 - y0 * y0 - z0 * z0
        if t0 > 0 { t0 *= t0; n += t0 * t0 * grad(gi0, x0, y0, z0) }
        var t1 = 0.6 - x1 * x1 - y1 * y1 - z1 * z1
        if t1 > 0 { t1 *= t1; n += t1 * t1 * grad(gi1, x1, y1, z1) }
        var t2 = 0.6 - x2 * x2 - y2 * y2 - z2 * z2
        if t2 > 0 { t2 *= t2; n += t2 * t2 * grad(gi2, x2, y2, z2) }
        var t3 = 0.6 - x3 * x3 - y3 * y3 - z3 * z3
        if t3 > 0 { t3 *= t3; n += t3 * t3 * grad(gi3, x3, y3, z3) }
        return 32 * n
    }

    @inline(__always) func n3(_ p: V3) -> Float { noise(p.x, p.y, p.z) }

    func fbm(_ p: V3, octaves: Int, lac: Float = 2.0, gain: Float = 0.5) -> Float {
        var a: Float = 1, f: Float = 1, sum: Float = 0, norm: Float = 0
        for _ in 0..<octaves {
            sum += a * noise(p.x * f, p.y * f, p.z * f)
            norm += a
            a *= gain
            f *= lac
        }
        return sum / norm
    }

    /// Sharp mountain ridges, roughly 0...1.
    func ridged(_ p: V3, octaves: Int) -> Float {
        var a: Float = 0.6, f: Float = 1, sum: Float = 0, w: Float = 1
        for _ in 0..<octaves {
            var n = 1 - abs(noise(p.x * f + 31.7, p.y * f, p.z * f))
            n = n * n * w
            w = min(1, n * 2)
            sum += n * a
            a *= 0.5
            f *= 2.1
        }
        return sum
    }
}

/// Tileable 2D value noise for textures (0...1).
func pvalue(_ x: Float, _ y: Float, _ period: Int, _ seed: UInt64) -> Float {
    let xf = floor(x), yf = floor(y)
    let xi = Int(xf), yi = Int(yf)
    let fx = x - xf, fy = y - yf
    let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
    @inline(__always) func h(_ i: Int, _ j: Int) -> Float {
        hashF(((i % period) + period) % period, ((j % period) + period) % period, 0, seed)
    }
    let a = h(xi, yi), b = h(xi + 1, yi), c = h(xi, yi + 1), d = h(xi + 1, yi + 1)
    let top = a + (b - a) * ux
    let bot = c + (d - c) * ux
    return top + (bot - top) * uy
}
