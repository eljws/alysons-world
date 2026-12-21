import SceneKit
import simd

/// The player's starship. Nose points along -z; its landing feet sit 1.7 below the origin.
final class Ship {
    let node = SCNNode()
    var legs = SCNNode()
    var exhaust: [SCNParticleSystem] = []
    var glowMat: SCNMaterial
    var mats: [SCNMaterial] = []
    static let legHeight: Float = 1.7

    init(seed: UInt64) {
        var r = RNG(seed: seed)
        let hullC = V3(0.86, 0.87, 0.9)
        let accent = hsv(r.range(0, 1), 0.75, 0.85)
        let hull = pbr(hullC, rough: 0.28, metal: 0.55)
        let dark = pbr(V3(0.12, 0.13, 0.15), rough: 0.4, metal: 0.7)
        let acc = pbr(accent, rough: 0.35, metal: 0.3)
        let glass = pbr(V3(0.05, 0.12, 0.2), rough: 0.05, metal: 0.9)
        glowMat = pbr(V3(0.5, 0.9, 1), rough: 0.3, emit: V3(0.45, 0.9, 1.0), emitI: 4)
        let red = pbr(V3(1, 0.1, 0.1), emit: V3(1, 0.1, 0.1), emitI: 3)
        let green = pbr(V3(0.1, 1, 0.2), emit: V3(0.1, 1, 0.2), emitI: 3)

        func add(_ g: SCNGeometry, _ m: SCNMaterial, _ p: V3, _ e: V3 = .zero, _ s: V3 = V3(1, 1, 1), to parent: SCNNode? = nil) -> SCNNode {
            g.materials = [m]
            let n = SCNNode(geometry: g)
            n.simdPosition = p; n.simdEulerAngles = e; n.simdScale = s
            (parent ?? node).addChildNode(n)
            return n
        }
        let body = SCNCapsule(capRadius: 1.0, height: 7.6); body.radialSegmentCount = 24
        _ = add(body, hull, V3(0, 0, 0), V3(.pi / 2, 0, 0), V3(1.15, 1, 0.78))
        let stripe = SCNCapsule(capRadius: 1.02, height: 3.0); stripe.radialSegmentCount = 24
        _ = add(stripe, acc, V3(0, 0.02, 0.9), V3(.pi / 2, 0, 0), V3(1.16, 1, 0.6))
        let canopy = SCNSphere(radius: 0.85); canopy.segmentCount = 24
        _ = add(canopy, glass, V3(0, 0.55, -1.5), .zero, V3(0.82, 0.62, 1.7))
        for sx: Float in [-1, 1] {
            let wing = SCNBox(width: 3.6, height: 0.18, length: 2.6, chamferRadius: 0.08)
            _ = add(wing, hull, V3(sx * 2.4, -0.15, 1.0), V3(0, sx * 0.28, sx * -0.08))
            let tip = SCNBox(width: 0.2, height: 1.2, length: 1.6, chamferRadius: 0.06)
            _ = add(tip, acc, V3(sx * 4.1, 0.3, 1.5), V3(-0.2, 0, 0))
            let light = SCNSphere(radius: 0.12)
            _ = add(light, sx < 0 ? red : green, V3(sx * 4.15, 0.95, 1.1))
            let eng = SCNCylinder(radius: 0.48, height: 2.0); eng.radialSegmentCount = 20
            _ = add(eng, dark, V3(sx * 1.0, -0.05, 3.2), V3(.pi / 2, 0, 0))
            let ring = SCNTube(innerRadius: 0.46, outerRadius: 0.56, height: 0.25); ring.radialSegmentCount = 20
            _ = add(ring, acc, V3(sx * 1.0, -0.05, 4.1), V3(.pi / 2, 0, 0))
            let gl = SCNCylinder(radius: 0.4, height: 0.06); gl.radialSegmentCount = 20
            let g = add(gl, glowMat, V3(sx * 1.0, -0.05, 4.21), V3(.pi / 2, 0, 0))
            let ps = SCNParticleSystem()
            ps.particleImage = DetailTex.shared.glow
            ps.birthRate = 0
            ps.particleLifeSpan = 0.35
            ps.particleLifeSpanVariation = 0.1
            ps.particleVelocity = 14
            ps.particleVelocityVariation = 3
            ps.emittingDirection = SCNVector3(0, 1, 0)
            ps.spreadingAngle = 6
            ps.particleSize = 0.55
            ps.particleSizeVariation = 0.15
            ps.particleColor = NSColor(srgbRed: 0.45, green: 0.85, blue: 1.0, alpha: 1)
            ps.blendMode = .additive
            ps.isLightingEnabled = false
            ps.isAffectedByGravity = false
            let fade = CAKeyframeAnimation()
            fade.values = [1.0, 0.0]
            ps.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]
            g.addParticleSystem(ps)
            exhaust.append(ps)
        }
        let fin = SCNBox(width: 0.16, height: 1.5, length: 1.8, chamferRadius: 0.06)
        _ = add(fin, acc, V3(0, 1.0, 2.7), V3(-0.35, 0, 0))
        let nose = SCNSphere(radius: 0.18)
        _ = add(nose, glowMat, V3(0, 0.05, -4.75))

        legs = SCNNode()
        node.addChildNode(legs)
        for p in [V3(0, -0.6, -2.4), V3(-1.4, -0.6, 2.0), V3(1.4, -0.6, 2.0)] {
            let lg = SCNCylinder(radius: 0.09, height: 1.2)
            _ = add(lg, dark, p + V3(0, -0.5, 0), to: legs)
            let pad = SCNCylinder(radius: 0.38, height: 0.1)
            _ = add(pad, dark, p + V3(0, -1.08, 0), to: legs)
        }
        allMaterials(node, into: &mats)
        node.castsShadow = true
    }

    func setThrust(_ t: Float) {
        for p in exhaust {
            p.birthRate = CGFloat(t <= 0.01 ? 0 : 60 + t * 420)
            p.particleVelocity = CGFloat(8 + t * 30)
            p.particleSize = CGFloat(0.4 + t * 0.5)
        }
        glowMat.emission.intensity = CGFloat(1.5 + t * 5)
    }
}

/// A small mining tool held in front of the first-person camera.
func buildTool() -> (SCNNode, SCNNode) {
    let n = SCNNode()
    let body = pbr(V3(0.85, 0.85, 0.88), rough: 0.3, metal: 0.6)
    let acc = pbr(V3(1.0, 0.55, 0.1), rough: 0.4, metal: 0.2)
    let glow = pbr(V3(1, 0.6, 0.2), emit: V3(1, 0.55, 0.15), emitI: 3)
    let b = SCNBox(width: 0.09, height: 0.11, length: 0.42, chamferRadius: 0.03); b.materials = [body]
    n.addChildNode(SCNNode(geometry: b))
    let g = SCNBox(width: 0.07, height: 0.16, length: 0.08, chamferRadius: 0.02); g.materials = [acc]
    let gn = SCNNode(geometry: g); gn.simdPosition = V3(0, -0.1, 0.08); gn.simdEulerAngles = V3(0.3, 0, 0); n.addChildNode(gn)
    let barrel = SCNCylinder(radius: 0.025, height: 0.18); barrel.materials = [body]
    let bn = SCNNode(geometry: barrel); bn.simdPosition = V3(0, 0.01, -0.28); bn.simdEulerAngles = V3(.pi / 2, 0, 0); n.addChildNode(bn)
    let tip = SCNSphere(radius: 0.03); tip.materials = [glow]
    let tn = SCNNode(geometry: tip); tn.simdPosition = V3(0, 0.01, -0.38); n.addChildNode(tn)
    let ring = SCNTorus(ringRadius: 0.05, pipeRadius: 0.012); ring.materials = [glow]
    let rn = SCNNode(geometry: ring); rn.simdPosition = V3(0, 0.0, -0.05); rn.simdEulerAngles = V3(.pi / 2, 0, 0); n.addChildNode(rn)
    n.castsShadow = false
    return (n, tn)
}
