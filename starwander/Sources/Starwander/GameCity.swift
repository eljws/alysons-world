import AppKit
import SceneKit
import simd

/// A robot that flies to the work front and welds blocks in.
final class Drone {
    let node = SCNNode()
    let beam = SCNNode()
    var pos = V3.zero
    var target = V3.zero
    var phase: Float

    init(index: Int) {
        phase = Float(index) * 0.73
        let body = SCNSphere(radius: 0.22); body.segmentCount = 16
        body.materials = [pbr(V3(0.85, 0.86, 0.9), rough: 0.25, metal: 0.7)]
        node.addChildNode(SCNNode(geometry: body))
        let eye = SCNSphere(radius: 0.09)
        eye.materials = [pbr(V3(0.3, 0.9, 1), emit: V3(0.3, 0.9, 1), emitI: 3)]
        let en = SCNNode(geometry: eye); en.simdPosition = V3(0, 0, -0.18); node.addChildNode(en)
        let rotorM = pbr(V3(0.15, 0.16, 0.2), rough: 0.4, metal: 0.5)
        for k in 0..<4 {
            let a = Float(k) / 4 * 2 * .pi + .pi / 4
            let arm = SCNBox(width: 0.5, height: 0.04, length: 0.05, chamferRadius: 0.01); arm.materials = [rotorM]
            let an = SCNNode(geometry: arm); an.simdEulerAngles = V3(0, a, 0); node.addChildNode(an)
            let rot = SCNCylinder(radius: 0.13, height: 0.02); rot.materials = [pbr(V3(0.9, 0.5, 0.1), emit: V3(1, 0.5, 0.1), emitI: 0.5)]
            let rn = SCNNode(geometry: rot); rn.simdPosition = V3(cos(a) * 0.3, 0.04, sin(a) * 0.3); node.addChildNode(rn)
        }
        let bg = SCNCylinder(radius: 0.02, height: 1)
        let bm = SCNMaterial()
        bm.lightingModel = .constant
        bm.diffuse.contents = NSColor.black
        bm.emission.contents = NSColor(srgbRed: 0.4, green: 0.9, blue: 1, alpha: 1)
        bm.emission.intensity = 5
        bg.materials = [bm]
        beam.geometry = bg
        beam.castsShadow = false
        node.castsShadow = true
    }
}

/// A crawler that hauls blocks along the road between the quarry and the city.
func buildHauler() -> SCNNode {
    let n = SCNNode()
    let body = SCNBox(width: 1.1, height: 0.5, length: 1.6, chamferRadius: 0.1)
    body.materials = [pbr(V3(0.95, 0.72, 0.15), rough: 0.4, metal: 0.3)]
    let b = SCNNode(geometry: body); b.simdPosition = V3(0, 0.55, 0); n.addChildNode(b)
    let load = SCNBox(width: 0.8, height: 0.45, length: 0.9, chamferRadius: 0.02)
    load.materials = [pbr(V3(0.55, 0.5, 0.45), rough: 0.9)]
    let l = SCNNode(geometry: load); l.name = "load"; l.simdPosition = V3(0, 1.0, 0.2); n.addChildNode(l)
    let tread = SCNBox(width: 0.25, height: 0.35, length: 1.8, chamferRadius: 0.1)
    tread.materials = [pbr(V3(0.1, 0.1, 0.11), rough: 0.8)]
    for sx: Float in [-0.6, 0.6] { let t = SCNNode(geometry: tread); t.simdPosition = V3(sx, 0.2, 0); n.addChildNode(t) }
    let lamp = SCNSphere(radius: 0.08); lamp.materials = [pbr(V3(1, 0.9, 0.6), emit: V3(1, 0.9, 0.6), emitI: 3)]
    let ln = SCNNode(geometry: lamp); ln.simdPosition = V3(0, 0.7, -0.82); n.addChildNode(ln)
    n.castsShadow = true
    return n
}

extension Game {
    func cityURL(_ p: PlanetObj) -> URL { SaveDir.system(sys.spec.index).appendingPathComponent("\(p.spec.seed).city") }

    struct CitySave: Codable { var plan: CityPlan.Record; var savedAt: Double }

    /// Load the cities of this star system (in the background) and fast-forward the robots' work.
    func loadCities() {
        for p in planets {
            guard let d = try? Data(contentsOf: cityURL(p)), let cs = try? JSONDecoder().decode(CitySave.self, from: d) else { continue }
            let bs = Float(settings.blockSize)
            let now = gameTime
            let rate = Double(settings.robotCount) * settings.robotRate
            DispatchQueue.global(qos: .userInitiated).async {
                let r = cs.plan
                let plan = CityPlan(center: V3(r.center[0], r.center[1], r.center[2]), radius: r.radius, seed: r.seed, created: r.created, done: r.done, planet: p, bs: bs)
                plan.done = r.done + Int(max(0, now - cs.savedAt) * rate)    // lazy time: the robots kept working
                self.runOnRender { self.attachCity(plan, to: p) }
            }
        }
    }

    func attachCity(_ plan: CityPlan, to p: PlanetObj) {
        if let f = env["SW_CITYDONE"], let fr = Double(f) { plan.done = Int(fr * Double(plan.total)) }
        print("city plan: \(plan.total) jobs, phases: \(plan.phases.map { "\($0.name)=\($0.end - $0.start)" }.joined(separator: " ")) done=\(plan.done)")
        if env["SW_CITYVIEW"] != nil {
            let back = simd_normalize((pPos - p.center) - plan.center)
            mode = .fly
            ship.legs.isHidden = true
            let dist = Float(env["SW_CITYVIEW"] ?? "1") ?? 1
            sPos = p.center + plan.center + plan.up * (12 + 14 * dist) + back * (plan.radius + 10 + 18 * dist)
            if env["SW_TOP"] != nil {
                let c = p.center + plan.center
                freeCam = (c + plan.up * 70 + plan.east * 8 - plan.north * 30, c + plan.east * 10, plan.up)
            }
            sQ = lookQuat(forward: (p.center + plan.center + plan.up * 3 + plan.east * 14) - sPos, up: env["SW_TOP"] != nil ? plan.north : plan.up)
            camQ = sQ
            sSpeed = 0
            ship.node.isHidden = true
        }
        let v = voxelWorld(for: p)
        v.city = plan
        cities[ObjectIdentifier(p)] = plan
        cityClock[ObjectIdentifier(p)] = gameTime
        p.cityGround = plan.groundState()
        let d = simd_normalize(plan.center)
        p.noFlora = [(d, cos((plan.radius + 30) / p.R))]
        // plants and rocks inside the city area go away
        for (k, _) in p.wantedChunks(near: plan.center, radius: plan.radius + 40) {
            if let c = p.chunks[k] { c.decor?.removeFromParentNode(); c.minables.forEach { $0.removeFromParentNode() }; p.chunks[k] = nil }
        }
        if v === vox { remesh(plan.allChunks) }
        cityStructDirty.formUnion(plan.structureChunks)
        meshRebuild.insert(ObjectIdentifier(p))
        lastMeshRebuild = -100
    }

    /// Key B: robots come and build a snowflake city in front of you.
    func orderCity() {
        guard mode == .walk, let p = cur else { return }
        if let c = cities[ObjectIdentifier(p)] {
            hud.showCard("🏙️ SNOWFLAKE CITY", c.finished ? "Finished! Robots look after it now." : "The robots are already building here (\(Int(Double(c.done) / Double(max(1, c.total)) * 100))%).", time: 3)
            return
        }
        if cityPending { return }
        let R = Float(settings.cityRadius)
        let up = simd_normalize(pPos - p.center)
        var f = pFwd
        // keep the ship out of the building site
        var c = pPos + f * (R + 6)
        if simd_distance(c, sPos) < R + 8 { f = simd_normalize(simd_cross(up, f)); c = pPos + f * (R + 6) }
        let d = simd_normalize(c - p.center)
        let center = d * p.natR(d, p.edits.sampler())
        cityPending = true
        hud.showCard("🤖 ROBOTS ARE ON THEIR WAY", "They will build a snowflake city right in front of you:\nmining → infrastructure → logistics → frame → shell → interior → furnishing", time: 6)
        if settings.gameHoursPerRealMinute <= 0 || settings.worldTimePaused {
            hud.showCard("⏸️ WORLD TIME IS STOPPED", "Robots work in game time, so they are waiting.\nSet Game speed above 0 in the admin panel (Cmd+,); 1 = about 8 minutes for the whole city.", time: 8)
        } else if settings.gameHoursPerRealMinute > 20 {
            promptBig("Tip: game speed is very fast (\(Int(settings.gameHoursPerRealMinute)) h/min). Lower it in Cmd+, to watch.")
        }
        let bs = vox?.bs ?? Float(settings.blockSize)
        let t = gameTime
        let seed = UInt64(abs(Int64(center.x * 1000))) ^ p.spec.seed
        DispatchQueue.global(qos: .userInitiated).async {
            let plan = CityPlan(center: center, radius: R, seed: seed, created: t, done: 0, planet: p, bs: bs)
            self.runOnRender {
                self.cityPending = false
                self.attachCity(plan, to: p)
                self.saveCities()
                self.audio.play(.discover)
            }
        }
    }

    func cancelCity() {
        runOnRender {
            guard let p = self.cur, let c = self.cities[ObjectIdentifier(p)] else { return }
            let ch = c.allChunks
            self.cities[ObjectIdentifier(p)] = nil
            self.voxWorlds[p.spec.seed]?.city = nil
            p.cityGround = nil
            p.noFlora = []
            try? FileManager.default.removeItem(at: self.cityURL(p))
            self.remesh(ch)
            for (_, n) in self.cityNodes { n.removeFromParentNode() }
            self.cityNodes.removeAll()
            self.meshRebuild.insert(ObjectIdentifier(p))
            self.lastMeshRebuild = -100
            for d in self.drones { d.node.removeFromParentNode(); d.beam.removeFromParentNode() }
            self.drones.removeAll()
            for h in self.haulers { h.removeFromParentNode() }
            self.haulers.removeAll()
        }
    }

    func saveCities() {
        for p in planets {
            guard let c = cities[ObjectIdentifier(p)] else { continue }
            if let d = try? JSONEncoder().encode(CitySave(plan: c.record, savedAt: gameTime)) { try? d.write(to: cityURL(p), options: .atomic) }
        }
    }

    // MARK: Every frame

    func updateCity(_ dt: Float) {
        // robots follow the game clock, so time jumps and time away count exactly like watching
        let rate = Double(settings.robotCount) * settings.robotRate
        for p in planets {
            guard let c = cities[ObjectIdentifier(p)], !c.finished else { continue }
            let id = ObjectIdentifier(p)
            let last = cityClock[id] ?? gameTime
            cityClock[id] = gameTime
            var acc = cityAcc[id] ?? 0
            acc += rate * max(0, gameTime - last)
            let add = Int(acc)
            acc -= Double(add)
            cityAcc[ObjectIdentifier(p)] = acc
            guard add > 0 else { continue }
            let a = c.done
            let oldPhase = c.phaseIndex(a)
            c.done = a + add
            let newPhase = c.phaseIndex(c.done)
            if a < c.virtualJobs || c.done <= c.virtualJobs + 1 { p.cityGround = c.groundState() }
            if p === cur {
                pendingCityRange = (min(pendingCityRange?.0 ?? a, a), c.done)
                if newPhase != oldPhase || c.finished {
                    let ph = c.phases[min(newPhase, c.phases.count - 1)]
                    hud.showCard(c.finished ? "🏙️ SNOWFLAKE CITY FINISHED!" : "\(ph.emoji) PHASE \(newPhase + 1) OF 7: \(ph.name.uppercased())",
                                 c.finished ? "\(c.total) blocks built, saved as just a few numbers." : "\(c.phases[oldPhase].name) is done.", time: 4)
                    audio.play(.crystal)
                    // the ground changed: the far planet follows
                    if oldPhase <= 1 { meshRebuild.insert(ObjectIdentifier(p)); lastMeshRebuild = -100 }
                }
            }
        }
        cityRemeshT -= dt
        if cityRemeshT <= 0, let (a, b) = pendingCityRange, let p = cur, let c = cities[ObjectIdentifier(p)] {
            cityRemeshT = 0.35
            pendingCityRange = nil
            // ground work: rebuild the reshaped ground now and then; buildings: rebuild the chunks that changed
            var ch = c.chunks(from: max(a, c.virtualJobs), to: b)
            if a < c.virtualJobs && time - lastGroundRemesh > 1.5 {
                lastGroundRemesh = time
                ch.formUnion(c.groundChunks)
                meshRebuild.insert(ObjectIdentifier(p))
            } else if a < c.virtualJobs {
                pendingCityRange = (a, b)       // try again shortly
            }
            remesh(ch)
            if b > c.virtualJobs { cityStructDirty.formUnion(c.chunks(from: max(a, c.virtualJobs), to: b)) }
        }
        updateCityMeshes()
        updateRobots(dt)
    }

    /// Building meshes for the parts of the city outside the real-block area.
    func updateCityMeshes() {
        guard let p = cur, let c = cities[ObjectIdentifier(p)], let v = voxWorlds[p.spec.seed] else {
            if !cityNodes.isEmpty { for (_, n) in cityNodes { n.removeFromParentNode() }; cityNodes.removeAll() }
            return
        }
        if simd_distance(focusPos(), p.center + c.center) > 1500 { return }
        var started = 0
        for k in cityStructDirty where started < 6 {
            cityStructDirty.remove(k)
            started += 1
            buildQ.async {
                let m = v.structureMesh(k)
                let g = v.geometry(m)
                self.runOnRender {
                    if let g = g {
                        let n = self.cityNodes[k] ?? {
                            let nn = SCNNode()
                            nn.simdPosition = V3(Float(k.x), Float(k.y), Float(k.z)) * v.chunkM
                            nn.castsShadow = true
                            p.node.addChildNode(nn)
                            self.cityNodes[k] = nn
                            return nn
                        }()
                        n.geometry = g
                    } else if let n = self.cityNodes[k] { n.removeFromParentNode(); self.cityNodes[k] = nil }
                }
            }
        }
        // hide them where the real blocks already show the city
        let N = Int32(detailN)
        for (k, n) in cityNodes {
            if let cc = cutCenter, vox === v { n.isHidden = !outside(k, cc, N) } else { n.isHidden = false }
        }
    }

    func updateRobots(_ dt: Float) {
        guard let p = cur, let c = cities[ObjectIdentifier(p)], simd_distance(focusPos(), p.center + c.center) < 400 else {
            if !drones.isEmpty { for d in drones { d.node.removeFromParentNode(); d.beam.removeFromParentNode() }; drones.removeAll() }
            if !haulers.isEmpty { for h in haulers { h.removeFromParentNode() }; haulers.removeAll() }
            return
        }
        let want = min(settings.robotCount, 40)
        while drones.count < want {
            let d = Drone(index: drones.count)
            d.pos = p.center + c.depot + c.up * 3
            scene.rootNode.addChildNode(d.node)
            scene.rootNode.addChildNode(d.beam)
            drones.append(d)
        }
        while drones.count > want { let d = drones.removeLast(); d.node.removeFromParentNode(); d.beam.removeFromParentNode() }
        let n = c.done
        let spread = max(1, Int(Double(settings.robotCount) * settings.robotRate * 2))
        for (i, d) in drones.enumerated() {
            d.phase += dt
            var working = false
            if !c.finished {
                let g = min(c.total - 1, n + i * spread / max(1, drones.count) + Int(d.phase * 3) % max(1, spread / max(1, drones.count)))
                let cell = p.center + c.cellCenter(g)
                d.target = cell + c.up * (1.4 + 0.3 * sin(d.phase * 2)) + c.east * (0.6 * cos(d.phase + Float(i)))
                working = simd_distance(d.pos, d.target) < 3
                d.beam.isHidden = !working
                if working {
                    let v = cell - d.pos
                    let len = simd_length(v)
                    d.beam.simdWorldPosition = d.pos + v * 0.5
                    d.beam.simdWorldOrientation = upQuat(v / max(len, 0.001))
                    d.beam.simdScale = V3(1, len, 1)
                }
            } else {
                // finished: patrol in slow circles over the city
                let a = d.phase * 0.2 + Float(i) / Float(max(1, drones.count)) * 2 * .pi
                d.target = p.center + c.center + c.up * (c.padTop + 14 + Float(i % 3) * 2) + c.east * cos(a) * c.radius * 0.8 + c.north * sin(a) * c.radius * 0.8
                d.beam.isHidden = true
            }
            d.pos += (d.target - d.pos) * min(1, dt * 2.2)
            d.node.simdWorldPosition = d.pos
            let fw = d.target - d.pos
            d.node.simdWorldOrientation = lookQuat(forward: simd_length(fw) > 0.01 ? fw : c.east, up: c.up)
        }
        // haulers drive along the road once logistics is built
        let logistics = c.phases.count > 2 && n >= c.phases[2].end
        if logistics && !c.finished && c.road.count >= 2 {
            while haulers.count < 4 { let h = buildHauler(); scene.rootNode.addChildNode(h); haulers.append(h) }
            for (i, h) in haulers.enumerated() {
                let L = Float(c.road.count - 1)
                let t = (time * 0.04 + Float(i) / 4).truncatingRemainder(dividingBy: 2)
                let s = (t < 1 ? t : 2 - t) * L
                let k = min(Int(s), c.road.count - 2)
                let f = s - Float(k)
                let a = c.road[k], b = c.road[k + 1]
                var pos = p.center + a + (b - a) * f
                let dd = simd_normalize(pos - p.center)
                pos = p.center + dd * (p.surfR(dd) + 0.05)
                h.simdWorldPosition = pos
                let dir = (t < 1 ? 1 : -1) * simd_normalize(b - a)
                h.simdWorldOrientation = lookQuat(forward: dir, up: dd)
                h.childNode(withName: "load", recursively: false)?.isHidden = t >= 1
            }
        } else if !haulers.isEmpty {
            for h in haulers { h.removeFromParentNode() }
            haulers.removeAll()
        }
    }

    func cityPanelText() -> String? {
        guard let p = cur, let c = cities[ObjectIdentifier(p)], simd_distance(focusPos(), p.center + c.center) < 600 else { return nil }
        let n = c.done
        var s = "🏙️ SNOWFLAKE CITY · \(settings.robotCount) robots\n"
        for (i, ph) in c.phases.enumerated() {
            let size = max(1, ph.end - ph.start)
            let pct = Int(Double(min(max(0, n - ph.start), size)) / Double(size) * 100)
            let mark = n >= ph.end ? "✅" : (n >= ph.start ? "▶️" : "⬜️")
            s += "\(mark) \(i + 1). \(ph.emoji) \(ph.name)\(n >= ph.start && n < ph.end ? "  \(pct)%" : "")\n"
        }
        s += "\(n.formatted()) / \(c.total.formatted()) blocks\nSaved as: blueprint + 1 counter"
        return s
    }
}
