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

    /// Robots scale with the city's area, so any size finishes in a similar time.
    func robotsFor(_ c: CityPlan) -> Int { Int(Double(settings.robotCount) * Double(c.S * c.S)) }

    /// Load the cities of this star system (in the background); robots catch up on the time you were away.
    func loadCities() {
        for p in planets {
            guard let d = try? Data(contentsOf: cityURL(p)), let cs = try? JSONDecoder().decode(CitySave.self, from: d) else { continue }
            let bs = Float(settings.blockSize)
            DispatchQueue.global(qos: .userInitiated).async {
                let r = cs.plan
                let plan = CityPlan(center: V3(r.center[0], r.center[1], r.center[2]), radius: r.radius, seed: r.seed, created: r.created, done: r.done, planet: p, bs: bs, version: r.version ?? 1)
                self.runOnRender {
                    self.attachCity(plan, to: p)
                    self.cityClock[ObjectIdentifier(p)] = cs.savedAt          // lazy time: count the time away
                }
            }
        }
    }

    func attachCity(_ plan: CityPlan, to p: PlanetObj) {
        if let f = env["SW_CITYDONE"], let fr = Double(f) { plan.done = Int(fr * Double(plan.total)) }
        print("city plan: \(plan.total) jobs, phases: \(plan.phases.map { "\($0.name)=\($0.end - $0.start)" }.joined(separator: " ")) done=\(plan.done) far=\(plan.farKeys.count) lots=\(plan.lots.count) whole=\(plan.lots.filter { $0.whole }.count)")
        print("models: \(ModelLibrary.shared.models.map { "\($0.name) \($0.size)" }) errors: \(ModelLibrary.shared.errors) imported lots: \(plan.futs.filter { $0.kind == .imported }.count)")
        let v = voxelWorld(for: p)
        v.city = plan
        cities[ObjectIdentifier(p)] = plan
        cityClock[ObjectIdentifier(p)] = gameTime
        p.cityGround = plan.groundState()
        p.noFlora = [(simd_normalize(plan.center), cos(min(3.0, (plan.radius + 30 * plan.S) / p.R)))]
        for (k, _) in p.wantedChunks(near: plan.center, radius: min(plan.radius + 40 * plan.S, p.R * 2)) {
            if let c = p.chunks[k] { c.decor?.removeFromParentNode(); c.minables.forEach { $0.removeFromParentNode() }; p.chunks[k] = nil }
        }
        if v === vox { remesh(voxReady) }
        cityStructDirty = Set(plan.farKeys.map { $0.0 })
        meshRebuild.insert(ObjectIdentifier(p))
        lastMeshRebuild = -100
        if env["SW_CITYVIEW"] != nil { cityTestCamera(plan, p) }
        if env["SW_FARDEBUG"] != nil {
            let low = plan.farKeys.filter { $0.0.k == -1 }
            print("far keys", plan.farKeys.count, "below ground", low.count)
            if let k = low.first?.0 { let m = plan.planMesh(k, cell: plan.farCell, far: true, solidGround: { _ in false }); print("far mesh", k, "verts", m.count, "mats", m.byMat.keys.sorted()) }
            print("query far at plaza", plan.query(54, 216, -0.5, minT: 1) as Any, "near", plan.query(54, 216, 0.1, minT: 0) as Any)
        }
        if let w = env["SW_INSIDE"], let ti = Int(w), ti < plan.towers.count {
            // stand on the second storey of a tower, looking across a room
            let t = plan.towers[ti]
            mode = .walk
            let fl = Float(env["SW_STOREY"] ?? "1") ?? 1
            pPos = p.center + plan.fromPlan(t.u - 3.2, t.v - 1.5, plan.floorH * fl + 0.2 + 1.7)
            let ahead = p.center + plan.fromPlan(t.u + 4, t.v + 2, plan.floorH * fl + 1.2)
            let up = simd_normalize(pPos - p.center)
            pFwd = simd_normalize((ahead - pPos) - up * simd_dot(ahead - pPos, up))
            pPitch = -0.12
            var col = ""
            for k in 0..<24 { let h = Float(k) * 0.25; col += "\(String(format: "%.2f", h)):\(plan.query(t.u - 3.2, t.v - 1.5, h, minT: 0).map { "\($0.phase)/\($0.mat)" } ?? "-") " }
            print("column:", col)
            var row = ""
            for k in 0..<30 { let du = Float(k) * 0.5 - 7; row += "\(du):\(plan.query(t.u + du, t.v - 1.5, 4.5, minT: 0).map { "\($0.mat)" } ?? "-") " }
            print("row:", row)
            let mid = p.center + plan.fromPlan(t.u - 3.2, t.v - 1.5, 4.5)
            let back = plan.toPlan(mid - p.center)
            print("roundtrip", back, "tower", t)
        }
    }

    func cityTestCamera(_ plan: CityPlan, _ p: PlanetObj) {
        mode = .fly
        ship.legs.isHidden = true
        ship.node.isHidden = true
        let dist = Float(env["SW_CITYVIEW"] ?? "1") ?? 1
        let target = p.center + plan.fromPlan(0, 0, plan.maxH * 0.3)
        let sgn: Float = env["SW_SUNSIDE"] != nil ? -1 : 1
        var eye = p.center + plan.fromPlan(-plan.radius * 1.3 * dist * sgn, -plan.radius * 0.6 * dist * sgn, plan.maxH * 0.9 * dist)
        var tgt = target
        // SW_CITYEYE="u,v,h,tu,tv,th": camera at a spot in city plan coordinates, looking at another
        if let e = env["SW_CITYEYE"]?.split(separator: ",").compactMap({ Float($0) }), e.count == 6 {
            eye = p.center + plan.fromPlan(e[0], e[1], e[2]); tgt = p.center + plan.fromPlan(e[3], e[4], e[5])
        }
        freeCam = (eye, tgt, simd_normalize(eye - p.center))
        sPos = eye
    }

    /// Key B: robots come and build a snowflake city around you.
    func orderCity() {
        guard mode == .walk, let p = cur else { return }
        if let c = cities[ObjectIdentifier(p)] {
            hud.showCard("🏙️ SNOWFLAKE CITY", c.finished ? "Finished! Robots look after it now." : "The robots are already building here (\(Int(Double(c.done) / Double(max(1, c.total)) * 100))%).", time: 3)
            return
        }
        if cityPending { return }
        let R = Float(settings.cityRadius)
        let up = simd_normalize(pPos - p.center)
        // the centre goes a little ahead of you (along the curve of the planet), so you stand inside the city
        let ahead = R < 60 ? R + 6 : R * 0.45
        let th = ahead / p.R
        let d = simd_normalize(up * cos(th) + pFwd * sin(th))
        let center = d * p.natR(d, p.edits.sampler())
        cityPending = true
        hud.showCard("🤖 ROBOTS ARE ON THEIR WAY", "A snowflake city \(Int(R * 2)) m across, built around you:\nmining → infrastructure → logistics → frame → shell → interior → furnishing", time: 6)
        if settings.gameHoursPerRealMinute <= 0 || settings.worldTimePaused {
            hud.showCard("⏸️ WORLD TIME IS STOPPED", "Robots work in game time, so they are waiting.\nSet Game speed above 0 in the admin panel (Cmd+,).", time: 8)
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
            guard let p = self.cur, self.cities[ObjectIdentifier(p)] != nil else { return }
            self.cities[ObjectIdentifier(p)] = nil
            self.voxWorlds[p.spec.seed]?.city = nil
            p.cityGround = nil
            p.noFlora = []
            try? FileManager.default.removeItem(at: self.cityURL(p))
            self.remesh(self.voxReady)
            for (_, n) in self.cityNodes { n.removeFromParentNode() }
            self.cityNodes.removeAll()
            self.clearFutura()
            for (_, n) in self.cityNear { n.removeFromParentNode() }
            self.cityNear.removeAll(); self.cityNearReady.removeAll()
            self.cityStructDirty.removeAll()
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
        for p in planets {
            guard let c = cities[ObjectIdentifier(p)], !c.finished else { continue }
            let id = ObjectIdentifier(p)
            let last = cityClock[id] ?? gameTime
            cityClock[id] = gameTime
            let rate = Double(robotsFor(c)) * settings.robotRate
            var acc = cityAcc[id] ?? 0
            acc += rate * max(0, gameTime - last)
            let add = Int(min(acc, Double(Int.max / 4)))
            acc -= Double(add)
            cityAcc[id] = acc
            guard add > 0 else { continue }
            let a = c.done
            let oldPhase = c.phaseIndex(a)
            c.done = a + add
            let newPhase = c.phaseIndex(c.done)
            if a < c.virtualJobs { p.cityGround = c.groundState() }
            if p === cur {
                pendingCityRange = (min(pendingCityRange?.0 ?? a, a), c.done)
                if newPhase != oldPhase || c.finished {
                    let ph = c.phases[min(newPhase, c.phases.count - 1)]
                    hud.showCard(c.finished ? "🏙️ SNOWFLAKE CITY FINISHED!" : "\(ph.emoji) PHASE \(newPhase + 1) OF \(c.phases.count): \(ph.name.uppercased())",
                                 c.finished ? "\(c.total.formatted()) blocks built, saved as just a few numbers." : "\(c.phases[oldPhase].name) is done.", time: 4)
                    audio.play(.crystal)
                    if oldPhase <= 1 { meshRebuild.insert(ObjectIdentifier(p)); lastMeshRebuild = -100; p.cityGround = c.groundState() }
                }
            }
        }
        // keep a parked ship sitting on the (changing) ground
        if mode == .walk, let p = shipPlanet, cities[ObjectIdentifier(p)] != nil {
            let d = simd_normalize(sPos - p.center)
            sPos = p.center + d * (p.groundR(d) + Ship.legHeight)
            ship.node.simdWorldPosition = sPos
        }
        cityRemeshT -= dt
        if cityRemeshT <= 0, let (a, b) = pendingCityRange, let p = cur, let c = cities[ObjectIdentifier(p)], let v = voxWorlds[p.spec.seed] {
            cityRemeshT = 0.4
            if a < c.virtualJobs {
                // ground work: rebuild the reshaped ground now and then
                if time - lastGroundRemesh > 1.5 {
                    lastGroundRemesh = time
                    pendingCityRange = nil
                    let site = voxReady.filter { k in
                        let q = (V3(Float(k.x), Float(k.y), Float(k.z)) + 0.5) * v.chunkM
                        let (u, w, _) = c.toPlan(q)
                        return u * u + w * w < (c.radius + 30 * c.S) * (c.radius + 30 * c.S)
                    }
                    remesh(site)
                    meshRebuild.insert(ObjectIdentifier(p))
                }
            } else if a >= c.buildStart {
                pendingCityRange = nil
            } else {
                pendingCityRange = nil
                let (h0, h1) = c.heightBand(from: a, to: b)
                let cm = c.bs * 32
                for k in cityNearReady {
                    let lo = Float(k.k) * cm
                    if lo + cm + 0.5 > h0 && lo - 0.5 < h1 { cityNearReady.remove(k) }     // rebuild it
                }
                if time - lastFarCityRebuild > 2 {
                    lastFarCityRebuild = time
                    for (k, lo, hi) in c.farKeys where hi + c.farCell * 2 > farBand.0 && lo - c.farCell * 2 < max(farBand.1, h1) { cityStructDirty.insert(k) }
                    farBand = (Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
                } else {
                    farBand = (min(farBand.0, h0), max(farBand.1, h1))
                }
            }
        }
        updateCityMeshes()
        updateFutura(dt)
        updateRobots(dt)
    }

    /// The city's meshes on its own grid: 10 cm around you, coarse cells further away.
    func updateCityMeshes() {
        guard let p = cur, let c = cities[ObjectIdentifier(p)] else {
            if !cityNodes.isEmpty { for (_, n) in cityNodes { n.removeFromParentNode() }; cityNodes.removeAll() }
            if !cityNear.isEmpty { for (_, n) in cityNear { n.removeFromParentNode() }; cityNear.removeAll(); cityNearReady.removeAll() }
            return
        }
        let g = p.ground()
        let solid: (V3) -> Bool = { q in let r = simd_length(q); return p.surfR(q / r, g) > r }
        // far away: coarse cells (cut out where the real blocks are drawn)
        var started = 0
        while started < 4, farBuilding < 6, let k = cityStructDirty.first {
            cityStructDirty.remove(k)
            started += 1
            farBuilding += 1
            let cell = c.farCell
            buildQ.async {
                let m = c.planMesh(k, cell: cell, far: true, solidGround: solid)
                let geo = self.voxWorlds[p.spec.seed]?.cityGeometry(m, far: true)
                self.runOnRender {
                    self.farBuilding -= 1
                    guard self.cities[ObjectIdentifier(p)] === c else { return }
                    self.place(&self.cityNodes, k, geo, c.origin(k, cell), p)
                }
            }
        }
        // near you: 10 cm cells, same area as the real-block terrain
        guard mode == .walk || simd_distance(focusPos(), p.center + c.center) < c.radius + 60 else { return }
        let (pu, pv, ph) = c.toPlan(focusPos() - p.center)
        let cm = c.bs * 32
        let ci = Int32(floor(pu / cm)), cj = Int32(floor(pv / cm)), ck = Int32(floor(ph / cm))
        let N = Int32(detailN) + 1
        var todo: [(PK, Int32)] = []
        _ = ck
        for kk in Int32(-1)...0 { for dj in -N...N { for di in -N...N {
            let k = PK(i: ci + di, j: cj + dj, k: kk)
            if cityNearReady.contains(k) || cityNearBuilding[k] != nil { continue }
            todo.append((k, di * di + dj * dj))
        } } }
        todo.sort { $0.1 < $1.1 }
        for (k, _) in todo.prefix(max(0, 8 - cityNearBuilding.count)) {
            cityGen += 1
            let gen = cityGen
            cityNearBuilding[k] = gen
            let cell = c.bs
            buildQ.async {
                let geo: SCNGeometry? = c.planChunkMayHold(k, cell: cell) ? self.voxWorlds[p.spec.seed]?.cityGeometry(c.planMesh(k, cell: cell, far: false, solidGround: solid), far: false) : nil
                self.runOnRender {
                    guard self.cityNearBuilding[k] == gen else { return }
                    self.cityNearBuilding[k] = nil
                    guard self.cities[ObjectIdentifier(p)] === c else { return }
                    self.cityNearReady.insert(k)
                    self.place(&self.cityNear, k, geo, c.origin(k, cell), p)
                }
            }
        }
        for (k, n) in cityNear where abs(k.i - ci) > N + 1 || abs(k.j - cj) > N + 1 {
            n.removeFromParentNode(); cityNear[k] = nil; cityNearReady.remove(k)
        }
        if cityNearReady.count > 4000 { cityNearReady = cityNearReady.filter { abs($0.i - ci) <= N + 1 && abs($0.j - cj) <= N + 1 } }
    }

    func place(_ dict: inout [PK: SCNNode], _ k: PK, _ geo: SCNGeometry?, _ origin: V3, _ p: PlanetObj) {
        if let g = geo {
            let n = dict[k] ?? {
                let nn = SCNNode()
                nn.simdPosition = origin
                nn.castsShadow = true
                p.node.addChildNode(nn)
                return nn
            }()
            dict[k] = n
            n.geometry = g
        } else if let n = dict[k] {
            n.removeFromParentNode()
            dict[k] = nil
        }
    }

    func updateRobots(_ dt: Float) {
        guard let p = cur, let c = cities[ObjectIdentifier(p)], simd_distance(focusPos(), p.center + c.center) < c.radius + 600 else {
            if !drones.isEmpty { for d in drones { d.node.removeFromParentNode(); d.beam.removeFromParentNode() }; drones.removeAll() }
            if !haulers.isEmpty { for h in haulers { h.removeFromParentNode() }; haulers.removeAll() }
            return
        }
        let want = 40
        while drones.count < want {
            let d = Drone(index: drones.count)
            d.pos = p.center + c.depot + c.up * 3
            let sc = max(1, min(6, c.S * 0.3))
            d.node.simdScale = V3(repeating: sc)
            scene.rootNode.addChildNode(d.node)
            scene.rootNode.addChildNode(d.beam)
            drones.append(d)
        }
        let n = c.done
        let lift = max(1.4, c.S * 0.4)
        for (i, d) in drones.enumerated() {
            d.phase += dt
            if !c.finished {
                let cell = p.center + c.workPoint(i, d.phase)
                d.target = cell + c.up * (lift + 0.3 * sin(d.phase * 2)) + c.east * (0.6 * cos(d.phase + Float(i)))
                let working = simd_distance(d.pos, d.target) < 4 + c.S
                d.beam.isHidden = !working
                if working {
                    let v = cell - d.pos
                    let len = simd_length(v)
                    d.beam.simdWorldPosition = d.pos + v * 0.5
                    d.beam.simdWorldOrientation = upQuat(v / max(len, 0.001))
                    d.beam.simdScale = V3(1, len, 1)
                }
            } else {
                let a = d.phase * 0.1 + Float(i) / Float(drones.count) * 2 * .pi
                d.target = p.center + c.fromPlan(cos(a) * c.radius * 0.7, sin(a) * c.radius * 0.7, c.maxH * 0.6 + Float(i % 5) * c.S)
                d.beam.isHidden = true
            }
            d.pos += (d.target - d.pos) * min(1, dt * 1.6)
            d.node.simdWorldPosition = d.pos
            let fw = d.target - d.pos
            d.node.simdWorldOrientation = lookQuat(forward: simd_length(fw) > 0.01 ? fw : c.east, up: simd_normalize(d.pos - p.center))
        }
        // haulers drive along the road once logistics is built
        let logistics = c.phases.count > 2 && n >= c.phases[2].end
        if logistics && !c.finished && c.road.count >= 2 {
            while haulers.count < 6 {
                let h = buildHauler()
                h.simdScale = V3(repeating: max(1, min(5, c.S * 0.25)))
                scene.rootNode.addChildNode(h); haulers.append(h)
            }
            for (i, h) in haulers.enumerated() {
                let L = Float(c.road.count - 1)
                let t = (time * 0.04 * 20 / max(20, Float(c.road.count)) + Float(i) / 6).truncatingRemainder(dividingBy: 2)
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

    /// Warm lights in the rooms around you when you are inside a tower, and glowing windows at night.
    func updateCityLights(day: Float) {
        guard let p = cur, let c = cities[ObjectIdentifier(p)] else {
            for l in roomLights { l.isHidden = true }
            return
        }
        voxWorlds[p.spec.seed]?.setNight(1 - day)
        FuturaMats.shared.setNight(1 - day)
        let spots = mode == .walk ? c.roomLights(pPos - p.center) : []
        while roomLights.count < 3 {
            let l = SCNLight()
            l.type = .omni
            l.color = NSColor(srgbRed: 1, green: 0.85, blue: 0.62, alpha: 1)
            l.intensity = 110
            l.attenuationStartDistance = 1
            l.attenuationEndDistance = 9
            l.castsShadow = false
            let n = SCNNode(); n.light = l
            scene.rootNode.addChildNode(n)
            roomLights.append(n)
        }
        for (i, l) in roomLights.enumerated() {
            if i < spots.count { l.isHidden = false; l.simdWorldPosition = p.center + spots[i] } else { l.isHidden = true }
        }
    }

    func cityPanelText() -> String? {
        guard let p = cur, let c = cities[ObjectIdentifier(p)], simd_distance(focusPos(), p.center + c.center) < c.radius + 800 else { return nil }
        let n = c.done
        var s = "🏙️ SNOWFLAKE CITY · \(Int(c.radius * 2)) m · \(robotsFor(c).formatted()) robots\n"
        for (i, ph) in c.phases.enumerated() {
            let size = max(1, ph.end - ph.start)
            let pct = Int(Double(min(max(0, n - ph.start), size)) / Double(size) * 100)
            let mark = n >= ph.end ? "✅" : (n >= ph.start ? "▶️" : "⬜️")
            s += "\(mark) \(i + 1). \(ph.emoji) \(ph.name)\(n >= ph.start && n < ph.end ? "  \(pct)%" : "")\n"
        }
        let up = c.futs.indices.filter { c.futBuilt($0, n) >= 1 }.count, going = c.futActive(n).count
        s += "🏢 \(up) of \(c.futs.count) buildings finished\(going > 0 ? ", \(going) going up" : "")\n"
        s += "\(n.formatted()) / \(c.total.formatted()) jobs\nSaved as: blueprint + 1 counter"
        return s
    }
}
