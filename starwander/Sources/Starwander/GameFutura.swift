import SceneKit
import simd

/// One futuristic building on screen.
final class FutNode {
    let shell: SCNNode
    let frame: SCNNode
    var copies: [SCNMaterial]? = nil      // own materials while it is being built (they carry its cut height)
    var frameCopies: [SCNMaterial]? = nil
    var state = -1                        // 0 not started, 1 being built, 2 finished
    init(shell: SCNNode, frame: SCNNode) { self.shell = shell; self.frame = frame }
}

extension Game {
    /// Position and turn of building b on the planet (y = up, z = towards its front).
    func futBasis(_ c: CityPlan, _ b: FBuild) -> (V3, simd_float3x3) {
        let p0 = c.fromPlan(b.c.x, b.c.y, 0)
        let y = simd_normalize(p0)
        let px = c.fromPlan(b.c.x + b.t.x, b.c.y + b.t.y, 0)
        var x = px - p0
        x = simd_normalize(x - y * simd_dot(x, y))
        let z = simd_cross(x, y)
        return (p0, simd_float3x3(columns: (x, y, z)))
    }

    /// Bends a building's mesh along the planet's curve (it is modelled flat).
    func futBend(_ k: MeshKit, _ c: CityPlan, _ b: FBuild, _ p0: V3, _ R: simd_float3x3) {
        let Rt = R.transpose
        let n2 = SIMD2(b.t.y, -b.t.x)
        let X = R.columns.0
        for i in 0..<k.count {
            let x = k.pos[i * 3], y = k.pos[i * 3 + 1], z = k.pos[i * 3 + 2]
            let q = b.c + b.t * x + n2 * z
            let w = c.fromPlan(q.x, q.y, y)
            let l = Rt * (w - p0)
            k.pos[i * 3] = l.x; k.pos[i * 3 + 1] = l.y; k.pos[i * 3 + 2] = l.z
            let yv = simd_normalize(w)
            let xv = simd_normalize(X - yv * simd_dot(X, yv))
            let zv = simd_cross(xv, yv)
            let nw = xv * k.nor[i * 3] + yv * k.nor[i * 3 + 1] + zv * k.nor[i * 3 + 2]
            let nl = Rt * nw
            k.nor[i * 3] = nl.x; k.nor[i * 3 + 1] = nl.y; k.nor[i * 3 + 2] = nl.z
        }
    }

    /// Points a geometry (and its simpler versions) at another set of the same materials.
    func remapMats(_ g: SCNGeometry, _ pool: [SCNMaterial]) {
        let swap = { (gg: SCNGeometry) in gg.materials = gg.materials.map { m in pool.first { $0.name == m.name } ?? m } }
        swap(g)
        for l in g.levelsOfDetail ?? [] { if let lg = l.geometry { swap(lg) } }
    }

    func clearFutura() {
        for (_, f) in futNodes { f.shell.removeFromParentNode(); f.frame.removeFromParentNode() }
        futNodes.removeAll()
        futQueue.removeAll()
        futPlan = nil
    }

    /// Makes the building meshes (a few at a time, in the background) and shows each building's progress.
    func updateFutura(_ dt: Float) {
        guard let p = cur, let c = cities[ObjectIdentifier(p)] else { if futPlan != nil { clearFutura() }; return }
        if futPlan !== c {
            clearFutura()
            futPlan = c
            let mats = FuturaMats.shared.base
            for m in mats where !p.mats.contains(where: { $0 === m }) { p.mats.append(m) }
            let f = focusPos() - p.center
            let (fu, fv, _) = c.toPlan(f)
            futQueue = c.futs.indices.sorted { simd_distance(c.futs[$0].c, SIMD2(fu, fv)) < simd_distance(c.futs[$1].c, SIMD2(fu, fv)) }
        }
        // make meshes
        while futBuilding < 3, !futQueue.isEmpty {
            let i = futQueue.removeFirst()
            futBuilding += 1
            let b = c.futs[i]
            buildQ.async {
                let (p0, R) = self.futBasis(c, b)
                let hi = c.futuraMesh(b, lod: 0), lo = c.futuraMesh(b, lod: 1), fr = c.futuraFrame(b)
                for k in [hi, lo, fr] { self.futBend(k, c, b, p0, R) }
                let mats = FuturaMats.shared.base
                let gHi = hi.geometry(mats), gLo = lo.geometry(mats), gFr = fr.geometry(mats)
                // your own model: a copy with its own materials (so its construction cut is its own)
                let model: SCNNode? = b.kind == .imported ? ModelLibrary.shared.instance(b.seed, fitting: SIMD2(b.w, b.d) + 0.01, maxHeight: b.h + 0.01) : nil
                model?.enumerateHierarchy { n, _ in
                    if let g = n.geometry?.copy() as? SCNGeometry { g.materials = g.materials.map { let c = $0.copy() as! SCNMaterial; c.name = "imp"; return c }; n.geometry = g }
                }
                if let g = gHi, let l = gLo, b.kind != .wall {
                    g.levelsOfDetail = [SCNLevelOfDetail(geometry: l, worldSpaceDistance: CGFloat(max(180, b.h * 2.5)))]
                }
                self.runOnRender {
                    self.futBuilding -= 1
                    guard self.futPlan === c else { return }
                    let shell = SCNNode(), frame = SCNNode()
                    shell.geometry = gHi; frame.geometry = gFr
                    if let m = model { shell.addChildNode(m) }
                    for n in [shell, frame] {
                        n.simdPosition = p0
                        n.simdOrientation = simd_quatf(R)
                        n.castsShadow = true
                        n.isHidden = true
                        p.node.addChildNode(n)
                    }
                    self.futNodes[i] = FutNode(shell: shell, frame: frame)
                }
            }
        }
        // show progress (a few times a second)
        futT -= dt
        if futT > 0 { return }
        futT = 0.2
        let n = c.done
        for (i, f) in futNodes {
            let b = c.futs[i]
            let st = c.futStage(i, n)
            let state = st.done ? 2 : (st.frame <= 0 ? 0 : 1)
            if state != f.state {
                f.state = state
                f.shell.isHidden = state == 0
                f.frame.isHidden = state != 1
                if state == 1 {
                    if f.copies == nil, let g = f.shell.geometry {
                        let cp = FuturaMats.shared.copies()
                        remapMats(g, cp)
                        f.copies = cp
                        p.mats += cp
                    }
                    if f.frameCopies == nil, let g = f.frame.geometry {
                        let cp = g.materials.map { $0.copy() as! SCNMaterial }
                        g.materials = cp
                        f.frameCopies = cp
                        p.mats += cp
                    }
                } else if b.kind == .imported && state == 2 {
                    f.shell.enumerateHierarchy { n, _ in n.geometry?.materials.forEach { $0.setValue(NSNumber(value: 1e6), forKey: "cutY") } }
                } else if let cp = f.copies {
                    // finished (or not started): back to the shared materials
                    let base = FuturaMats.shared.base
                    if let g = f.shell.geometry { remapMats(g, base) }
                    f.copies = nil
                    let fc = f.frameCopies ?? []
                    f.frameCopies = nil
                    p.mats.removeAll { m in cp.contains { $0 === m } || fc.contains { $0 === m } }
                }
            }
            if state == 1 {
                // the walls rise behind the frame; everything above the cut is not built yet
                let cutSkin = b.kind == .wall ? (st.skin < 1 ? Float(-1) : 1e6) : st.skin * (b.h + 3) + 0.01
                let cutFrame = b.kind == .wall ? Float(1e6) : st.frame * (b.h + 3)
                for m in f.copies ?? [] { m.setValue(NSNumber(value: cutSkin), forKey: "cutY") }
                if b.kind == .imported {
                    f.shell.enumerateHierarchy { n, _ in n.geometry?.materials.forEach { $0.setValue(NSNumber(value: cutSkin), forKey: "cutY") } }
                }
                for m in f.frameCopies ?? [] { m.setValue(NSNumber(value: cutFrame), forKey: "cutY") }
            }
        }
    }
}
