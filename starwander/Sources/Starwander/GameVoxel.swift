import AppKit
import SceneKit
import QuartzCore
import simd

/// Everything needed to carry on exactly where you left off.
struct SaveState: Codable {
    var version = 1
    var systemIndex: Int
    var planetIndex: Int
    var gameTime: Double
    var crystals: Int, stone: Int, bio: Int, finds: Int, jumps: Int
    var xp: Double
    var discovered: [String], visited: [String], mined: [String]
    var blocks: [String: Int]
    var mode: String
    var pPos: [Float], pFwd: [Float], sPos: [Float], sQ: [Float]
    var detail: Int
    var brush: Int
    var brushR: Float?
}

extension Game {
    /// Brush radii, biggest first. Big ones are always there (up to the admin limit); fine ones unlock with levels.
    static let BRUSHES: [Float] = [5, 3, 2, 1.5, 1, 0.75, 0.5, 0.3, 0.2, 0.1, 0.05]
    static let RANGES: [Int] = [2, 3, 4, 6, 8, 10, 14, 20]
    static let LEVEL_XP: [Double] = [0, 40, 150, 400, 1000, 2500, 6000]

    // MARK: Progression

    var level: Int {
        var l = 1
        for (i, t) in Game.LEVEL_XP.enumerated() where xp >= t { l = i + 1 }
        return l
    }
    var brushOptions: [Float] {
        let finest: Float = settings.progressionOn ? [0.3, 0.2, 0.1, 0.05][min(3, level - 1)] : 0.05
        let maxR = Float(settings.maxBrushM) / 2
        let r = Game.BRUSHES.filter { $0 <= maxR + 0.001 && $0 >= finest - 0.001 }
        return r.isEmpty ? [min(maxR, 0.3)] : r
    }
    var unlockedRanges: [Int] {
        // ranges up to 14 chunks (45 m of real blocks) are always open; the biggest unlocks with levels
        let n = settings.progressionOn ? min(Game.RANGES.count, max(7, level + 5)) : Game.RANGES.count
        let r = Game.RANGES.prefix(n).filter { $0 <= settings.maxDetailChunks }
        return r.isEmpty ? [max(1, min(2, settings.maxDetailChunks))] : Array(r)
    }
    var brush: Float { brushOptions.min { abs($0 - brushR) < abs($1 - brushR) } ?? 0.3 }
    func brushName(_ r: Float) -> String { r * 2 >= 1 ? String(format: r * 2 == floor(r * 2) ? "%.0f m" : "%.1f m", r * 2) : "\(Int(r * 200)) cm" }

    func addXP(_ v: Double) {
        let before = level
        xp += v * settings.xpMultiplier
        if level > before {
            let b = brushOptions.last ?? 0.3
            let r = unlockedRanges.last ?? detailN
            hud.showCard("⭐ BUILDER LEVEL \(level)!", "New: \(brushName(b)) fine brush (press ] ) · detail range up to \(r) chunks (press G)", time: 5)
            audio.play(.discover)
            pad.rumble(0.7, 0.4)
        }
    }

    func cycleBrush(_ d: Int) {
        let opts = brushOptions
        let i = opts.firstIndex(of: brush) ?? 0
        let j = max(0, min(opts.count - 1, i + d))
        brushR = opts[j]
        let finer = j == opts.count - 1 && opts.last! > 0.05 && settings.progressionOn
        let bigger = j == 0 && settings.maxBrushM / 2 < 5
        promptBig("Brush: \(brushName(brushR)) wide" + (finer ? "  (finer brushes unlock as you level up)" : bigger ? "  (admin limit; raise it with Cmd+,)" : ""))
    }

    func cycleDetail() {
        let opts = unlockedRanges
        let i = opts.firstIndex(of: detailN) ?? -1
        detailN = opts[(i + 1) % opts.count]
        let e = Hardware.shared.estimate(detailChunks: detailN, blockSize: Double(vox?.bs ?? Float(settings.blockSize)))
        let metres = Int(Float(detailN) * 32 * (vox?.bs ?? 0.1))
        var body = "\(e.light.rawValue) \(e.why)\nReal blocks up to about \(metres) m around you"
        if e.light == .red && !settings.hardwareOverride { body += "\n⚠️ Your Mac probably can't run this smoothly. Press G for a lighter setting." }
        hud.showCard("🔍 DETAIL RANGE \(detailN)", body, time: 4)
        cutCenter = nil
    }

    func promptBig(_ s: String) { hud.showCard(s, "", time: 1.5) }

    // MARK: Block chunks around the player

    func voxelWorld(for p: PlanetObj) -> VoxelWorld {
        if let v = voxWorlds[p.spec.seed] { return v }
        let v = VoxelWorld(planet: p, systemIndex: sys.spec.index, blockSize: Float(settings.blockSize))
        voxWorlds[p.spec.seed] = v
        // catching up on the time you were away happens in the next background erosion pass
        return v
    }

    func setCut(_ p: PlanetObj?, min lo: V3, max hi: V3) {
        guard let p = p, let tm = p.terrainMat else { return }
        for m in [tm] + p.cutMats {
            setV4(m, "cutMin", V4(lo.x, lo.y, lo.z, 0))
            setV4(m, "cutMax", V4(hi.x, hi.y, hi.z, 0))
        }
    }

    func clearVoxels() {
        for (_, n) in voxNodes { n.removeFromParentNode() }
        voxNodes.removeAll()
        voxReady.removeAll()
        voxVerts.removeAll()
        cutCenter = nil
        setCut(voxPlanet, min: V3(repeating: 1e9), max: V3(repeating: -1e9))
        voxPlanet = nil
        vox = nil
    }

    @inline(__always) func outside(_ k: CK, _ c: SIMD3<Int32>, _ n: Int32) -> Bool {
        abs(k.x - c.x) > n || abs(k.y - c.y) > n || abs(k.z - c.z) > n
    }

    func updateVoxels() {
        guard let p = cur else { clearVoxels(); return }
        let local = focusPos() - p.center
        let alt = simd_length(local) - p.groundR(simd_normalize(local))
        let want = mode == .walk || mode == .landing || mode == .boarding || (mode == .fly && alt < 50)
        if !want || (voxPlanet != nil && voxPlanet !== p) { if voxPlanet != nil { clearVoxels() } }
        if !want { return }
        let v = voxelWorld(for: p)
        vox = v
        voxPlanet = p
        let cm = v.chunkM
        let c = SIMD3<Int32>(Int32(floor(local.x / cm)), Int32(floor(local.y / cm)), Int32(floor(local.z / cm)))
        let N = Int32(detailN)
        let R = N + 1
        var missing: [(CK, Int32)] = []
        for z in -R...R { for y in -R...R { for x in -R...R {
            let k = CK(x: c.x + x, y: c.y + y, z: c.z + z)
            if voxReady.contains(k) || voxBuilding[k] != nil { continue }
            missing.append((k, x * x + y * y + z * z))
        } } }
        missing.sort { $0.1 < $1.1 }
        for (k, _) in missing.prefix(max(0, 10 - voxBuilding.count)) { buildVox(k, v) }
        for (k, n) in voxNodes where outside(k, c, N + 2) { n.removeFromParentNode(); voxNodes[k] = nil; voxVerts[k] = nil }
        if voxReady.count > Int((2 * N + 5) * (2 * N + 5) * (2 * N + 5)) { voxReady = voxReady.filter { !outside($0, c, N + 2) } }
        // move the cut-out only once every chunk inside it is ready, so no holes ever show
        if cutCenter != c {
            var ok = true
            check: for z in -N...N { for y in -N...N { for x in -N...N where !voxReady.contains(CK(x: c.x + x, y: c.y + y, z: c.z + z)) { ok = false; break check } } }
            if ok { cutCenter = c }
        }
        if let cc = cutCenter {
            for (k, n) in voxNodes { n.isHidden = outside(k, cc, N) }
            let lo = p.center + V3(Float(cc.x - N), Float(cc.y - N), Float(cc.z - N)) * cm
            let hi = p.center + V3(Float(cc.x + N + 1), Float(cc.y + N + 1), Float(cc.z + N + 1)) * cm
            // a small overlap hides any crack between the blocks and the smooth ground
            setCut(p, min: lo + V3(repeating: 0.3), max: hi - V3(repeating: 0.3))
        }
    }

    func buildVox(_ k: CK, _ v: VoxelWorld) {
        voxGen += 1
        let gen = voxGen
        voxBuilding[k] = gen
        let p = v.planet
        buildQ.async {
            let t0 = Hardware.threadCPU()
            var geo: SCNGeometry? = nil
            var verts = 0
            if v.classify(k) == .surface {
                let m = v.mesh(k)
                verts = m.count
                geo = v.geometry(m)
                if verts > 0 { Hardware.shared.recordChunk(ms: (Hardware.threadCPU() - t0) * 1000, verts: verts) }
            }
            self.runOnRender {
                guard self.voxBuilding[k] == gen else { return }
                self.voxBuilding[k] = nil
                guard self.vox === v else { return }
                self.voxReady.insert(k)
                self.voxVerts[k] = verts
                if let g = geo {
                    let n = self.voxNodes[k] ?? {
                        let nn = SCNNode()
                        nn.simdPosition = V3(Float(k.x), Float(k.y), Float(k.z)) * v.chunkM
                        nn.castsShadow = true
                        nn.categoryBitMask = CAT_WORLD
                        p.node.addChildNode(nn)
                        self.voxNodes[k] = nn
                        return nn
                    }()
                    n.geometry = g
                    if let cc = self.cutCenter { n.isHidden = self.outside(k, cc, Int32(self.detailN)) } else { n.isHidden = true }
                } else if let n = self.voxNodes[k] {
                    n.removeFromParentNode()
                    self.voxNodes[k] = nil
                }
            }
        }
    }

    func remesh(_ ch: Set<CK>) {
        guard let v = vox else { return }
        for k in ch where voxReady.contains(k) || voxBuilding[k] != nil || voxNodes[k] != nil { buildVox(k, v) }
    }

    /// True when a world point is inside the area drawn with real blocks.
    func insideCut(_ w: V3, margin: Float = 0.2) -> Bool {
        guard let cc = cutCenter, let v = vox, let p = voxPlanet, p === cur else { return false }
        let l = (w - p.center) / v.chunkM
        let N = Float(detailN)
        for k in 0..<3 {
            let c = Float(cc[k])
            if l[k] < c - N + margin || l[k] > c + N + 1 - margin { return false }
        }
        return true
    }

    /// Height of the block floor under a standing player (as distance from the planet centre).
    func voxGround(_ eye: V3) -> Float {
        guard let v = vox, let p = voxPlanet else { return 0 }
        let local = eye - p.center
        let up = simd_normalize(local)
        let feet = local - up * 1.7
        var q = feet + up * 0.6
        var lastAir = q
        for _ in 0..<Int(5.5 / (v.bs * 0.5)) {
            if v.solidAt(q) { return simd_length(lastAir) }
            lastAir = q
            q -= up * v.bs * 0.5
        }
        return simd_length(feet) - 5.5
    }

    func headBlocked(_ eye: V3) -> Bool {
        guard let v = vox, let p = voxPlanet else { return false }
        let local = eye - p.center
        let up = simd_normalize(local)
        return v.solidAt(local - up * 0.2) || v.solidAt(local - up * 0.9)
    }

    /// Dig with the left button and build with the right one. Returns the laser end point if digging.
    func voxelTools(_ dt: Float, _ inp: Input.Snap, from: V3, fwd: V3, minableDist: Float?) -> V3? {
        guard let v = vox, let p = voxPlanet, insideCut(from) else { return nil }
        let reach = max(7, brush * 3 + 5)
        guard let hit = v.raycast(from: from - p.center, dir: fwd, maxDist: reach) else { return nil }
        if let md = minableDist, md < hit.dist { return nil }
        let point = from + fwd * hit.dist
        digT -= dt
        if !inp.lmb && !inp.rmb && promptText.isEmpty {
            promptText = "Hold click to dig · right-click to build · brush \(brushName(brush)) ( [ ] )"
        }
        let r = brush
        let big = r > 0.6
        if inp.lmb {
            if digT <= 0 && !toolBusy {
                digT = big ? 0.25 : 0.1
                let center = v.cellCenter(hit.cell)
                let t = gameTime
                // big digs happen in the background so the game never stutters
                toolBusy = true
                buildQ.async {
                    let (got, ch) = v.dig(center: center, radius: r, time: t)
                    self.runOnRender {
                        self.toolBusy = false
                        var n = 0
                        for (m, c) in got { self.blocks[m, default: 0] += c; n += c; self.buildMat = m }
                        if n > 0 { self.addXP(min(5, Double(n) * 0.02)); self.remesh(ch); self.pad.rumble(big ? 0.7 : 0.25, big ? 0.2 : 0.08, sharp: 0.8) }
                    }
                }
            }
            return point
        }
        if inp.rmb && digT <= 0 && !toolBusy {
            digT = big ? 0.25 : 0.12
            var m = buildMat
            if blocks[m, default: 0] <= 0 { m = blocks.max { $0.value < $1.value }?.key ?? AIR }
            let have = blocks[m, default: 0]
            if m == AIR || have <= 0 {
                promptText = "Dig some blocks first, then you can build with them"
                return nil
            }
            let target = v.cellCenter(hit.cell &+ hit.normal)
            let eye = pPos - p.center
            let up = simd_normalize(eye)
            let t = gameTime
            toolBusy = true
            buildQ.async {
                let (n, ch) = v.place(center: target, radius: r, mat: m, budget: have, time: t) { c in
                    // keep blocks out of your own body
                    let k = max(-1.8, min(0.1, simd_dot(c - eye, up)))
                    return simd_distance(c, eye + up * k) < 0.45
                }
                self.runOnRender {
                    self.toolBusy = false
                    if n > 0 {
                        self.blocks[m, default: 0] -= n
                        self.addXP(min(5, Double(n) * 0.02))
                        self.remesh(ch)
                        self.pad.rumble(big ? 0.6 : 0.2, big ? 0.2 : 0.08)
                    }
                }
            }
        }
        return nil
    }

    // MARK: Time, admin actions, stats

    func jumpTime(days: Double) {
        runOnRender {
            self.gameTime += days * 86400
            self.erodeNow()
            self.hud.showCard("⏩ JUMPED \(days < 1 ? "\(Int(days * 24)) HOURS" : "\(Int(days)) DAYS")", "Nature has been at work while you were away", time: 3)
        }
    }

    /// Erosion and re-compression run in the background, so the game never waits for them.
    func erodeNow() {
        if !erodeBusy {
            erodeBusy = true
            let worlds = Array(voxWorlds.values)
            let now = gameTime
            let st = settings
            DispatchQueue.global(qos: .utility).async {
                var results: [(VoxelWorld, Set<CK>, [V3], Bool)] = []
                for v in worlds {
                    let before = v.planet.edits.version
                    let (ch, dirs) = v.erode(now: now, settings: st)
                    results.append((v, ch, dirs, v.planet.edits.version != before))
                }
                self.runOnRender {
                    self.erodeBusy = false
                    for (v, ch, dirs, folded) in results {
                        let p = v.planet
                        if v === self.vox && !ch.isEmpty { self.remesh(ch) }
                        guard folded else { continue }
                        // plants and rocks follow the new ground
                        if p === self.cur {
                            var drop = Set<ChunkKey>()
                            for d in dirs.prefix(120) { for (k, _) in p.wantedChunks(near: d * p.R, radius: 12) { drop.insert(k) } }
                            for k in drop { if let c = p.chunks[k] { c.decor?.removeFromParentNode(); c.minables.forEach { $0.removeFromParentNode() }; p.chunks[k] = nil } }
                        }
                        self.meshRebuild.insert(ObjectIdentifier(p))
                    }
                }
            }
        }
        // rebuild changed planet meshes in the background: one at a time, at most every 15 s
        if !meshBuilding, time - lastMeshRebuild > 15, let p = planets.first(where: { meshRebuild.contains(ObjectIdentifier($0)) }) {
            lastMeshRebuild = time
            meshRebuild.remove(ObjectIdentifier(p))
            meshBuilding = true
            DispatchQueue.global(qos: .utility).async {
                let g = p.buildTerrainGeometry()
                self.runOnRender { p.terrainNode.geometry = g; self.meshBuilding = false }
            }
        }
    }

    /// Key P: saves a picture of the game plus where you are, in the save folder's "shots" folder.
    func userShot() {
        var info = "mode \(mode) detail \(detailN) gameTime \(Int(gameTime))\n"
        if let p = cur {
            info += "planet \(p.spec.name) R \(p.R) height \(simd_length(pPos - p.center) - p.R)\n"
            if let c = cities[ObjectIdentifier(p)] {
                info += "city plan pos \(c.toPlan(pPos - p.center)) done \(c.done)/\(c.total) front \(c.front()) farCell \(c.farCell)\n"
                info += "near \(cityNear.count) ready \(cityNearReady.count) building \(cityNearBuilding.count) far \(cityNodes.count) farBuilding \(farBuilding)\n"
            }
        }
        info += "cut \(cutCenter as Any)\n"
        DispatchQueue.main.async {
            let dir = SaveDir.root.appendingPathComponent("shots")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "shot-\(Int(Date().timeIntervalSince1970))"
            let img = self.view.snapshot()
            if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent(name + ".png"))
            }
            try? info.write(to: dir.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            self.runOnRender { self.hud.showCard("📸 PICTURE SAVED", "", time: 1.2) }
        }
    }

    func requestSave() { runOnRender { self.saveAll(); self.hud.showCard("💾 SAVED", "", time: 1.5) } }

    func resetPlanet() {
        runOnRender {
            guard let v = self.vox else { return }
            let ch = v.resetToFormula()
            self.remesh(ch)
            v.save()
        }
    }

    func statsSnapshot() -> GameStats { statsLock.lock(); defer { statsLock.unlock() }; return statsCache }

    func updatePerf(_ dt: Float) {
        fpsFrames += 1
        fpsTime += Double(dt)
        if fpsTime >= 0.5 { fps = Double(fpsFrames) / fpsTime; fpsFrames = 0; fpsTime = 0 }
        let hw = Hardware.shared
        hw.sample()
        if let t = cityPanelText() { hud.city.isHidden = false; hud.city.text = t } else { hud.city.isHidden = true }
        if settings.showPerformance {
            hud.perf.isHidden = false
            hud.perf.text = String(format: "FPS %.0f   CPU %.0f%%   RAM %@   GPU %@ · %@", fps, hw.cpuPercent, fmtBytes(Double(hw.ramUsed)),
                                   hw.gpuPercent >= 0 ? String(format: "%.0f%%", hw.gpuPercent) : "?", fmtBytes(Double(hw.gpuMem)))
        } else {
            hud.perf.isHidden = true
        }
        // world storage metric
        diskTimer -= dt
        if diskTimer <= 0 {
            diskTimer = 3
            var total = 0
            if let en = FileManager.default.enumerator(at: SaveDir.root, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let u as URL in en { total += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
            }
            diskBytes = total
        }
        if settings.showPerformance, let p = cur {
            let bs = Double(vox?.bs ?? Float(settings.blockSize))
            let raw = 4.0 / 3.0 * Double.pi * pow(Double(p.R), 3) / pow(bs, 3)     // 1 byte per block if stored raw
            let st = voxWorlds[p.spec.seed]?.stats ?? (blocks: 0, chunks: 0)
            let saved = voxWorlds[p.spec.seed]?.savedBytes ?? 0
            let live = st.blocks * 3
            hud.world.isHidden = false
            let ed = p.edits
            let l2 = Double(ed.savedBytes > 0 ? ed.savedBytes : ed.tileCount * 512)
            let l1 = Double(max(saved, live))
            hud.world.text = "WORLD \(p.spec.name)   L0 formula 8 B   ·   L1 blocks \(st.blocks) (\(fmtBytes(l1)))   ·   L2 edits \(ed.tileCount) tiles (\(fmtBytes(l2)))   ·   L3 not built yet"
                + "   ·   save \(fmtBytes(Double(diskBytes)))   ·   raw \(fmtBytes(raw)) (\(String(format: "%.0e", raw / Double(max(1, diskBytes))))×)"
        } else {
            hud.world.isHidden = true
        }
        statsTimer -= dt
        if statsTimer <= 0 {
            statsTimer = 0.5
            var s = GameStats()
            s.fps = fps; s.cpu = hw.cpuPercent; s.ram = hw.ramUsed; s.gpu = hw.gpuPercent; s.gpuMem = hw.gpuMem
            s.planet = cur?.spec.name ?? "-"
            if let p = cur { s.editTiles = p.edits.tileCount; s.editBytes = p.edits.savedBytes }
            if let p = cur, let v = voxWorlds[p.spec.seed] {
                let st = v.stats
                s.diffBlocks = st.blocks; s.diffChunks = st.chunks; s.saveBytes = v.savedBytes
            }
            s.voxChunks = voxNodes.values.filter { !$0.isHidden }.count
            s.voxVerts = voxVerts.values.reduce(0, +)
            s.gameTime = gameTime; s.level = level; s.xp = xp; s.detail = detailN; s.brush = brush
            s.bench = hw.benchDone
            s.diskBytes = diskBytes
            if let p = cur { s.rawBytes = 4.0 / 3.0 * Double.pi * pow(Double(p.R), 3) / pow(Double(vox?.bs ?? Float(settings.blockSize)), 3) }
            statsLock.lock(); statsCache = s; statsLock.unlock()
            // first benchmark: warn (and step down) if the chosen range is too heavy
            if hw.benchDone && !benchChecked {
                benchChecked = true
                let e = hw.estimate(detailChunks: detailN, blockSize: Double(vox?.bs ?? 0.1))
                if e.light == .red && !settings.hardwareOverride {
                    let safe = unlockedRanges.last { hw.estimate(detailChunks: $0, blockSize: Double(vox?.bs ?? 0.1)).light != .red } ?? 2
                    detailN = safe
                    hud.showCard("⚠️ YOUR MAC MAY STRUGGLE", "\(e.why)\nDetail range lowered to \(safe). Change it in the admin panel (Cmd+,).", time: 6)
                }
            }
        }
    }

    // MARK: Saving the whole game

    var saveURL: URL { SaveDir.root.appendingPathComponent("universe.json") }

    func saveAll() {
        for (_, v) in voxWorlds where v.dirty { v.save() }
        for p in planets where p.edits.dirty { p.edits.save() }
        saveCities()
        guard started || env["SW_SAVE"] != nil else { return }
        let st = SaveState(systemIndex: sys.spec.index, planetIndex: planets.firstIndex { $0 === (mode == .walk ? cur : shipPlanet ?? cur) } ?? 0,
                           gameTime: gameTime, crystals: crystals, stone: stone, bio: bio, finds: finds, jumps: jumps, xp: xp,
                           discovered: Array(discovered), visited: Array(visited), mined: Array(mined),
                           blocks: Dictionary(uniqueKeysWithValues: blocks.map { (String($0.key), $0.value) }),
                           mode: mode == .walk ? "walk" : "fly",
                           pPos: [pPos.x, pPos.y, pPos.z], pFwd: [pFwd.x, pFwd.y, pFwd.z], sPos: [sPos.x, sPos.y, sPos.z],
                           sQ: [sQ.vector.x, sQ.vector.y, sQ.vector.z, sQ.vector.w], detail: detailN, brush: 0, brushR: brushR)
        if let d = try? JSONEncoder().encode(st) { try? d.write(to: saveURL, options: .atomic) }
    }

    func loadState() -> SaveState? {
        guard let d = try? Data(contentsOf: saveURL) else { return nil }
        return try? JSONDecoder().decode(SaveState.self, from: d)
    }

    func restore(_ st: SaveState) {
        gameTime = st.gameTime
        crystals = st.crystals; stone = st.stone; bio = st.bio; finds = st.finds; jumps = st.jumps; xp = st.xp
        discovered = Set(st.discovered); visited = Set(st.visited); mined = Set(st.mined)
        blocks = [:]
        for (k, v) in st.blocks { if let m = UInt8(k) { blocks[m] = v } }
        detailN = st.detail
        brushR = st.brushR ?? 0.3
        guard st.sPos.count == 3, st.sQ.count == 4, st.pPos.count == 3 else { return }
        sPos = V3(st.sPos[0], st.sPos[1], st.sPos[2])
        sQ = simd_quatf(vector: SIMD4<Float>(st.sQ[0], st.sQ[1], st.sQ[2], st.sQ[3]))
        camQ = sQ
        ship.node.simdWorldPosition = sPos
        ship.node.simdWorldOrientation = sQ
        if st.mode == "walk" {
            pPos = V3(st.pPos[0], st.pPos[1], st.pPos[2])
            pFwd = V3(st.pFwd[0], st.pFwd[1], st.pFwd[2])
            mode = .walk
            ship.legs.isHidden = false
            shipPlanet = planets.min { simd_distance($0.center, sPos) - $0.R < simd_distance($1.center, sPos) - $1.R }
        } else {
            mode = .fly
            ship.legs.isHidden = true
            sSpeed = 0
        }
        pickCurrentPlanet()
    }
}
