import SceneKit
import simd

struct Species {
    var name: String
    var index: Int
    var key: String
    var body: V3
    var accent: V3
    var size: Float
    var legs: Int
    var legLen: Float
    var neck: Float
    var head: Float
    var eyes: Int
    var horns: Bool
    var antennae: Bool
    var tail: Bool
    var ears: Bool
    var hover: Bool
    var spots: Bool
    var stretch: Float
    var speed: Float
    var diet: String
    var temper: String
    var shy: Bool

    /// Height of the body centre above the ground.
    var bodyY: Float { hover ? 1.4 * size + 0.6 : (legLen + 0.32) * size }
}

func makeSpecies(seed: UInt64, planet: PlanetSpec, index: Int) -> Species {
    var r = RNG(seed: seed)
    let name = r.pick(CREATURE_ADJ) + " " + makeName(&r, 1, 2) + r.pick(CREATURE_END)
    var hue = planet.hue + r.range(-0.35, 0.35)
    if r.chance(0.3) { hue = r.float() }
    let legsOpts = [0, 2, 4, 4, 4, 6]
    var legs = r.pick(legsOpts)
    let hover = legs == 0
    if planet.biome == .barren { legs = 4 }
    let size = index == 0 ? r.range(0.6, 1.2) : (index == 1 ? r.range(1.0, 2.0) : r.range(1.8, 3.6))
    let temper = r.pick(TEMPERS)
    return Species(name: name, index: index, key: "\(planet.seed)-\(index)",
                   body: hsv(hue, r.range(0.35, 0.75), r.range(0.55, 0.95)),
                   accent: hsv(hue + r.range(0.3, 0.6), r.range(0.5, 0.8), r.range(0.7, 1.0)),
                   size: size, legs: hover ? 0 : legs, legLen: r.range(0.35, 1.0), neck: r.range(0, 0.6),
                   head: r.range(0.45, 0.8), eyes: r.pick([1, 2, 2, 2, 3]), horns: r.chance(0.35), antennae: r.chance(0.35),
                   tail: r.chance(0.6), ears: r.chance(0.5), hover: hover, spots: r.chance(0.5), stretch: r.range(0.9, 1.6),
                   speed: r.range(1.5, 4.0) * (0.6 + size * 0.3), diet: r.pick(DIETS), temper: temper, shy: temper == "Shy")
}

/// Builds a cute creature facing -z, standing on y = 0.
func buildCreature(_ s: Species) -> SCNNode {
    let root = SCNNode()
    let sz = s.size
    let bm = pbr(s.body, rough: 0.6)
    let am = pbr(s.accent, rough: 0.5)
    let white = pbr(V3(1, 1, 1), rough: 0.25, emit: V3(1, 1, 1), emitI: 0.15)
    let black = pbr(V3(0.02, 0.02, 0.03), rough: 0.08)
    let glow = pbr(s.accent, rough: 0.3, emit: s.accent, emitI: 2.0)

    let torso = SCNNode()
    torso.name = "torso"
    torso.simdPosition = V3(0, s.bodyY, 0)
    root.addChildNode(torso)

    let bg = SCNSphere(radius: 0.5); bg.segmentCount = 20; bg.materials = [bm]
    let body = SCNNode(geometry: bg)
    body.simdScale = V3(0.9, 0.8, s.stretch) * sz
    torso.addChildNode(body)

    if s.spots {
        let spg = SCNSphere(radius: 0.08); spg.segmentCount = 8; spg.materials = [am]
        var r = RNG(seed: UInt64(s.index) &* 977 &+ UInt64(s.size * 1000))
        for _ in 0..<6 {
            let a = r.range(-1.2, 1.2), z = r.range(-0.6, 0.6)
            let p = V3(sin(a) * 0.42, cos(a) * 0.36, z * 0.5 * s.stretch) * sz
            let sp = SCNNode(geometry: spg); sp.simdPosition = p; sp.simdScale = V3(repeating: sz)
            torso.addChildNode(sp)
        }
    }

    // head
    let hr = s.head * sz * 0.5
    let head = SCNNode()
    head.name = "head"
    head.simdPosition = V3(0, 0.22 * sz + s.neck * sz, -0.45 * sz * s.stretch - hr * 0.5)
    torso.addChildNode(head)
    if s.neck > 0.15 {
        let ng = SCNCylinder(radius: CGFloat(0.13 * sz), height: CGFloat(s.neck * sz + 0.3 * sz)); ng.materials = [bm]
        let nn = SCNNode(geometry: ng)
        nn.simdPosition = V3(0, 0.15 * sz + s.neck * sz * 0.5, -0.38 * sz * s.stretch)
        nn.simdEulerAngles = V3(-0.3, 0, 0)
        torso.addChildNode(nn)
    }
    let hg = SCNSphere(radius: CGFloat(hr)); hg.segmentCount = 18; hg.materials = [bm]
    head.addChildNode(SCNNode(geometry: hg))
    let er = hr * (s.eyes == 1 ? 0.45 : 0.32)
    var eyePos: [V3] = []
    switch s.eyes {
    case 1: eyePos = [V3(0, hr * 0.25, -hr * 0.8)]
    case 3: eyePos = [V3(-hr * 0.45, hr * 0.15, -hr * 0.8), V3(hr * 0.45, hr * 0.15, -hr * 0.8), V3(0, hr * 0.62, -hr * 0.68)]
    default: eyePos = [V3(-hr * 0.42, hr * 0.25, -hr * 0.8), V3(hr * 0.42, hr * 0.25, -hr * 0.8)]
    }
    let eg = SCNSphere(radius: CGFloat(er)); eg.segmentCount = 12; eg.materials = [white]
    let pg = SCNSphere(radius: CGFloat(er * 0.55)); pg.segmentCount = 10; pg.materials = [black]
    for p in eyePos {
        let e = SCNNode(geometry: eg); e.simdPosition = p
        let pu = SCNNode(geometry: pg); pu.simdPosition = V3(0, er * 0.05, -er * 0.62)
        e.addChildNode(pu)
        head.addChildNode(e)
    }
    // little smile-ish snout
    let sg = SCNSphere(radius: CGFloat(hr * 0.3)); sg.segmentCount = 10; sg.materials = [am]
    let snout = SCNNode(geometry: sg); snout.simdPosition = V3(0, -hr * 0.3, -hr * 0.85); snout.simdScale = V3(1.2, 0.7, 0.8)
    head.addChildNode(snout)
    if s.horns {
        let cg = SCNCone(topRadius: 0, bottomRadius: CGFloat(hr * 0.22), height: CGFloat(hr * 1.0)); cg.materials = [am]
        for sx: Float in [-1, 1] {
            let h = SCNNode(geometry: cg); h.simdPosition = V3(sx * hr * 0.5, hr * 0.85, 0); h.simdEulerAngles = V3(0, 0, -sx * 0.4)
            head.addChildNode(h)
        }
    }
    if s.antennae {
        let ag = SCNCylinder(radius: CGFloat(hr * 0.05), height: CGFloat(hr * 1.2)); ag.materials = [black]
        let bgm = SCNSphere(radius: CGFloat(hr * 0.16)); bgm.materials = [glow]
        for sx: Float in [-1, 1] {
            let a = SCNNode(geometry: ag); a.simdPosition = V3(sx * hr * 0.35, hr * 1.3, 0); a.simdEulerAngles = V3(0, 0, -sx * 0.3)
            let b = SCNNode(geometry: bgm); b.simdPosition = V3(0, hr * 0.6, 0); a.addChildNode(b)
            head.addChildNode(a)
        }
    }
    if s.ears {
        let eag = SCNSphere(radius: CGFloat(hr * 0.5)); eag.segmentCount = 10; eag.materials = [am]
        for sx: Float in [-1, 1] {
            let e = SCNNode(geometry: eag); e.simdPosition = V3(sx * hr * 0.75, hr * 0.75, hr * 0.1)
            e.simdScale = V3(0.35, 1.0, 0.18); e.simdEulerAngles = V3(0, 0, -sx * 0.5)
            head.addChildNode(e)
        }
    }
    if s.tail {
        let tg = SCNCapsule(capRadius: CGFloat(0.1 * sz), height: CGFloat(0.9 * sz)); tg.materials = [am]
        let t = SCNNode(geometry: tg)
        t.name = "tail"
        t.simdPosition = V3(0, 0.15 * sz, 0.5 * sz * s.stretch + 0.25 * sz)
        t.simdEulerAngles = V3(0.9, 0, 0)
        torso.addChildNode(t)
    }
    if s.hover {
        let rg = SCNTorus(ringRadius: CGFloat(0.4 * sz), pipeRadius: CGFloat(0.06 * sz)); rg.materials = [glow]
        let rn = SCNNode(geometry: rg); rn.simdPosition = V3(0, -0.5 * sz, 0)
        torso.addChildNode(rn)
    } else {
        let legLen = s.bodyY - 0.2 * sz
        let lg = SCNCapsule(capRadius: CGFloat(0.11 * sz), height: CGFloat(legLen + 0.11 * sz)); lg.materials = [bm]
        let fg = SCNSphere(radius: CGFloat(0.15 * sz)); fg.materials = [am]
        let pairs = max(1, s.legs / 2)
        for k in 0..<pairs {
            let z: Float = pairs == 1 ? 0 : ((Float(k) + 0.5) / Float(pairs) - 0.5) * 0.75 * sz * s.stretch
            for sx: Float in [-1, 1] {
                let pivot = SCNNode()
                pivot.name = "leg"
                pivot.simdPosition = V3(sx * 0.3 * sz, -0.2 * sz, z)
                let leg = SCNNode(geometry: lg); leg.simdPosition = V3(0, -legLen * 0.5, 0)
                let foot = SCNNode(geometry: fg); foot.simdPosition = V3(0, -legLen, -0.05 * sz); foot.simdScale = V3(1, 0.6, 1.3)
                pivot.addChildNode(leg); pivot.addChildNode(foot)
                torso.addChildNode(pivot)
            }
        }
    }
    root.castsShadow = true
    return root
}

final class Creature {
    let node: SCNNode
    let sp: Species
    let planet: PlanetObj
    var legs: [SCNNode] = []
    var torso: SCNNode?
    var tail: SCNNode?
    var local: V3
    var fwd: V3
    var target: V3?
    var timer: Float = 0
    var phase: Float = 0
    var hop: Float = 0
    var hopV: Float = 0

    init(planet: PlanetObj, species i: Int, local: V3, r: inout RNG) {
        self.planet = planet
        sp = planet.species[i]
        node = planet.critProtos[i].clone()
        node.name = "crit|\(i)"
        setCategory(node, CAT_CRIT)
        self.local = local
        let up = simd_normalize(local)
        var t = simd_cross(up, r.dir())
        if simd_length(t) < 0.01 { t = simd_cross(up, V3(1, 0, 0)) }
        fwd = simd_normalize(t)
        torso = node.childNode(withName: "torso", recursively: true)
        tail = node.childNode(withName: "tail", recursively: true)
        node.enumerateChildNodes { n, _ in if n.name == "leg" { self.legs.append(n) } }
        timer = r.range(0, 3)
        place()
    }

    func place() {
        let up = simd_normalize(local)
        node.simdWorldPosition = planet.center + local
        node.simdWorldOrientation = lookQuat(forward: fwd, up: up)
    }

    func update(_ dt: Float, player: V3?, r: inout RNG, time: Float) {
        let up = simd_normalize(local)
        timer -= dt
        var moving = false
        var speed = sp.speed
        if let pl = player {
            let toP = pl - local
            let dist = simd_length(toP)
            if dist < 9 {
                let flat = toP - up * simd_dot(toP, up)
                if simd_length(flat) > 0.01 {
                    if sp.shy {
                        target = local - simd_normalize(flat) * 15
                        speed *= 2
                        timer = 2
                    } else {
                        fwd = simd_normalize(simd_normalize(fwd) * 0.9 + simd_normalize(flat) * 0.1)
                        target = nil
                        if hop <= 0 && r.chance(dt * 1.2) { hopV = 4.5 }
                    }
                }
            }
        }
        if timer <= 0 {
            timer = r.range(2, 6)
            if r.chance(0.6) {
                let t = simd_normalize(simd_cross(up, r.dir()))
                target = local + t * r.range(6, 25)
            } else {
                target = nil
            }
        }
        if let tg = target {
            var dir = tg - local
            dir -= up * simd_dot(dir, up)
            if simd_length(dir) < 1 {
                target = nil
            } else {
                dir = simd_normalize(dir)
                fwd = simd_normalize(fwd + (dir - fwd) * min(1, dt * 3))
                var next = local + fwd * speed * dt
                let nd = simd_normalize(next)
                if !sp.hover && planet.hasSea && planet.surfR(nd) < planet.seaR + 0.3 {
                    target = nil
                    fwd = -fwd
                } else {
                    next = nd * planet.surfR(nd)
                    local = next
                    moving = true
                }
            }
        }
        let nd = simd_normalize(local)
        var ground = planet.surfR(nd)
        if sp.hover && planet.hasSea { ground = max(ground, planet.seaR) }
        // hopping
        if hopV != 0 || hop > 0 {
            hop += hopV * dt
            hopV -= 14 * dt
            if hop <= 0 { hop = 0; hopV = 0 }
        }
        local = nd * ground
        fwd = simd_normalize(fwd - nd * simd_dot(fwd, nd))
        node.simdWorldPosition = planet.center + nd * (ground + hop)
        node.simdWorldOrientation = lookQuat(forward: fwd, up: nd)
        phase += dt * (moving ? speed * 3.2 / max(0.5, sp.size) : 0)
        for (k, l) in legs.enumerated() {
            let s: Float = (k % 2 == 0) == ((k / 2) % 2 == 0) ? 1 : -1
            l.simdEulerAngles = V3(moving ? sin(phase) * 0.6 * s : 0, 0, 0)
        }
        if let t = torso {
            let bob = moving ? abs(sin(phase)) * 0.06 * sp.size : sin(time * 2 + Float(sp.index)) * 0.02 * sp.size
            let hov: Float = sp.hover ? sin(time * 1.7 + Float(sp.index)) * 0.25 : 0
            t.simdPosition = V3(0, sp.bodyY + bob + hov, 0)
        }
        tail?.simdEulerAngles = V3(0.9, sin(time * 5 + Float(sp.index)) * 0.4, 0)
    }
}
