import Foundation
import simd

// Extra building materials for the sections
let ASPHALT: UInt8 = 15
let BRICK: UInt8 = 16
let GRASSB: UInt8 = 17
let SOLAR: UInt8 = 18
let ROOFTILE: UInt8 = 19
let STONE: UInt8 = 20
let WATERB: UInt8 = 21
let FACADE1: UInt8 = 22
let FACADE2: UInt8 = 23
let FACADE3: UInt8 = 24
let FACADE4: UInt8 = 25
let FACADES: [UInt8] = [FACADE1, FACADE2, FACADE3, FACADE4]

/// One plot of the city's street grid, filled with reusable sections.
/// A normal lot stacks three sections: a base (ground floor), a middle (repeated storeys) and a roof.
/// A whole lot is one standalone section (park, factory, power plant…).
/// Everything is chosen from the city seed, so a lot is a handful of numbers and nothing is stored per block.
struct Lot {
    var c: SIMD2<Float>         // centre in plan coordinates
    var n: SIMD2<Float>         // front direction (towards the street)
    var hx: Float, hy: Float    // half size across the front, and in depth
    var whole: Bool
    var kind: UInt8             // middle section, or standalone section if whole
    var base: UInt8
    var roof: UInt8
    var storeys: Int
    var colour: UInt8
    var seed: Int
    static let baseH: Float = 4.5
    var topH: Float { whole ? 0 : Lot.baseH + Float(storeys) * 3 }
    var top: Float { whole ? 34 : topH + 20 }
}

/// The catalogue of reusable sections.
enum Sections {
    static let base = ["Shopfront", "Glass lobby", "Colonnade", "Car park", "Loading dock"]
    static let middle = ["Flats with balconies", "Office curtain wall", "Brick lofts", "Stone apartments", "Laboratory", "Vertical farm", "Hotel"]
    static let roof = ["Roof garden", "Solar array", "Water tank", "Antenna mast", "Helipad", "Glass dome", "Pitched roof", "Plant room"]
    static let whole = ["Park", "Fountain square", "Factory", "Warehouse", "Power plant", "Greenhouse", "Sports ground", "Robot yard"]
    static var typeCount: Int { base.count + middle.count + roof.count + whole.count }
}

@inline(__always) private func fmod2(_ a: Float, _ m: Float) -> Float { let r = a.truncatingRemainder(dividingBy: m); return r < 0 ? r + m : r }

extension CityPlan {
    // MARK: Layout: streets and lots

    var streetPitch: Float { 3.2 * S }          // 64 m blocks in a 800 m city
    var streetW: Float { 0.5 * S }              // 10 m streets

    /// Ground-level material on the plaza: streets with sidewalks and lane lines, paving elsewhere.
    @inline(__always) func groundMat(_ u: Float, _ v: Float, far: Bool) -> UInt8 {
        let P = streetPitch, W = streetW
        let gu = u - (u / P).rounded() * P, gv = v - (v / P).rounded() * P
        let inU = abs(gu) < W / 2, inV = abs(gv) < W / 2
        if !inU && !inV { return PAVER }
        let side = inU && inV ? 0 : (inU ? abs(gu) : abs(gv))
        if side > W / 2 - 1.6 { return PAVER }                                       // sidewalk
        if !far && !(inU && inV) {
            let along = inU ? v : u
            if side < 0.08 && fmod2(along, 4) < 2 { return PAINT }                   // dashed centre line
        }
        if !far && inU && inV {                                                      // zebra crossings at junctions
            let a = abs(gu), b = abs(gv)
            if a > W / 2 - 2.6 && fmod2(gv, 0.8) < 0.4 { return PAINT }
            if b > W / 2 - 2.6 && fmod2(gu, 0.8) < 0.4 { return PAINT }
        }
        return ASPHALT
    }

    func makeLots(roadA: SIMD2<Float>, roadB: SIMD2<Float>) -> [Lot] {
        let P = streetPitch, W = streetW, R = radius
        let half = (P - W) / 2
        let kMax = Int(ceil(R / P)) + 1
        let margin = 0.3 * S
        func blocked(_ c: SIMD2<Float>, _ ex: Float) -> Bool {
            let e = ex + margin
            for dy in [-1, 0, 1] { for dx in [-1, 0, 1] where dx != 0 || dy != 0 {
                if !shape.inside(c + SIMD2(Float(dx), Float(dy)) * e) { return true }
            } }
            for p in outline where abs(p.x - c.x) < e && abs(p.y - c.y) < e { return true }
            for t in towers where abs(c.x - t.u) < ex + t.half + 0.25 * S && abs(c.y - t.v) < ex + t.half + 0.25 * S { return true }
            if CityGround.segDist(c, roadA, roadB) < ex * 1.42 + 0.4 * S { return true }
            if simd_length(c - depotUV) < ex * 1.42 + 4 * S { return true }
            return false
        }
        var out: [Lot] = []
        var idx = 0
        for bj in -kMax...kMax { for bi in -kMax...kMax {
            let lo = SIMD2(Float(bi) * P + W / 2, Float(bj) * P + W / 2)
            let bc = lo + half
            let r = simd_length(bc) / R
            let h0 = hashF(bi, bj, 11, seed)
            let toDepot = simd_dot(bc / max(simd_length(bc), 1), depotDir)
            var wk: Int? = nil
            if h0 < 0.11 { wk = 0 }
            else if r > 0.55 && toDepot > 0.5 && h0 < 0.75 { wk = [2, 3, 4, 5, 7][Int(hashF(bi, bj, 12, seed) * 5) % 5] }
            else if h0 > 0.93 { wk = hashF(bi, bj, 13, seed) < 0.5 ? 1 : 6 }
            else if r > 0.75 && h0 < 0.2 { wk = 5 }
            if let k = wk, !blocked(bc, half - 1) {
                idx += 1
                out.append(Lot(c: bc, n: SIMD2(0, -1), hx: half - 1, hy: half - 1, whole: true, kind: UInt8(k), base: 0, roof: 0, storeys: 0, colour: 0, seed: idx))
                continue
            }
            let lh = half / 2
            for q in 0..<4 {
                let qx = q % 2, qy = q / 2
                let c = lo + SIMD2(Float(qx * 2 + 1), Float(qy * 2 + 1)) * lh
                if blocked(c, lh - 0.5) { continue }
                let ai = bi * 2 + qx, aj = bj * 2 + qy
                let hq = hashF(ai, aj, 14, seed), h2 = hashF(ai, aj, 15, seed), h3 = hashF(ai, aj, 16, seed), h4 = hashF(ai, aj, 17, seed)
                let n: SIMD2<Float> = hq < 0.5 ? SIMD2(qx == 0 ? -1 : 1, 0) : SIMD2(0, qy == 0 ? -1 : 1)
                let pick = Int(h2 * 5) % 5
                var mid: Int, st: Int
                if r < 0.35 { mid = [1, 1, 6, 4, 3][pick]; st = 8 + Int(h3 * 13) }
                else if r < 0.65 { mid = [0, 0, 2, 3, 6][pick]; st = 4 + Int(h3 * 7) }
                else { mid = [0, 2, 5, 4, 0][pick]; st = 2 + Int(h3 * 5) }
                var base = h4 < 0.7 ? 0 : 3
                if (mid == 1 || mid == 6) && h4 < 0.5 { base = 1 }
                if mid == 3 && h4 < 0.55 { base = 2 }
                if (mid == 4 || mid == 5) && h4 > 0.6 { base = 4 }
                let h5 = hashF(ai, aj, 18, seed)
                var roof = [0, 1, 2, 7][Int(h5 * 4) % 4]
                if st <= 6 && (mid == 0 || mid == 2) && h5 < 0.55 { roof = 6 }
                if mid == 4 && h5 < 0.45 { roof = 5 }
                if st >= 12 { roof = h5 < 0.4 ? 4 : (h5 < 0.75 ? 3 : 1) }
                idx += 1
                out.append(Lot(c: c, n: n, hx: lh - 0.5, hy: lh - 0.5, whole: false, kind: UInt8(mid), base: UInt8(base), roof: UInt8(roof),
                               storeys: st, colour: UInt8(Int(hashF(ai, aj, 19, seed) * 4) % 4), seed: idx))
            }
        } }
        return out
    }

    // MARK: Section equations

    /// Lot-local coordinates: x across the front, y in depth (y = -hy at the street side).
    @inline(__always) func lotLocal(_ L: Lot, _ u: Float, _ v: Float) -> (Float, Float) {
        let d = SIMD2(u, v) - L.c
        return (simd_dot(d, SIMD2(-L.n.y, L.n.x)), -simd_dot(d, L.n))
    }

    func lotHit(_ L: Lot, _ u: Float, _ v: Float, _ h: Float, _ minT: Float) -> Hit? {
        if h > L.top { return nil }
        let (x, y) = lotLocal(L, u, v)
        if abs(x) > L.hx + 2 || abs(y) > L.hy + 2 { return nil }
        if L.whole { return wholeHit(L, x, y, h, minT) }
        if h < 0.2 { return nil }                           // the street paving shows through
        let bx = L.hx - 1.5, by = L.hy - 1.5
        if h < Lot.baseH { return baseHit(L, x, y, h, bx, by, minT) }
        if h < L.topH { return midHit(L, x, y, h, bx, by, minT) }
        return roofHit(L, x, y, h - L.topH, bx, by, minT)
    }

    @inline(__always) private func farSlab(_ hm: Float, _ minT: Float, _ period: Float) -> Bool {
        let lo = hm - minT * 0.5
        let L = ceil(lo / period) * period
        return L < lo + minT
    }

    private func wallMat(_ L: Lot) -> UInt8 {
        switch L.kind {
        case 0: return FACADES[Int(L.colour) % 4]
        case 2: return BRICK
        case 3: return STONE
        case 4: return PAINT
        default: return CONCRETE
        }
    }

    // Ground floor
    private func baseHit(_ L: Lot, _ x: Float, _ y: Float, _ h: Float, _ bx: Float, _ by: Float, _ minT: Float) -> Hit? {
        let ax = abs(x), ay = abs(y), far = minT > 0.5
        let inFoot = ax <= bx && ay <= by
        let b = L.base
        if !inFoot {
            if y < 0 && ax < bx && y >= -by - 1.6 {                                   // in front, on the sidewalk side
                if b == 0 && h >= 3.0 && h < 3.0 + max(0.12, minT) { return Hit(phase: 4, mat: FACADES[Int(L.colour + 1) % 4]) }   // awning
                if b == 4 && h < 1.2 { return Hit(phase: 3, mat: CONCRETE) }                                                   // dock platform
            }
            if b == 1 && y < 0 && ax < 4 && y >= -by - 3 && h >= 3.6 && h < 3.6 + max(0.25, minT) { return Hit(phase: 4, mat: METAL) } // canopy
            return nil
        }
        if h > Lot.baseH - max(0.3, minT) { return Hit(phase: 3, mat: CONCRETE) }    // ceiling slab
        if ax > bx - 0.6 && ay > by - 0.6 { return Hit(phase: 3, mat: CONCRETE) }    // corner columns
        // colonnade: the shop wall is 3 m back, columns stand on the front line
        if b == 2 && y < -by + 3 {
            if y < -by + max(0.6, minT) { return fmod2(x, 3.5) < 0.6 ? Hit(phase: 3, mat: STONE) : nil }
            if y > -by + 3 - max(0.2, minT) { return Hit(phase: 4, mat: h < 3.2 ? GLASS : STONE) }
            return nil
        }
        let sT = max(0.3, minT)
        let onShell = ax > bx - sT || ay > by - sT
        if onShell {
            let onX = (bx - ax) < (by - ay)
            let s = onX ? y : x
            let front = !onX && y < 0
            switch b {
            case 0:     // shopfront: glass between columns, a sign band with lights
                if !front { return Hit(phase: 4, mat: wallMat(L)) }
                if fmod2(s, 4) < 0.4 { return Hit(phase: 3, mat: CONCRETE) }
                if h < 3.0 { return Hit(phase: 4, mat: GLASS) }
                if !far && h >= 3.4 && h < 3.8 && fmod2(s, 8) > 2 && fmod2(s, 8) < 6 { return Hit(phase: 6, mat: LIGHTB) }
                return Hit(phase: 4, mat: FACADES[Int(L.colour + 2) % 4])
            case 1:     // glass lobby with a door
                if front && abs(s) < 1.5 && h < 2.6 { return nil }
                if fmod2(s, 2) < 0.12 || h > 4.0 { return Hit(phase: 3, mat: METAL) }
                return Hit(phase: 4, mat: GLASS)
            case 3:     // car park: open bays and an entrance
                if front && abs(s) < 2.5 && h < 3 { return nil }
                if h > 1.0 && h < 3.6 && fmod2(s, 3) > 0.5 && fmod2(s, 3) < 2.5 { return nil }
                return Hit(phase: 4, mat: CONCRETE)
            case 4:     // loading dock: roll doors
                if front && fmod2(s, 5) > 0.8 && fmod2(s, 5) < 4.2 && h < 3.6 { return Hit(phase: 4, mat: METAL) }
                return Hit(phase: 4, mat: CONCRETE)
            default:
                return Hit(phase: 4, mat: wallMat(L))
            }
        }
        if far { return nil }
        // inside: ceiling lights, shop counters, parked cars
        if h >= 4.0 && h < 4.15 && fmod2(x, 4) > 1.8 && fmod2(x, 4) < 2.2 && fmod2(y, 4) > 1.8 && fmod2(y, 4) < 2.2 { return Hit(phase: 6, mat: LIGHTB) }
        if b == 0 && h < 1.0 && y > by - 2.5 && y < by - 1.8 && ax < bx - 2 { return Hit(phase: 6, mat: WOOD) }
        if b == 3 {
            let cx = fmod2(x, 3) - 1.5, cy = fmod2(y, 6) - 3
            if abs(cx) < 0.85 && abs(cy) < 2.1 && h < 1.4 && hashF(Int(floor(x / 3)), Int(floor(y / 6)), L.seed, seed) < 0.6 {
                if h < 0.5 && abs(cy) > 1.3 && abs(cx) > 0.55 { return Hit(phase: 6, mat: METAL) }          // wheels
                if h >= 0.5 { return Hit(phase: 6, mat: h > 1.0 ? GLASS : FACADES[Int(floor(x / 3) + floor(y / 6)) & 3]) }
            }
        }
        return nil
    }

    // Repeated storeys
    private func midHit(_ L: Lot, _ x: Float, _ y: Float, _ h: Float, _ bx: Float, _ by: Float, _ minT: Float) -> Hit? {
        let ax = abs(x), ay = abs(y), far = minT > 0.5
        let hm = h - Lot.baseH
        let fh = fmod2(hm, 3)
        let style = L.kind
        let inFoot = ax <= bx && ay <= by
        if !inFoot {
            if style == 0 && ax < bx && ay > by && ay <= by + 1.4 {                      // balconies front and back
                let bay = fmod2(x, 6.4)
                if bay > 0.8 && bay < 5.6 {
                    if far ? farSlab(hm, minT, 3) : fh < 0.25 { return Hit(phase: 3, mat: CONCRETE) }
                    let rail = far ? minT : 0.1
                    if fh < 1.1 && (ay > by + 1.4 - rail || bay < 0.8 + rail || bay > 5.6 - rail) { return Hit(phase: 4, mat: METAL) }
                }
            }
            if style == 4 && ax <= bx + 0.8 && ay <= by + 0.8 && fh >= 2.4 && fh < 2.4 + max(0.15, minT) { return Hit(phase: 4, mat: METAL) }   // sun shades
            return nil
        }
        if ax > bx - 0.6 && ay > by - 0.6 { return Hit(phase: 3, mat: style == 2 ? BRICK : (style == 3 ? STONE : CONCRETE)) }
        let sT: Float = max(style == 6 ? 0.6 : 0.3, minT)
        let dd = min(bx - ax, by - ay)              // depth into the wall from outside
        let onShell = dd < sT
        if !onShell {
            if far ? farSlab(hm, minT, 3) : fh < 0.3 {
                if far || fh < 0.2 { return Hit(phase: 3, mat: CONCRETE) }
                return Hit(phase: 5, mat: style == 1 || style == 4 ? CARPET2 : (style == 5 ? CONCRETE : WOOD))
            }
        }
        if onShell {
            let onX = (bx - ax) < (by - ay)
            let s = onX ? y : x
            if fh < 0.3 && !far { return Hit(phase: 3, mat: CONCRETE) }
            switch style {
            case 0:
                let bay = fmod2(s, 3.2)
                return Hit(phase: 4, mat: bay > 0.8 && bay < 2.4 && fh > 0.9 && fh < 2.4 ? GLASS : wallMat(L))
            case 1:
                if fh > 2.6 { return Hit(phase: 4, mat: METAL) }
                if !far && fmod2(s, 1.5) < 0.1 { return Hit(phase: 3, mat: METAL) }
                return Hit(phase: 4, mat: GLASS)
            case 2:
                let bay = fmod2(s, 2.4)
                if bay > 0.6 && bay < 1.8 && fh > 0.8 && fh < 2.3 { return Hit(phase: 4, mat: GLASS) }
                if bay > 0.45 && bay < 1.95 && ((fh >= 2.3 && fh < 2.5) || (fh >= 0.7 && fh < 0.8)) { return Hit(phase: 4, mat: CONCRETE) }
                return Hit(phase: 4, mat: BRICK)
            case 3:
                let bay = fmod2(s, 2.5)
                return Hit(phase: 4, mat: bay > 0.7 && bay < 1.8 && fh > 0.6 && fh < 2.5 ? GLASS : STONE)
            case 4:
                return Hit(phase: 4, mat: fh > 1.0 && fh < 2.1 ? GLASS : PAINT)
            case 5:
                if fmod2(s, 3) < 0.15 || fh < 0.3 { return Hit(phase: 3, mat: METAL) }
                return Hit(phase: 4, mat: GLASS)
            default:    // hotel: deep concrete grid with recessed glass
                if fmod2(s, 2) < 0.35 || fh < 0.45 { return Hit(phase: 3, mat: CONCRETE) }
                if dd > sT - max(0.12, far ? sT : 0) { return Hit(phase: 4, mat: GLASS) }
                return nil
            }
        }
        if far { return nil }
        // inside
        if fh >= 2.7 && fh < 2.85 && fmod2(x, 4) > 1.8 && fmod2(x, 4) < 2.2 && fmod2(y, 4) > 1.8 && fmod2(y, 4) < 2.2 { return Hit(phase: 6, mat: LIGHTB) }
        if style == 5 {                                                                  // vertical farm shelves
            if fmod2(y, 1.6) < 0.6 && ax < bx - 1.5 {
                if (fh >= 0.4 && fh < 0.5) || (fh >= 1.4 && fh < 1.5) { return Hit(phase: 6, mat: METAL) }
                if (fh >= 0.5 && fh < 0.9) || (fh >= 1.5 && fh < 1.9) { return Hit(phase: 6, mat: PLANTB) }
            }
            return nil
        }
        if style != 1 && fmod2(x + bx, 6) < 0.12 && fh < 2.7 && !(abs(fmod2(y, 6) - 3) < 0.6 && fh < 2.2) { return Hit(phase: 5, mat: PAINT) }   // room walls
        if style == 1 || style == 4 {                                                    // desks
            if fmod2(x, 3) > 1 && fmod2(x, 3) < 2 && fmod2(y, 3) > 1 && fmod2(y, 3) < 1.8 && fh >= 0.7 && fh < 0.8 { return Hit(phase: 6, mat: WOOD) }
        } else if fh >= 0.3 && fh < 0.8 {                                               // beds and sofas
            let cx = fmod2(x + bx, 6), cy = fmod2(y, 6)
            if cx > 1 && cx < 3 && cy > 0.6 && cy < 2.6 && fh < 0.6 { return Hit(phase: 6, mat: style == 6 ? CARPET : FACADES[Int(L.colour + 3) % 4]) }
        }
        return nil
    }

    // Roof sections
    private func roofHit(_ L: Lot, _ x: Float, _ y: Float, _ r: Float, _ bx: Float, _ by: Float, _ minT: Float) -> Hit? {
        let ax = abs(x), ay = abs(y), far = minT > 0.5
        if L.kind == 3 && r < 0.6 && ax <= bx + 0.4 && ay <= by + 0.4 { return Hit(phase: 4, mat: STONE) }   // cornice
        if ax > bx || ay > by { return nil }
        let rf = L.roof
        if rf == 6 {                                                                     // pitched roof, ridge along x
            let rh = (by - ay) * 0.7
            if r < rh {
                if r > rh - max(0.4, minT) { return Hit(phase: 4, mat: ROOFTILE) }
                if ax > bx - max(0.3, minT) { return Hit(phase: 4, mat: wallMat(L)) }
            }
            return nil
        }
        if r < max(0.3, far ? minT : 0) { return Hit(phase: 3, mat: CONCRETE) }
        if (ax > bx - max(0.3, minT) || ay > by - max(0.3, minT)) && r < 1.1 { return Hit(phase: 4, mat: L.kind == 1 ? METAL : wallMat(L)) }   // parapet
        let m = min(bx, by)
        switch rf {
        case 0:     // garden: lawn and round shrubs
            if r < 0.5 { return Hit(phase: 4, mat: GRASSB) }
            let gx = floor(x / 4), gy = floor(y / 4)
            let cx = fmod2(x, 4) - 2, cy = fmod2(y, 4) - 2
            if hashF(Int(gx), Int(gy), L.seed, seed) < 0.55 && cx * cx + cy * cy + (r - 1.3) * (r - 1.3) < 1.1 { return Hit(phase: 4, mat: PLANTB) }
            return nil
        case 1:     // solar panels in tilted rows
            let w = fmod2(y, 2.6)
            if w < 2.0 && ax < bx - 1 {
                let ph = 0.5 + w * 0.35
                if abs(r - ph) < max(0.08, minT * 0.5) { return Hit(phase: 4, mat: SOLAR) }
                if !far && r < ph && fmod2(x, 3) < 0.1 { return Hit(phase: 4, mat: METAL) }
            }
            return nil
        case 2:     // water tank on legs
            let tx = x - bx * 0.45, ty = y - by * 0.35
            let d = sqrt(tx * tx + ty * ty)
            if r < 3 { return abs(abs(tx) - 1.5) < max(0.15, minT * 0.5) && abs(abs(ty) - 1.5) < max(0.15, minT * 0.5) ? Hit(phase: 4, mat: METAL) : nil }
            if r < 6.5 && d < 2.2 { return Hit(phase: 4, mat: fmod2(r, 1) < 0.12 && !far ? METAL : WOOD) }
            if r >= 6.5 && r < 7.6 && d < 2.3 * (1 - (r - 6.5) / 1.1) { return Hit(phase: 4, mat: METAL) }
            return nil
        case 3:     // antenna mast with a light on top
            let d = sqrt(x * x + y * y)
            if d < max(0.35, minT * 0.5) && r < 18 { return Hit(phase: 4, mat: METAL) }
            if r >= 18 && r < 18.6 && d < max(0.5, minT * 0.5) { return Hit(phase: 6, mat: LIGHTB) }
            if abs(x - bx * 0.5) < 3 && abs(y) < 2 && r < 2.5 { return Hit(phase: 4, mat: METAL) }
            return nil
        case 4:     // helipad with an H and edge lights
            let d = sqrt(x * x + y * y), R = m - 0.8
            if r < 1.0 && d < R {
                if !far && r >= 0.9 {
                    if abs(x) < 2.5 && abs(y) < 3.5 && (abs(abs(x) - 2.1) < 0.4 || abs(y) < 0.4) { return Hit(phase: 6, mat: PAINT) }
                    if abs(d - (R - 1.5)) < 0.25 { return Hit(phase: 6, mat: PAINT) }
                }
                return Hit(phase: 4, mat: CONCRETE)
            }
            if r >= 1.0 && r < 1.25 && abs(d - R + 0.3) < 0.3 && fmod2(atan2(y, x) * R, 3) < 0.4 { return Hit(phase: 6, mat: LIGHTB) }
            return nil
        case 5:     // glass dome with ribs
            let R0 = m * 0.85
            let d = sqrt(x * x + y * y + r * r)
            if abs(d - R0) < max(0.15, minT * 0.5) {
                if !far && fmod2(atan2(y, x) * R0, 4) < 0.25 { return Hit(phase: 3, mat: METAL) }
                return Hit(phase: 4, mat: GLASS)
            }
            if !far && d < R0 - 0.5 && r < 1.0 && fmod2(x, 3) < 1.4 { return Hit(phase: 6, mat: PLANTB) }
            return nil
        default:    // plant room with vents and a fan
            if abs(x) < bx * 0.5 && abs(y) < by * 0.4 && r < 3.2 {
                if !far && fmod2(x, 1) < 0.15 && r > 1 && r < 2.5 && abs(y) > by * 0.4 - 0.2 { return Hit(phase: 4, mat: CONCRETE) }
                return Hit(phase: 4, mat: METAL)
            }
            let fx = x - bx * 0.25
            if r >= 3.2 && r < 3.4 && fx * fx + y * y < 1.4 { return Hit(phase: 4, mat: METAL) }
            return nil
        }
    }

    // Standalone sections that fill a whole block
    private func wholeHit(_ L: Lot, _ x: Float, _ y: Float, _ h: Float, _ minT: Float) -> Hit? {
        let far = minT > 0.5
        let ax = abs(x), ay = abs(y)
        let hx = L.hx, hy = L.hy
        if ax > hx || ay > hy { return nil }
        // ground layer (far away it is the cell just below the ground line)
        let ground = far ? (h < 0 && h >= -minT) : (h >= 0 && h < 0.25)
        if h < -minT { return nil }
        func tree(_ cx: Float, _ cy: Float, _ hh: Float) -> Hit? {
            if cx * cx + cy * cy < max(0.25, minT * 0.5) * max(0.25, minT * 0.5) && hh < 3.2 && hh >= 0 { return Hit(phase: 4, mat: WOOD) }
            let dz = hh - 4.6
            if cx * cx + cy * cy + dz * dz < 2.4 * 2.4 { return Hit(phase: 4, mat: PLANTB) }
            return nil
        }
        switch L.kind {
        case 0:     // park: lawns, paths, trees, a pond
            let path = ax < 1.5 || ay < 1.5 || abs(ax - ay) < 1.2
            let px = x - hx * 0.45, py = y + hy * 0.45
            let pd = sqrt(px * px + py * py)
            if pd < 6 {
                if ground { return Hit(phase: 2, mat: pd < 5.4 ? WATERB : STONE) }
                if !far && pd >= 5.4 && h < 0.5 { return Hit(phase: 4, mat: STONE) }
                return nil
            }
            if ground { return path ? nil : Hit(phase: 2, mat: GRASSB) }
            if path || h < 0 { return nil }
            let gx = floor(x / 7), gy = floor(y / 7)
            if hashF(Int(gx), Int(gy), L.seed, seed) > 0.72 { return nil }
            let jx = (hashF(Int(gx), Int(gy), L.seed + 1, seed) - 0.5) * 2, jy = (hashF(Int(gx), Int(gy), L.seed + 2, seed) - 0.5) * 2
            return tree(fmod2(x, 7) - 3.5 - jx, fmod2(y, 7) - 3.5 - jy, h)
        case 1:     // fountain square
            let d = sqrt(x * x + y * y)
            if d < 7.4 {
                if d > 6.6 { return h < 0.7 && h >= (far ? -minT : 0) ? Hit(phase: 4, mat: STONE) : nil }
                if ground { return Hit(phase: 2, mat: WATERB) }
                if d < 0.8 && h < 3 { return Hit(phase: 4, mat: STONE) }
                if d < max(0.25, minT * 0.5) && h < 5.5 { return Hit(phase: 6, mat: WATERB) }
                if d < 2.4 && h >= 1.6 && h < 1.6 + max(0.2, minT) { return Hit(phase: 4, mat: STONE) }   // upper bowl
                return nil
            }
            if !far && abs(d - 10) < 0.35 && h >= 0.4 && h < 0.5 { return Hit(phase: 6, mat: WOOD) }      // ring bench
            if !far && abs(d - 10) < 0.35 && h < 0.4 && fmod2(atan2(y, x) * 10, 3) < 0.3 { return Hit(phase: 6, mat: STONE) }
            let lx = ax - hx * 0.7, ly = ay - hy * 0.7
            if lx * lx + ly * ly < max(0.15, minT * 0.5) * max(0.15, minT * 0.5) && h < 4 && h >= 0 { return Hit(phase: 4, mat: METAL) }
            if lx * lx + ly * ly < 0.4 * 0.4 && h >= 4 && h < 4.5 { return Hit(phase: 6, mat: LIGHTB) }
            if ax > hx - 5 || ay > hy - 5 {
                if h < 0 { return nil }
                let g = fmod2(ax > hx - 5 ? y : x, 8) - 4, e = (ax > hx - 5 ? ax - hx : ay - hy) + 2.5
                return tree(g, e, h)
            }
            return nil
        case 2:     // factory: brick hall, sawtooth roof, chimney
            let bx = hx - 2, by = hy - 2
            let cx = x - (bx - 4), cy = y - (by - 4)
            let cd = sqrt(cx * cx + cy * cy)
            if cd < 1.7 && h >= 0 && h < 26 { return Hit(phase: 4, mat: h > 24 && h < 25 ? CONCRETE : BRICK) }
            if cd < 0.5 && h >= 26 && h < 26.5 { return Hit(phase: 6, mat: LIGHTB) }
            if ax > bx || ay > by || h < 0.2 { return nil }
            let t = fmod2(y, 6)
            let roofTop = 8 + t * 0.5
            if h >= 8 {
                if h >= roofTop { return nil }
                if t > 6 - max(0.3, minT) { return Hit(phase: 4, mat: GLASS) }
                if h > roofTop - max(0.4, minT) { return Hit(phase: 4, mat: METAL) }
                if ax > bx - max(0.4, minT) || ay > by - max(0.4, minT) { return Hit(phase: 4, mat: BRICK) }
                return nil
            }
            if ax > bx - max(0.4, minT) || ay > by - max(0.4, minT) {
                let onX = (bx - ax) < (by - ay)
                let s = onX ? y : x
                if !onX && y < 0 && abs(s) < 3 && h < 5 { return Hit(phase: 4, mat: METAL) }
                if fmod2(s, 4) > 1 && fmod2(s, 4) < 3 && h > 2 && h < 6.5 { return Hit(phase: 4, mat: GLASS) }
                return Hit(phase: 4, mat: BRICK)
            }
            if far { return nil }
            if h > 7.7 { return Hit(phase: 3, mat: METAL) }
            let mx = fmod2(x, 8) - 4, my = fmod2(y, 6) - 3
            if abs(mx) < 1.6 && abs(my) < 1.0 && h < 2.2 { return Hit(phase: 6, mat: h > 1.8 ? FACADE3 : METAL) }   // machines
            if h >= 6.5 && h < 6.7 && abs(mx) < 0.2 { return Hit(phase: 6, mat: LIGHTB) }
            return nil
        case 3:     // warehouse: metal shed with a curved roof, crates outside
            let bx = hx - 2, by = hy - 8
            if ay > by && y > 0 && h >= 0 {                                              // yard with crates at the back
                let gx = floor(x / 2.5), gy = floor(y / 2.5)
                let stack = Int(hashF(Int(gx), Int(gy), L.seed, seed) * 4)
                let cx = fmod2(x, 2.5), cy = fmod2(y, 2.5)
                if ax < bx && ay < hy - 1 && cx > 0.3 && cy > 0.3 && h < Float(stack) * 1.1 && fmod2(h, 1.1) < 1.0 { return Hit(phase: 6, mat: WOOD) }
                return nil
            }
            if ax > bx || ay > by || h < 0.2 { return nil }
            let roofTop = 7 + (bx * bx - x * x) / bx * 0.3
            if h >= roofTop { return nil }
            if h > roofTop - max(0.35, minT) { return Hit(phase: 4, mat: METAL) }
            if ax > bx - max(0.35, minT) || ay > by - max(0.35, minT) {
                let onX = (bx - ax) < (by - ay)
                if !onX && y < 0 && fmod2(x, 8) > 1.5 && fmod2(x, 8) < 6.5 && h < 5.5 { return Hit(phase: 4, mat: FACADES[Int(L.seed) % 4]) }
                return Hit(phase: 4, mat: METAL)
            }
            if far { return nil }
            let rx = fmod2(x, 5)
            if rx < 1.2 && ax < bx - 2 && ay < by - 2 && fmod2(h, 1.8) < 0.12 && h < 5.4 { return Hit(phase: 6, mat: METAL) }   // racks
            if rx < 1.2 && ax < bx - 2 && ay < by - 2 && h < 5.4 && fmod2(y, 2) < 1.6 && fmod2(h, 1.8) > 0.12 && fmod2(h, 1.8) < 1.2 { return Hit(phase: 6, mat: WOOD) }
            return nil
        case 4:     // power plant: cooling tower, turbine hall, chimney
            let tx = x + hx * 0.4, ty = y
            let td = sqrt(tx * tx + ty * ty)
            if h >= 0 && h < 32 {
                let rr = 8.5 * sqrt(1 + (h - 21) * (h - 21) / 256)
                if abs(td - rr) < max(0.25, minT * 0.5) { return Hit(phase: 4, mat: CONCRETE) }
                if td < rr { return nil }
            }
            let hx2 = x - hx * 0.45
            if abs(hx2) < 7 && ay < hy - 4 && h >= 0.2 && h < 10 {
                if abs(hx2) > 7 - max(0.35, minT) || ay > hy - 4 - max(0.35, minT) || h > 10 - max(0.35, minT) {
                    return Hit(phase: 4, mat: h > 6.5 && h < 8.5 ? GLASS : METAL)
                }
                if !far && abs(fmod2(y, 6) - 3) < 1.4 && abs(hx2) < 3 && h < 3 { return Hit(phase: 6, mat: FACADE2) }   // turbines
                return nil
            }
            let cx = x - hx * 0.45, cy = y - (hy - 2.5)
            if cx * cx + cy * cy < 1.3 * 1.3 && h >= 0 && h < 30 { return Hit(phase: 4, mat: h > 27 && h < 28.5 ? FACADE3 : METAL) }
            if cx * cx + cy * cy < 0.5 * 0.5 && h >= 30 && h < 30.5 { return Hit(phase: 6, mat: LIGHTB) }
            return nil
        case 5:     // greenhouse: glass barrel vault over planting beds
            let bx = hx - 2, by = hy - 2
            if ax > bx || ay > by { return nil }
            let Rg = bx
            let d = sqrt(x * x + h * h)
            if h < 0 { return nil }
            if abs(d - Rg) < max(0.12, minT * 0.5) || (ay > by - max(0.15, minT) && d < Rg) {
                if !far && fmod2(y, 4) < 0.25 { return Hit(phase: 3, mat: METAL) }
                return Hit(phase: 4, mat: GLASS)
            }
            if far || d > Rg { return nil }
            if fmod2(x, 3) < 1.6 && ax < bx - 1.5 && ay < by - 1 {
                if h < 0.4 { return Hit(phase: 5, mat: WOOD) }
                if h < 1.0 { return Hit(phase: 6, mat: PLANTB) }
            }
            return nil
        case 6:     // sports ground: pitch, lines, goals, stands, floodlights
            let fx = hx - 8, fy = hy - 3
            if ax > hx - 6 && x > 0 && ay < hy - 2 && h >= 0 {                          // stands
                let step = floor((x - (hx - 6)) / 0.9)
                if h < step * 0.55 + 0.55 { return Hit(phase: 4, mat: Int(step) % 2 == 0 ? CONCRETE : FACADES[Int(L.seed) % 4]) }
                return nil
            }
            if ground {
                if !far && ax < fx + 0.1 && ay < fy + 0.1 && h >= 0.15 {
                    let line = abs(ax - fx) < 0.1 || abs(ay - fy) < 0.1 || abs(y) < 0.08 || abs(sqrt(x * x + y * y) - 6) < 0.1
                    if line { return Hit(phase: 6, mat: PAINT) }
                }
                return Hit(phase: 2, mat: GRASSB)
            }
            if h < 0 { return nil }
            if ay > fy - 0.1 && ay < fy + 0.1 && ax < 3.7 && h < 2.5 {                   // goals
                if abs(ax - 3.6) < 0.1 || h > 2.4 { return Hit(phase: 4, mat: METAL) }
            }
            let lx = ax - (hx - 1.5), ly = ay - (hy - 1.5)
            if lx * lx + ly * ly < max(0.3, minT * 0.5) * max(0.3, minT * 0.5) && h < 20 { return Hit(phase: 4, mat: METAL) }
            if abs(lx) < 1.2 && abs(ly) < 1.2 && h >= 20 && h < 21.5 { return Hit(phase: 6, mat: LIGHTB) }
            return nil
        default:    // robot yard: workshop shed, stacked parts, a gantry crane
            if h < 0 { return nil }
            let sx = x + hx * 0.4, sy = y - hy * 0.4
            if abs(sx) < 10 && abs(sy) < 6 && h < 6.5 {
                if h > 6.5 - max(0.3, minT) { return Hit(phase: 4, mat: METAL) }
                if abs(sx) > 10 - max(0.3, minT) || sy > 6 - max(0.3, minT) { return Hit(phase: 4, mat: FACADE1) }
                if !far && abs(fmod2(sx, 5) - 2.5) < 1 && abs(sy) < 2 && h < 1.6 { return Hit(phase: 6, mat: METAL) }
                return nil
            }
            if x > 0 && ay < hy - 3 {
                let gx = floor(x / 3), gy = floor(y / 3)
                let stack = Int(hashF(Int(gx), Int(gy), L.seed, seed) * 3)
                if fmod2(x, 3) > 0.4 && fmod2(y, 3) > 0.4 && h < Float(stack) * 1.3 && fmod2(h, 1.3) < 1.2 { return Hit(phase: 6, mat: stack == 2 ? FACADE3 : WOOD) }
            }
            let cy = y + hy * 0.5
            let leg = max(0.4, minT * 0.5)
            if (abs(abs(x) - (hx - 2)) < leg && abs(cy) < leg && h < 12) || (h >= 12 && h < 12 + max(0.8, minT) && abs(cy) < 0.6 && ax < hx - 2) {
                return Hit(phase: 4, mat: FACADE1)
            }
            return nil
        }
    }
}
