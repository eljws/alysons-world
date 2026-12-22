import SceneKit
import SpriteKit
import AppKit
import simd

final class Input {
    private let lock = NSLock()
    private var keys = Set<UInt16>()
    private var pressed = Set<UInt16>()
    private var mdx: Float = 0, mdy: Float = 0
    var lmb = false
    var rmb = false
    var shift = false

    func keyDown(_ k: UInt16, repeat r: Bool) {
        lock.lock(); keys.insert(k); if !r { pressed.insert(k) }; lock.unlock()
    }
    func keyUp(_ k: UInt16) { lock.lock(); keys.remove(k); lock.unlock() }
    func mouse(_ dx: CGFloat, _ dy: CGFloat) { lock.lock(); mdx += Float(dx); mdy += Float(dy); lock.unlock() }
    func clear() { lock.lock(); keys.removeAll(); pressed.removeAll(); mdx = 0; mdy = 0; lmb = false; rmb = false; lock.unlock() }

    struct Snap { var keys: Set<UInt16>; var pressed: Set<UInt16>; var mdx: Float; var mdy: Float; var lmb: Bool; var shift: Bool
        // controller sticks: move (left), look (right), throttle (R2 - L2)
        var move = SIMD2<Float>(0, 0)
        var look = SIMD2<Float>(0, 0)
        var throttle: Float = 0
        var rmb = false
        func down(_ k: UInt16) -> Bool { keys.contains(k) }
        func hit(_ k: UInt16) -> Bool { pressed.contains(k) }
    }
    func snapshot() -> Snap {
        lock.lock()
        var s = Snap(keys: keys, pressed: pressed, mdx: mdx, mdy: mdy, lmb: lmb, shift: shift)
        s.rmb = rmb
        pressed.removeAll(); mdx = 0; mdy = 0
        lock.unlock()
        return s
    }
}

enum Key {
    static let w: UInt16 = 13, a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, e: UInt16 = 14, f: UInt16 = 3, c: UInt16 = 8
    static let j: UInt16 = 38, space: UInt16 = 49, esc: UInt16 = 53, q: UInt16 = 12, up: UInt16 = 126, down: UInt16 = 125
    static let left: UInt16 = 123, right: UInt16 = 124
    static let lbracket: UInt16 = 33, rbracket: UInt16 = 30, g: UInt16 = 5, b: UInt16 = 11, p: UInt16 = 35
}

/// Everything that makes up one star system in the scene.
final class SystemBuild {
    let spec: SystemSpec
    let planets: [PlanetObj]
    let root = SCNNode()
    let sky: [NSImage]
    var otherMats: [SCNMaterial] = []
    let sunPos: V3

    init(spec: SystemSpec) {
        self.spec = spec
        var ps: [PlanetObj] = []
        let lock = NSLock()
        var tmp = [PlanetObj?](repeating: nil, count: spec.planets.count)
        DispatchQueue.concurrentPerform(iterations: spec.planets.count) { i in
            let p = PlanetObj(spec: spec.planets[i], systemIndex: spec.index)
            lock.lock(); tmp[i] = p; lock.unlock()
        }
        ps = tmp.compactMap { $0 }
        planets = ps
        sky = skyboxImages(seed: spec.seed, a: spec.nebA, b: spec.nebB)
        sunPos = spec.sunDir * 150_000
        for p in planets { root.addChildNode(p.node) }

        // the sun
        let sg = SCNSphere(radius: 3800); sg.segmentCount = 48
        let sm = SCNMaterial()
        sm.lightingModel = .constant
        sm.diffuse.contents = NSColor.black
        sm.emission.contents = nsColor(spec.sunColor)
        sm.emission.intensity = 12
        sg.materials = [sm]
        let sun = SCNNode(geometry: sg)
        sun.simdPosition = sunPos
        sun.castsShadow = false
        root.addChildNode(sun)
        let halo = SCNPlane(width: 60000, height: 60000)
        let hm = SCNMaterial()
        hm.lightingModel = .constant
        hm.diffuse.contents = DetailTex.shared.glow
        hm.multiply.contents = nsColor(spec.sunColor)
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        hm.readsFromDepthBuffer = true
        hm.emission.intensity = 0
        halo.materials = [hm]
        let hn = SCNNode(geometry: halo)
        hn.constraints = [SCNBillboardConstraint()]
        hn.castsShadow = false
        sun.addChildNode(hn)

        if let g = spec.giant {
            let gg = SCNSphere(radius: CGFloat(g.radius)); gg.segmentCount = 96
            let gm = SCNMaterial()
            gm.lightingModel = .physicallyBased
            gm.diffuse.contents = giantImage(g, seed: spec.seed)
            gm.roughness.contents = NSNumber(value: 0.8)
            gm.shaderModifiers = [.fragment: FOG_MOD]
            gg.materials = [gm]
            let gn = SCNNode(geometry: gg)
            gn.simdPosition = g.position
            gn.simdEulerAngles = g.tilt
            gn.castsShadow = false
            otherMats.append(gm)
            if g.ring {
                let rg = ringGeometry(inner: g.radius * 1.35, outer: g.radius * 2.3)
                let rm = SCNMaterial()
                rm.lightingModel = .physicallyBased
                rm.diffuse.contents = ringImage(color: g.ringColor, seed: spec.seed)
                rm.roughness.contents = NSNumber(value: 0.9)
                rm.isDoubleSided = true
                rm.writesToDepthBuffer = false
                rm.shaderModifiers = [.fragment: FOG_MOD]
                rg.materials = [rm]
                let rn = SCNNode(geometry: rg)
                rn.castsShadow = false
                gn.addChildNode(rn)
                otherMats.append(rm)
            }
            root.addChildNode(gn)
        }
    }
}

final class Game: NSObject, SCNSceneRendererDelegate {
    let view: GameView
    let scene = SCNScene()
    let hud = HUD()
    let audio = Audio()
    let input = Input()
    let pad = Pad()
    var padUsed: Float = 0
    let camNode = SCNNode()
    var tool = SCNNode()
    var toolTip = SCNNode()
    let laser = SCNNode()
    let sparks = SCNNode()
    var sparkPS = SCNParticleSystem()
    let dome = SCNNode()
    let domeMat = SCNMaterial()
    let sunLight = SCNNode()
    let ambLight = SCNNode()
    let warpFX = SCNNode()
    var warpPS = SCNParticleSystem()
    let scanRing = SCNNode()

    var sys: SystemBuild!
    var planets: [PlanetObj] { sys.planets }
    var ship: Ship!
    let galaxySeed: UInt64 = 20_261_221

    enum Mode { case title, walk, fly, landing, boarding, warp }
    var mode: Mode = .title
    var paused = true
    var started = false
    var lastTime: TimeInterval = 0
    var time: Float = 0
    var frame = 0
    var rng = RNG(seed: 99)

    // player on foot
    var pPos = V3.zero
    var pFwd = V3(0, 0, -1)
    var pPitch: Float = 0
    var pVUp: Float = 0
    var grounded = false
    var jet: Float = 1
    var walkPhase: Float = 0

    // ship
    var sPos = V3.zero
    var sQ = simd_quatf(angle: 0, axis: V3(0, 1, 0))
    var sSpeed: Float = 0
    var camQ = simd_quatf(angle: 0, axis: V3(0, 1, 0))
    var shipPlanet: PlanetObj?
    var anim: (t: Float, dur: Float, fromP: V3, toP: V3, fromQ: simd_quatf, toQ: simd_quatf)?
    var warpT: Float = 0
    var pending: SystemBuild?
    var generating = false
    var swapped = false

    // collections
    var crystals = 0, stone = 0, bio = 0, finds = 0, jumps = 0
    var discovered = Set<String>()
    var visited = Set<String>()
    var mined = Set<String>()
    var health: [String: Float] = [:]
    var scanT: Float = 0
    var cur: PlanetObj?
    var creatures: [Creature] = []
    var critPlanet: PlanetObj?
    var buildsInFlight = 0
    let buildQ = DispatchQueue(label: "chunks", qos: .userInitiated, attributes: .concurrent)
    private var jobs: [() -> Void] = []
    private let jobsLock = NSLock()
    var aim: (node: SCNNode, kind: String, key: String, point: V3, dist: Float)?
    var promptText = ""

    // blocks, time, progression
    var settings = SettingsStore.shared.current
    var gameTime: Double = 0
    var xp: Double = 0
    var brushR: Float = 0.3
    var toolBusy = false
    var detailN = 4
    var blocks: [UInt8: Int] = [:]
    var buildMat: UInt8 = SOIL
    var digT: Float = 0
    var vox: VoxelWorld?
    var voxPlanet: PlanetObj?
    var voxWorlds: [UInt64: VoxelWorld] = [:]
    var voxNodes: [CK: SCNNode] = [:]
    var voxReady = Set<CK>()
    var voxBuilding: [CK: Int] = [:]
    var voxVerts: [CK: Int] = [:]
    var voxGen = 0
    var cutCenter: SIMD3<Int32>?
    var erodeTimer: Float = 0
    var saveTimer: Float = 20
    var fps: Double = 0
    var fpsFrames = 0
    var fpsTime: Double = 0
    var statsTimer: Float = 0
    var statsCache = GameStats()
    let statsLock = NSLock()
    var benchChecked = false
    var diskTimer: Float = 0
    var diskBytes: Int = 0
    var meshRebuild = Set<ObjectIdentifier>()
    var meshBuilding = false
    var cities: [ObjectIdentifier: CityPlan] = [:]
    var cityPending = false
    var cityAcc: [ObjectIdentifier: Double] = [:]
    var cityClock: [ObjectIdentifier: Double] = [:]
    var pendingCityRange: (Int, Int)?
    var cityRemeshT: Float = 0
    var lastGroundRemesh: Float = -100
    var freeCam: (V3, V3, V3)?
    var lastFarCityRebuild: Float = -100
    var farBand: (Float, Float) = (Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
    var farBuilding = 0
    var roomLights: [SCNNode] = []
    var cityStructDirty = Set<PK>()
    var cityNodes: [PK: SCNNode] = [:]
    var futNodes: [Int: FutNode] = [:]
    var futQueue: [Int] = []
    var futPlan: CityPlan? = nil
    var futBuilding = 0
    var futT: Float = 0
    var cityNear: [PK: SCNNode] = [:]
    var cityNearReady = Set<PK>()
    var cityNearBuilding: [PK: Int] = [:]
    var cityGen = 0
    var drones: [Drone] = []
    var haulers: [SCNNode] = []
    var erodeBusy = false
    var lastMeshRebuild: Float = -100
    var appliedAA: SCNAntialiasingMode = .multisampling2X
    var appliedFPS = 60
    var appliedScale = 1.0

    // test / screenshot mode
    let env = ProcessInfo.processInfo.environment
    var shotDone = false
    var fpsStart: TimeInterval = 0
    var autoF = false

    init(view: GameView) {
        self.view = view
        super.init()
        view.scene = scene
        view.overlaySKScene = hud.scene
        view.pointOfView = camNode
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 60
        view.rendersContinuously = true
        view.isPlaying = true
        view.backgroundColor = .black

        let cam = SCNCamera()
        cam.zNear = 0.1
        cam.zFar = 400_000
        cam.fieldOfView = 70
        cam.automaticallyAdjustsZRange = false
        cam.wantsHDR = true
        cam.bloomIntensity = 0.7
        cam.bloomThreshold = 1.0
        cam.bloomBlurRadius = 14
        cam.vignettingIntensity = 0.35
        cam.vignettingPower = 0.6
        cam.exposureOffset = 0
        cam.minimumExposure = -2
        cam.maximumExposure = 2
        cam.wantsExposureAdaptation = false
        cam.saturation = 1.08
        cam.contrast = 0.05
        camNode.camera = cam
        scene.rootNode.addChildNode(camNode)

        // sky dome around the camera
        let ds = SCNSphere(radius: 50); ds.segmentCount = 48
        domeMat.lightingModel = .constant
        domeMat.cullMode = .front
        domeMat.writesToDepthBuffer = false
        domeMat.readsFromDepthBuffer = false
        domeMat.shaderModifiers = [.fragment: SKY_MOD]
        ds.materials = [domeMat]
        dome.geometry = ds
        dome.renderingOrder = -100
        dome.castsShadow = false
        scene.rootNode.addChildNode(dome)

        let sl = SCNLight()
        sl.type = .directional
        sl.intensity = 1400
        sl.castsShadow = true
        sl.shadowMapSize = CGSize(width: 2048, height: 2048)
        sl.shadowCascadeCount = 2
        sl.maximumShadowDistance = 170
        sl.shadowCascadeSplittingFactor = 0.25
        sl.shadowSampleCount = 8
        sl.shadowRadius = 2
        sl.shadowBias = 2
        sl.automaticallyAdjustsShadowProjection = true
        sl.shadowColor = NSColor(white: 0, alpha: 0.85)
        sunLight.light = sl
        scene.rootNode.addChildNode(sunLight)
        let al = SCNLight()
        al.type = .ambient
        al.intensity = 300
        ambLight.light = al
        scene.rootNode.addChildNode(ambLight)

        let (t, tip) = buildTool()
        tool = t; toolTip = tip
        tool.simdScale = V3(repeating: 0.7)
        camNode.addChildNode(tool)

        let lg = SCNCylinder(radius: 0.025, height: 1)
        let lm = SCNMaterial()
        lm.lightingModel = .constant
        lm.diffuse.contents = NSColor.black
        lm.emission.contents = NSColor(srgbRed: 1, green: 0.55, blue: 0.15, alpha: 1)
        lm.emission.intensity = 6
        lg.materials = [lm]
        laser.geometry = lg
        laser.isHidden = true
        laser.castsShadow = false
        scene.rootNode.addChildNode(laser)

        sparkPS.particleImage = DetailTex.shared.glow
        sparkPS.birthRate = 0
        sparkPS.particleLifeSpan = 0.5
        sparkPS.particleVelocity = 5
        sparkPS.particleVelocityVariation = 3
        sparkPS.spreadingAngle = 80
        sparkPS.particleSize = 0.18
        sparkPS.particleColor = NSColor(srgbRed: 1, green: 0.7, blue: 0.3, alpha: 1)
        sparkPS.blendMode = .additive
        sparkPS.isLightingEnabled = false
        sparks.addParticleSystem(sparkPS)
        scene.rootNode.addChildNode(sparks)

        warpPS.particleImage = DetailTex.shared.glow
        warpPS.birthRate = 0
        warpPS.emitterShape = SCNBox(width: 70, height: 70, length: 1, chamferRadius: 0)
        warpPS.birthLocation = .volume
        warpPS.emittingDirection = SCNVector3(0, 0, 1)
        warpPS.particleVelocity = 500
        warpPS.particleLifeSpan = 0.45
        warpPS.particleSize = 0.35
        warpPS.stretchFactor = 0.12
        warpPS.particleColor = NSColor(srgbRed: 0.7, green: 0.85, blue: 1, alpha: 1)
        warpPS.blendMode = .additive
        warpPS.isLightingEnabled = false
        warpPS.isLocal = true
        warpFX.simdPosition = V3(0, 0, -160)
        warpFX.addParticleSystem(warpPS)
        camNode.addChildNode(warpFX)

        let sr = SCNSphere(radius: 1); sr.segmentCount = 48
        let srm = SCNMaterial()
        srm.lightingModel = .constant
        srm.diffuse.contents = NSColor(srgbRed: 0.3, green: 0.9, blue: 1, alpha: 1)
        srm.blendMode = .add
        srm.isDoubleSided = true
        srm.writesToDepthBuffer = false
        srm.transparency = 0.25
        sr.materials = [srm]
        scanRing.geometry = sr
        scanRing.isHidden = true
        scanRing.castsShadow = false
        scene.rootNode.addChildNode(scanRing)

        ship = Ship(seed: galaxySeed)
        scene.rootNode.addChildNode(ship.node)

        let saved = env["SW_SHOT"] == nil || env["SW_SAVE"] != nil ? loadState() : nil
        let startIndex = saved?.systemIndex ?? Int(env["SW_SYSTEM"] ?? "0") ?? 0
        jumps = startIndex
        install(SystemBuild(spec: makeSystem(index: startIndex, galaxySeed: galaxySeed)))
        spawnOnPlanet(saved?.planetIndex ?? Int(env["SW_PLANET"] ?? "0") ?? 0)
        detailN = min(settings.defaultDetailChunks, settings.maxDetailChunks)
        if let st = saved { restore(st); visited.formUnion(st.visited) }
        if env["SW_DETAIL"] != nil { detailN = Int(env["SW_DETAIL"]!) ?? detailN }
        audio.musicRoot = sys.spec.musicRoot
        if env["SW_SHOT"] == nil { audio.start() }
        if env["SW_SHOT"] != nil { beginPlay() }
        pad.onConnect = { [weak self] name in
            self?.runOnRender {
                self?.hud.showCard("🎮 \(name.uppercased()) CONNECTED", "Left stick move · Right stick look · ✕ jump · R2 mine\n□ discover · △ scan / warp · ○ ship / land · OPTIONS pause", time: 6)
                self?.pad.rumble(0.6, 0.25)
            }
        }
        pad.onDisconnect = { [weak self] in self?.runOnRender { self?.hud.showCard("🎮 Controller disconnected", "Keyboard and mouse still work", time: 4) } }
        view.delegate = self
    }

    // MARK: - Jobs from background threads

    func runOnRender(_ f: @escaping () -> Void) { jobsLock.lock(); jobs.append(f); jobsLock.unlock() }
    private func runJobs() {
        jobsLock.lock(); let js = jobs; jobs.removeAll(); jobsLock.unlock()
        for j in js { j() }
    }

    // MARK: - Start / pause

    func beginPlay() {
        paused = false
        hud.hideTitle()
        if !started {
            started = true
            if let p = cur { arriveOn(p) }
        }
    }

    func pause() {
        saveAll()
        paused = true
        hud.showTitle(paused: started)
        input.clear()
        audio.thrust = 0; audio.laser = 0; audio.jet = 0
    }

    // MARK: - Systems

    func install(_ b: SystemBuild) {
        if sys != nil {
            saveCities()
            clearVoxels(); for (_, v) in voxWorlds where v.dirty { v.save() }; voxWorlds.removeAll()
            for (_, n) in cityNodes { n.removeFromParentNode() }
            for (_, n) in cityNear { n.removeFromParentNode() }
            cityNear.removeAll(); cityNearReady.removeAll(); cityNearBuilding.removeAll()
            cityNodes.removeAll(); cities.removeAll(); cityAcc.removeAll(); cityClock.removeAll(); cityStructDirty.removeAll(); pendingCityRange = nil
            for d in drones { d.node.removeFromParentNode(); d.beam.removeFromParentNode() }
            drones.removeAll()
            for h in haulers { h.removeFromParentNode() }
            haulers.removeAll()
        }
        if let old = sys { old.root.removeFromParentNode() }
        for c in creatures { c.node.removeFromParentNode() }
        creatures.removeAll()
        critPlanet = nil
        sys = b
        scene.rootNode.addChildNode(b.root)
        scene.background.contents = b.sky
        domeMat.setValue(SCNMaterialProperty(contents: b.sky), forKey: "starsTex")
        scene.lightingEnvironment.contents = b.sky
        scene.lightingEnvironment.intensity = 1.2
        sunLight.light?.color = nsColor(b.spec.sunColor)
        cur = planets.first
        audio.musicRoot = b.spec.musicRoot
        loadCities()
    }

    func findLand(_ p: PlanetObj, near d0: V3) -> V3 {
        var best = simd_normalize(d0)
        var r = RNG(seed: p.spec.seed ^ 0x51)
        for k in 0..<400 {
            let spread = Float(k) * 0.004
            let d = k == 0 ? best : simd_normalize(simd_normalize(d0) + r.dir() * spread)
            let h = p.height(d)
            if p.hasSea && h < p.spec.seaLevel + 2.5 { continue }
            var flat = true
            for (ox, oz) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1)] as [(Float, Float)] {
                let e: Float = 22 / p.R
                let hh = p.height(simd_normalize(d + V3(ox * e, 0, oz * e)))
                if abs(hh - h) > 3.5 || (p.hasSea && hh < p.spec.seaLevel + 1) { flat = false; break }
            }
            if !flat { continue }
            best = d
            break
        }
        return best
    }

    func spawnOnPlanet(_ idx: Int) {
        let p = planets[min(idx, planets.count - 1)]
        let toSun = simd_normalize(sys.sunPos - p.center)
        var side = simd_cross(toSun, V3(0, 1, 0))
        if simd_length(side) < 0.1 { side = V3(1, 0, 0) }
        side = simd_normalize(side)
        let d = findLand(p, near: simd_normalize(toSun * 0.75 + side * 0.66 + V3(0, 0.15, 0)))
        // ship lands right here; the player stands beside it
        var fwd = simd_cross(d, side)
        fwd = simd_normalize(fwd)
        parkShip(on: p, dir: d, fwd: fwd)
        let right = simd_cross(fwd, d)
        let pd = simd_normalize(p.center + d * p.surfR(d) + right * 14 - fwd * 9 - p.center)
        pPos = p.center + pd * (p.groundR(pd) + 1.7)
        pFwd = simd_normalize((sPos - pPos) - pd * simd_dot(sPos - pPos, pd))
        pFwd = simd_normalize(simd_normalize(pFwd) * 0.5 - right * 0.5 + fwd * 0.6)
        pPitch = -0.05
        mode = .walk
        cur = p
    }

    func parkShip(on p: PlanetObj, dir d: V3, fwd: V3) {
        sPos = p.center + d * (p.groundR(d) + Ship.legHeight)
        let f = simd_normalize(fwd - d * simd_dot(fwd, d))
        sQ = lookQuat(forward: f, up: d)
        shipPlanet = p
        ship.legs.isHidden = false
        ship.setThrust(0)
        sSpeed = 0
        ship.node.simdWorldPosition = sPos
        ship.node.simdWorldOrientation = sQ
    }

    func arriveOn(_ p: PlanetObj) {
        let key = "\(p.spec.seed)"
        if visited.contains(key) { return }
        visited.insert(key)
        finds += 1
        hud.showCard("\(p.spec.biome.emoji)  NEW PLANET: \(p.spec.name.uppercased())",
                     "\(p.spec.biome.label) world in the \(sys.spec.name) system\nWeather: \(p.spec.weather)\nPlants: \(p.spec.floraWord) · Animals: \(p.spec.faunaWord)", time: 6)
        audio.play(.discover)
    }

    // MARK: - Main loop

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime t: TimeInterval) {
        var dt = Float(t - lastTime)
        lastTime = t
        if dt <= 0 || dt > 0.05 { dt = 1.0 / 60 }
        if sys == nil { return }
        frame += 1
        if env["SW_FPS"] != nil {
            if frame == 60 { fpsStart = t }
            if frame == 360 { print(String(format: "avg fps %.1f", 300 / (t - fpsStart))) }
        }
        runJobs()
        var inp = input.snapshot()
        if let ps = pad.poll() {
            if ps.active { padUsed = 8 }
            if paused {
                if ps.hit.contains(.cross) || ps.hit.contains(.options) { beginPlay() }
            } else {
                mergePad(&inp, ps)
            }
        }
        padUsed = max(0, padUsed - 1.0 / 60)
        if inp.hit(Key.esc) && !paused { pause() }
        settings = SettingsStore.shared.current
        applyGraphics()
        if !paused {
            time += dt
            if !settings.worldTimePaused { gameTime += Double(dt) * settings.gameHoursPerRealMinute * 60 }
            erodeTimer -= dt
            if erodeTimer <= 0 { erodeTimer = 2; erodeNow() }
            saveTimer -= dt
            if saveTimer <= 0 { saveTimer = 20; saveAll() }
            if inp.hit(Key.lbracket) { cycleBrush(-1) }
            if inp.hit(Key.rbracket) { cycleBrush(1) }
            if inp.hit(Key.g) { cycleDetail() }
            if inp.hit(Key.p) { userShot() }
            if inp.hit(Key.b) { orderCity() }
            switch mode {
            case .walk: updateWalk(dt, inp)
            case .fly: updateFly(dt, inp)
            case .landing, .boarding: updateAnim(dt)
            case .warp: updateWarp(dt)
            case .title: break
            }
        }
        if mode == .walk || paused && mode == .walk { placeWalkCamera() }
        if let fc = freeCam {
            camNode.simdWorldPosition = fc.0
            camNode.simdWorldOrientation = lookQuat(forward: fc.1 - fc.0, up: fc.2)
        }
        pickCurrentPlanet()
        updateEnvironment(dt)
        updateChunks()
        updateVoxels()
        updateCity(dt)
        updateCreatures(dt)
        updateHUD(dt)
        updatePerf(dt)
        debugShot()
    }

    /// Turns controller buttons into the same actions as the keyboard.
    func mergePad(_ inp: inout Input.Snap, _ ps: Pad.State) {
        func key(_ b: Pad.Btn, _ k: UInt16) {
            if ps.down.contains(b) { inp.keys.insert(k) }
            if ps.hit.contains(b) { inp.pressed.insert(k) }
        }
        key(.cross, Key.space)
        key(.circle, Key.e)
        key(.square, Key.f)
        key(.triangle, Key.c)
        key(.triangle, Key.j)
        if ps.hit.contains(.options) { inp.pressed.insert(Key.esc) }
        if ps.down.contains(.l3) || ps.down.contains(.r1) || ps.down.contains(.l1) { inp.shift = true }
        inp.move = SIMD2<Float>(ps.lx, ps.ly)
        inp.look = SIMD2<Float>(ps.rx, ps.ry)
        if ps.hit.contains(.left) { inp.pressed.insert(Key.lbracket) }
        if ps.hit.contains(.right) { inp.pressed.insert(Key.rbracket) }
        if ps.hit.contains(.up) { inp.pressed.insert(Key.g) }
        if ps.hit.contains(.touchpad) { inp.pressed.insert(Key.b) }
        if mode == .walk {
            if ps.r2 > 0.3 { inp.lmb = true }
            if ps.l2 > 0.3 { inp.rmb = true }
        } else {
            inp.throttle = ps.r2 - ps.l2
        }
    }

    func applyGraphics() {
        let aa: SCNAntialiasingMode = settings.antialiasing >= 4 ? .multisampling4X : (settings.antialiasing >= 2 ? .multisampling2X : .none)
        if aa != appliedAA {
            appliedAA = aa
            DispatchQueue.main.async { self.view.antialiasingMode = aa }
        }
        if let l = sunLight.light {
            if l.castsShadow != settings.shadows { l.castsShadow = settings.shadows }
            let q = max(0, min(2, settings.shadowQuality))
            let size = CGFloat([1024, 2048, 4096][q]), casc = [1, 2, 3][q]
            if l.shadowMapSize.width != size || l.shadowCascadeCount != casc {
                l.shadowMapSize = CGSize(width: size, height: size)
                l.shadowCascadeCount = casc
            }
        }
        let fps = [30, 60, 120].contains(settings.maxFPS) ? settings.maxFPS : 60
        let scale = max(0.5, min(1.0, settings.renderScale))
        if fps != appliedFPS || scale != appliedScale {
            appliedFPS = fps; appliedScale = scale
            DispatchQueue.main.async {
                self.view.preferredFramesPerSecond = fps
                self.view.renderScale = CGFloat(scale)
            }
        }
    }

    func pickCurrentPlanet() {
        let p = focusPos()
        var best: PlanetObj? = nil
        var bd = Float.greatestFiniteMagnitude
        for pl in planets {
            let d = simd_distance(p, pl.center) - pl.R
            if d < bd { bd = d; best = pl }
        }
        cur = best
    }

    func focusPos() -> V3 { mode == .walk ? pPos : sPos }

    // MARK: Walking

    func updateWalk(_ dt: Float, _ inp: Input.Snap) {
        guard let p = cur else { return }
        let up = simd_normalize(pPos - p.center)
        let sens: Float = 0.0022
        pFwd = simd_quatf(angle: -inp.mdx * sens - inp.look.x * 2.6 * dt, axis: up).act(pFwd)
        pPitch = max(-1.45, min(1.45, pPitch - inp.mdy * sens + inp.look.y * 1.8 * dt))
        if inp.down(Key.left) { pFwd = simd_quatf(angle: dt * 1.8, axis: up).act(pFwd) }
        if inp.down(Key.right) { pFwd = simd_quatf(angle: -dt * 1.8, axis: up).act(pFwd) }
        pFwd = simd_normalize(pFwd - up * simd_dot(pFwd, up))
        let right = simd_cross(pFwd, up)
        var mv = V3.zero
        if inp.down(Key.w) || inp.down(Key.up) { mv += pFwd }
        if inp.down(Key.s) || inp.down(Key.down) { mv -= pFwd }
        if inp.down(Key.d) { mv += right }
        if inp.down(Key.a) { mv -= right }
        mv += pFwd * inp.move.y + right * inp.move.x
        let dist = simd_length(pPos - p.center)
        let swimming = p.hasSea && !p.spec.lavaSea && p.surfR(up) < p.seaR - 0.6
        var speed: Float = inp.shift ? 12 : 6.5
        if swimming { speed = 4 }
        if simd_length(mv) > 0.01 {
            let old = pPos
            pPos += simd_normalize(mv) * min(1, simd_length(mv)) * speed * dt
            walkPhase += dt * speed * 1.4
            // in the block area: walls taller than a step stop you
            if insideCut(pPos) && insideCut(old) {
                let feet = simd_length(old - p.center) - 1.7
                if voxGround(pPos) - feet > 0.55 || headBlocked(pPos) { pPos = old }
            }
        }
        // jump + jetpack
        audio.jet = 0
        if inp.hit(Key.space) && grounded { pVUp = 6.5 }
        if inp.down(Key.space) && !grounded && jet > 0 {
            pVUp += 24 * dt
            pVUp = min(pVUp, 11)
            jet = max(0, jet - dt * 0.45)
            audio.jet = 1
        }
        pVUp -= 13 * dt
        pPos += up * pVUp * dt
        let nup = simd_normalize(pPos - p.center)
        let onBlocks = insideCut(pPos)
        var floor = onBlocks ? voxGround(pPos) + 1.7 : p.surfR(nup) + 1.7
        if p.hasSea {
            if p.spec.lavaSea {
                if p.surfR(nup) < p.seaR {
                    floor = p.seaR + 1.7
                    if simd_length(pPos - p.center) <= floor + 0.05 {
                        pVUp = 9
                        audio.play(.hot)
                        pad.rumble(0.8, 0.2)
                        promptText = "🔥 Hot hot hot! Stay off the lava!"
                    }
                }
            } else if !onBlocks || p.surfR(nup) < p.seaR - 0.3 {
                floor = max(floor, p.seaR + 0.5)
            }
        }
        if simd_length(pPos - p.center) <= floor {
            pPos = p.center + nup * floor
            if pVUp < 0 { pVUp = 0 }
            grounded = true
            jet = min(1, jet + dt * 0.6)
        } else {
            grounded = simd_length(pPos - p.center) < floor + 0.15
        }
        _ = dist

        aimAndAct(dt, inp)

        // board the ship
        if simd_distance(pPos, sPos) < 13 {
            promptText = "Press E to get in your ship 🚀"
            if inp.hit(Key.e) { board() }
        }
        if inp.hit(Key.c) { scan() }
    }

    func placeWalkCamera() {
        guard let p = cur else { return }
        let up = simd_normalize(pPos - p.center)
        let f = pFwd * cos(pPitch) + up * sin(pPitch)
        let bob = grounded ? sin(walkPhase * 2) * 0.05 : 0
        camNode.simdWorldPosition = pPos + up * bob
        camNode.simdWorldOrientation = lookQuat(forward: f, up: up)
        camNode.camera?.zNear = 0.1
        tool.isHidden = false
        tool.simdPosition = V3(0.3, -0.27 + sin(walkPhase) * 0.01, -0.75)
    }

    func aimAndAct(_ dt: Float, _ inp: Input.Snap) {
        let from = camNode.simdWorldPosition
        let fwd = simd_normalize(camNode.simdWorldTransform.columns.2.xyz * -1)
        let to = from + fwd * 60
        aim = nil
        let hits = scene.rootNode.hitTestWithSegment(from: SCNVector3(from), to: SCNVector3(to), options: [
            SCNHitTestOption.categoryBitMask.rawValue: CAT_MINE | CAT_CRIT,
            SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.closest.rawValue,
            SCNHitTestOption.ignoreHiddenNodes.rawValue: true,
        ])
        if let h = hits.first {
            var n: SCNNode? = h.node
            while let c = n, c.name == nil || !(c.name!.hasPrefix("mine|") || c.name!.hasPrefix("crit|")) { n = c.parent }
            if let root = n, let name = root.name {
                let parts = name.split(separator: "|").map(String.init)
                let wp = V3(h.worldCoordinates)
                aim = (root, parts[0], parts.count > 1 ? parts[1] : "", wp, simd_distance(from, wp))
            }
        }
        var laserOn = false
        if let a = aim, a.kind == "crit", let p = cur, let idx = Int(a.key), idx < p.species.count {
            let sp = p.species[idx]
            if discovered.contains(sp.key) {
                promptText = "\(sp.name) · \(sp.temper)"
            } else {
                promptText = "Press F to discover this creature!"
                if inp.hit(Key.f) || autoF { discover(sp, at: a.node) }
            }
        } else if let a = aim, a.kind == "mine", a.dist < 40 {
            let parts = a.node.name!.split(separator: "|").map(String.init)
            let kind = parts.count > 2 ? parts[2] : "rock"
            if !inp.lmb {
                promptText = kind == "crystal" ? "💎 Star crystal! Hold click to mine it" : (kind == "pod" ? "Hold click to collect this glowing pod" : "Hold click to mine this rock")
            }
        }
        let mineDist: Float? = (aim != nil && aim!.dist < 40) ? aim!.dist : nil
        let voxEnd = voxelTools(dt, inp, from: from, fwd: fwd, minableDist: mineDist)
        if inp.rmb { laserOn = true }
        if inp.lmb {
            laserOn = true
            var end = from + fwd * 30
            if let ve = voxEnd {
                end = ve
                sparks.simdWorldPosition = ve
                sparkPS.birthRate = 160
            } else if let a = aim, a.kind == "mine", a.dist < 40 {
                end = a.point
                let parts = a.node.name!.split(separator: "|").map(String.init)
                let key = parts[1]
                let kind = parts.count > 2 ? parts[2] : "rock"
                var hp = health[key] ?? 1
                hp -= dt * (kind == "crystal" ? 0.7 : (kind == "pod" ? 1.6 : 1.1))
                health[key] = hp
                let base = a.node.presentation.simdScale.x
                if hp <= 0 {
                    a.node.removeFromParentNode()
                    mined.insert(key)
                    health[key] = nil
                    reward(kind)
                } else {
                    let s0 = base / max(0.35, (0.35 + 0.65 * (hp + dt)))
                    a.node.simdScale = V3(repeating: s0 * (0.35 + 0.65 * hp))
                }
                sparks.simdWorldPosition = a.point
                sparkPS.birthRate = 140
                pad.rumble(0.3, 0.1, sharp: 0.9)
            } else {
                sparkPS.birthRate = 0
            }
            let tip = toolTip.simdWorldPosition
            let v = end - tip
            let len = simd_length(v)
            laser.isHidden = false
            laser.simdWorldPosition = tip + v * 0.5
            laser.simdWorldOrientation = upQuat(v / max(len, 0.001))
            laser.simdScale = V3(1, len, 1)
        } else {
            laser.isHidden = true
            sparkPS.birthRate = 0
        }
        audio.laser = laserOn ? 1 : 0
    }

    func reward(_ kind: String) {
        switch kind {
        case "crystal":
            crystals += 1
            audio.play(.crystal)
            pad.rumble(1.0, 0.45, sharp: 0.7)
            hud.showCard("💎 STAR CRYSTAL!", "You now have \(crystals) star crystal\(crystals == 1 ? "" : "s").\nGet in your ship, fly up into space and press J to warp to a new star!", time: 5)
        case "pod":
            bio += 3
            audio.play(.pickup)
            pad.rumble(0.5, 0.15)
        default:
            stone += 4
            audio.play(.pickup)
            pad.rumble(0.5, 0.15)
        }
    }

    func discover(_ sp: Species, at node: SCNNode) {
        discovered.insert(sp.key)
        finds += 1
        audio.play(.discover)
        pad.rumble(0.7, 0.3, sharp: 0.8)
        hud.showCard("🐾 NEW CREATURE: \(sp.name.uppercased())",
                     "Found on \(cur?.spec.name ?? "?")\nMood: \(sp.temper) · Favourite food: \(sp.diet)\nSize: \(sp.size < 1 ? "Tiny" : (sp.size < 2 ? "Medium" : "Huge")) · \(sp.hover ? "Floats in the air" : "\(sp.legs) legs")", time: 5)
        // a little burst of sparkles
        let ps = SCNParticleSystem()
        ps.particleImage = DetailTex.shared.glow
        ps.birthRate = 400
        ps.emissionDuration = 0.15
        ps.loops = false
        ps.particleLifeSpan = 1.2
        ps.particleVelocity = 4
        ps.spreadingAngle = 180
        ps.particleSize = 0.25
        ps.particleColor = NSColor(srgbRed: 1, green: 0.5, blue: 0.8, alpha: 1)
        ps.particleColorVariation = SCNVector4(0.3, 0.2, 0, 0)
        ps.blendMode = .additive
        ps.isLightingEnabled = false
        ps.acceleration = SCNVector3(0, 1, 0)
        let n = SCNNode()
        n.simdWorldPosition = node.simdWorldPosition + simd_normalize(node.simdWorldPosition - (cur?.center ?? .zero)) * sp.bodyY * 1.5
        n.addParticleSystem(ps)
        scene.rootNode.addChildNode(n)
        n.runAction(.sequence([.wait(duration: 2.5), .removeFromParentNode()]))
    }

    func scan() {
        scanT = 8
        audio.play(.scan)
        scanRing.isHidden = false
        scanRing.simdWorldPosition = pPos
        scanRing.simdScale = V3(repeating: 1)
        scanRing.opacity = 1
        scanRing.removeAllActions()
        scanRing.runAction(.group([.customAction(duration: 1.6) { n, e in
            let k = Float(e) / 1.6
            n.simdScale = V3(repeating: 1 + k * 250)
            n.opacity = CGFloat(1 - k)
        }]))
    }

    func board() {
        mode = .boarding
        audio.play(.board)
        pad.rumble(0.45, 1.2, sharp: 0.1)
        laser.isHidden = true
        sparkPS.birthRate = 0
        audio.laser = 0
        tool.isHidden = true
        let up = simd_normalize(sPos - (shipPlanet?.center ?? .zero))
        anim = (0, 1.8, sPos, sPos + up * 16, sQ, sQ)
        camQ = sQ
        ship.legs.isHidden = true
        ship.setThrust(0.4)
    }

    // MARK: Flying

    func updateFly(_ dt: Float, _ inp: Input.Snap) {
        tool.isHidden = true
        guard let p = cur else { return }
        let rel = sPos - p.center
        let up = simd_normalize(rel)
        let ground = p.groundR(up)
        let alt = simd_length(rel) - ground
        let inAtmo = alt < 450
        let s: Float = 0.0022
        let yaw = max(-0.06, min(0.06, -inp.mdx * s - inp.move.x * 1.3 * dt))
        let pitch = max(-0.06, min(0.06, -inp.mdy * s + inp.move.y * 1.1 * dt))
        var roll: Float = -inp.look.x * 1.8 * dt
        if inp.down(Key.a) || inp.down(Key.left) { roll += dt * 1.6 }
        if inp.down(Key.d) || inp.down(Key.right) { roll -= dt * 1.6 }
        sQ = simd_normalize(sQ * simd_quatf(angle: yaw, axis: V3(0, 1, 0)) * simd_quatf(angle: pitch, axis: V3(1, 0, 0)) * simd_quatf(angle: roll, axis: V3(0, 0, 1)))
        // gently level the wings when near a planet
        if roll == 0 && alt < 1500 {
            let r = sQ.act(V3(1, 0, 0))
            let err = simd_dot(r, up)
            sQ = simd_normalize(sQ * simd_quatf(angle: -err * dt * 1.4, axis: V3(0, 0, 1)))
        }
        let fwd = sQ.act(V3(0, 0, -1))
        let baseMax: Float = inAtmo ? 160 : 650
        var boostMax: Float = inAtmo ? 320 : 4000
        if !inAtmo { boostMax = min(boostMax, max(400, alt * 1.6)) }
        let boosting = inp.shift
        if inp.down(Key.w) || inp.down(Key.up) { sSpeed += (inAtmo ? 70 : 220) * dt }
        if inp.down(Key.s) || inp.down(Key.down) { sSpeed -= (inAtmo ? 90 : 300) * dt }
        if inp.throttle > 0 { sSpeed += (inAtmo ? 70 : 220) * inp.throttle * dt }
        if inp.throttle < 0 { sSpeed += (inAtmo ? 90 : 300) * inp.throttle * dt }
        if boosting {
            sSpeed += (boostMax - sSpeed) * min(1, dt * 1.5)
        } else if sSpeed > baseMax {
            sSpeed += (baseMax - sSpeed) * min(1, dt * 1.2)
        }
        sSpeed = max(0, sSpeed)
        // automatic brakes close to the ground, so nobody smashes into a planet
        let descending = simd_dot(fwd, up) < -0.2
        if descending && alt < 400 { sSpeed = min(sSpeed, 25 + alt * 0.45) }
        sPos += fwd * sSpeed * dt
        // hover hold: if slow in the atmosphere, don't sink
        let nrel = sPos - p.center
        let nup = simd_normalize(nrel)
        let floor = p.groundR(nup) + 3.5
        if simd_length(nrel) < floor {
            sPos = p.center + nup * floor
            if sSpeed > 30 { audio.play(.bump); pad.rumble(0.9, 0.2) }
            sSpeed *= 0.5
            // tip the nose up
            sQ = simd_normalize(sQ * simd_quatf(angle: 0.02, axis: V3(1, 0, 0)))
        }
        ship.node.simdWorldPosition = sPos
        ship.node.simdWorldOrientation = sQ
        let thrust = clamp01(sSpeed / 600) * 0.7 + (boosting ? 0.3 : 0)
        ship.setThrust(max(0.04, thrust))
        audio.thrust = 0.35 + thrust * 0.65
        audio.boost = boosting ? 1 : 0
        if boosting { pad.rumble(0.22, 0.1, sharp: 0.1) }
        warpPS.birthRate = sSpeed > 900 ? CGFloat(min(600, (sSpeed - 900) * 0.4)) : 0
        warpPS.particleVelocity = CGFloat(300 + sSpeed * 0.15)
        placeChaseCamera(dt)

        // prompts and actions
        if alt < 90 {
            if p.hasSea && p.surfR(up) < p.seaR + 1 {
                promptText = "Can't land on \(p.spec.lavaSea ? "lava" : "water"), find some land!"
            } else {
                promptText = "Press E to land"
                if inp.hit(Key.e) { startLanding(p) }
            }
        } else if alt > 1200 {
            promptText = crystals > 0 ? "Press J to warp to a new star system 🌌" : "Find a 💎 star crystal to power the warp drive"
            if inp.hit(Key.j) {
                if crystals > 0 { startWarp() } else { audio.play(.error) }
            }
        } else if inp.hit(Key.j) {
            promptText = "Fly further out into space to warp"
            audio.play(.error)
        }
    }

    func placeChaseCamera(_ dt: Float) {
        camQ = simd_slerp(camQ, sQ, min(1, dt * 5))
        let off = V3(0, 3.4, 16 + min(sSpeed, 1500) * 0.004)
        var cp = sPos + camQ.act(off)
        if let p = cur {
            let rel = cp - p.center
            let d = simd_normalize(rel)
            let fl = p.groundR(d) + 1.5
            if simd_length(rel) < fl { cp = p.center + d * fl }
        }
        camNode.simdWorldPosition = cp
        let look = sPos + sQ.act(V3(0, 1.2, -10))
        camNode.simdWorldOrientation = lookQuat(forward: look - cp, up: camQ.act(V3(0, 1, 0)))
    }

    func startLanding(_ p: PlanetObj) {
        let up = simd_normalize(sPos - p.center)
        let d = findLand(p, near: up)
        let fwd0 = sQ.act(V3(0, 0, -1))
        let f = simd_normalize(fwd0 - d * simd_dot(fwd0, d))
        let toP = p.center + d * (p.groundR(d) + Ship.legHeight)
        anim = (0, 2.6, sPos, toP, sQ, lookQuat(forward: f, up: d))
        mode = .landing
        shipPlanet = p
        sSpeed = 0
    }

    func updateAnim(_ dt: Float) {
        guard var a = anim else { return }
        a.t += dt
        anim = a
        let k = smooth(0, 1, a.t / a.dur)
        sPos = a.fromP + (a.toP - a.fromP) * k
        sQ = simd_slerp(a.fromQ, a.toQ, k)
        ship.node.simdWorldPosition = sPos
        ship.node.simdWorldOrientation = sQ
        placeChaseCamera(dt)
        if mode == .landing {
            ship.setThrust(0.3 * (1 - k))
            audio.thrust = 0.4 * (1 - k)
            if k > 0.75 { ship.legs.isHidden = false }
        } else {
            ship.setThrust(0.3 + k * 0.4)
            audio.thrust = 0.3 + k * 0.4
        }
        if a.t >= a.dur {
            anim = nil
            if mode == .landing {
                audio.play(.land)
                pad.rumble(0.8, 0.35, sharp: 0.2)
                guard let p = shipPlanet else { return }
                let d = simd_normalize(sPos - p.center)
                let f = sQ.act(V3(0, 0, -1))
                let right = sQ.act(V3(1, 0, 0))
                let pd = simd_normalize(sPos + right * 12 + f * 2 - p.center)
                pPos = p.center + pd * (p.groundR(pd) + 1.7)
                pFwd = simd_normalize(f - d * simd_dot(f, d))
                pPitch = 0
                pVUp = 0
                mode = .walk
                audio.thrust = 0
                ship.setThrust(0)
                arriveOn(p)
            } else {
                mode = .fly
                sSpeed = 30
            }
        }
    }

    // MARK: Warp

    func startWarp() {
        crystals -= 1
        mode = .warp
        pad.rumble(0.5, 2.2, sharp: 0.1)
        warpT = 0
        swapped = false
        pending = nil
        audio.play(.warp)
        let next = sys.spec.index + 1
        generating = true
        DispatchQueue.global(qos: .userInitiated).async {
            let b = SystemBuild(spec: makeSystem(index: next, galaxySeed: self.galaxySeed))
            self.runOnRender { self.pending = b; self.generating = false }
        }
    }

    func updateWarp(_ dt: Float) {
        warpT += dt
        let fwd = sQ.act(V3(0, 0, -1))
        let k = min(1, warpT / 2.2)
        sSpeed = 600 + k * k * 9000
        sPos += fwd * sSpeed * dt * (swapped ? 0.05 : 1)
        ship.node.simdWorldPosition = sPos
        ship.node.simdWorldOrientation = sQ
        ship.setThrust(1)
        audio.thrust = 1
        warpPS.birthRate = swapped ? CGFloat(max(0, 900 * (1 - (warpT - 2.4) / 1.4))) : CGFloat(200 + k * 1200)
        warpPS.particleVelocity = CGFloat(500 + k * 2000)
        placeChaseCamera(dt)
        camNode.camera?.fieldOfView = CGFloat(70 + (swapped ? max(0, 1 - (warpT - 2.4)) : k) * 25)
        if !swapped {
            hud.white.alpha = CGFloat(smooth(1.6, 2.3, warpT))
            if warpT >= 2.3, let b = pending {
                install(b)
                pad.rumble(1.0, 0.7, sharp: 0.3)
                swapped = true
                warpT = 2.4
                jumps += 1
                let p = planets[0]
                let d = simd_normalize(simd_normalize(sys.sunPos - p.center) + V3(0.3, 0.25, 0.2))
                sPos = p.center + d * p.R * 3.4
                sQ = lookQuat(forward: p.center - sPos, up: V3(0, 1, 0))
                camQ = sQ
                hud.showCard("🌌 WELCOME TO THE \(sys.spec.name.uppercased()) SYSTEM",
                             "\(planets.count) planets to explore · Star system #\(jumps + 1)\nFly to a planet and press E to land", time: 6)
            }
        } else {
            hud.white.alpha = CGFloat(1 - smooth(2.4, 3.4, warpT))
            if warpT > 4 {
                mode = .fly
                sSpeed = 220
                hud.white.alpha = 0
                camNode.camera?.fieldOfView = 70
            }
        }
    }

    // MARK: - Light, sky and fog

    func updateEnvironment(_ dt: Float) {
        let camP = camNode.simdWorldPosition
        dome.simdWorldPosition = camP
        dome.isHidden = env["SW_NODOME"] != nil
        let sunDir = simd_normalize(sys.sunPos - camP)
        sunLight.simdWorldOrientation = lookQuat(forward: -sunDir, up: abs(sunDir.y) > 0.9 ? V3(1, 0, 0) : V3(0, 1, 0))
        sunLight.simdWorldPosition = camP
        guard let p = cur else { return }
        let rel = camP - p.center
        let dist = simd_length(rel)
        let up = rel / dist
        let alt = dist - p.R
        let atmoTop: Float = 420
        let dens = p.spec.atmo * (1 - smooth(0, atmoTop, alt))
        let su = simd_dot(up, sunDir)
        let day = smooth(-0.2, 0.2, su)
        setV4(domeMat, "sunDir", V4(sunDir.x, sunDir.y, sunDir.z, 0))
        setV4(domeMat, "upDir", V4(up.x, up.y, up.z, 0))
        setV4(domeMat, "skyCol", V4(p.spec.sky.x, p.spec.sky.y, p.spec.sky.z, 1))
        setV4(domeMat, "horizonCol", V4(p.spec.horizon.x, p.spec.horizon.y, p.spec.horizon.z, 1))
        setV4(domeMat, "params", V4(dens, 0, 0, 0))

        let night = p.spec.horizon * 0.05
        var fogC = mix3(night, p.spec.horizon * 0.95, day)
        let sunset = clamp01(1 - abs(su) * 3) * dens
        fogC = mix3(fogC, V3(0.95, 0.55, 0.35), sunset * 0.35)
        let fogEnd = p.spec.fogEnd * (1 + max(0, alt) / 120)
        let curParams = V4(30, fogEnd, dens * 0.92, 0)
        let curColor = V4(fogC.x, fogC.y, fogC.z, 1)
        let skyFade = V4(0, 1, dens * day * 0.8, 0)
        let skyC = mix3(p.spec.sky, p.spec.horizon, 0.5) * day
        let skyColor = V4(skyC.x, skyC.y, skyC.z, 1)
        for pl in planets {
            let isCur = pl === p
            let fc = isCur ? curColor : skyColor
            let fp = isCur ? curParams : skyFade
            for m in pl.mats { setV4(m, "fogColor", fc); setV4(m, "fogParams", fp) }
            for (_, c) in pl.chunks { for m in c.mats { setV4(m, "fogColor", fc); setV4(m, "fogParams", fp) } }
            if let am = pl.atmoMat {
                let sw = simd_normalize(sys.sunPos - pl.center)
                setV4(am, "sunW", V4(sw.x, sw.y, sw.z, 0))
            }
            if let wm = pl.waterMat, !pl.spec.lavaSea {
                let sk = mix3(pl.spec.horizon, pl.spec.sky, 0.3) * (isCur ? max(0.08, day) : 1)
                setV4(wm, "skyTint", V4(sk.x, sk.y, sk.z, 0.75))
                let tt = time * 0.004
                wm.normal.contentsTransform = SCNMatrix4Mult(SCNMatrix4MakeScale(220, 110, 1), SCNMatrix4MakeTranslation(CGFloat(tt), CGFloat(tt * 0.7), 0))
            }
            if let cn = pl.cloudNode {
                cn.simdEulerAngles = V3(0, time * 0.003, 0)
                // thin the clouds out when you fly right through them
                let cr = pl.R + pl.spec.ampMount + 45
                let gap = abs(simd_distance(camP, pl.center) - cr)
                cn.opacity = CGFloat(0.25 + 0.75 * smooth(10, 160, gap))
            }
        }
        for m in sys.otherMats { setV4(m, "fogColor", skyColor); setV4(m, "fogParams", skyFade) }
        for m in ship.mats { setV4(m, "fogColor", curColor); setV4(m, "fogParams", curParams) }

        // sunlight and sky light
        var sunC = sys.spec.sunColor
        sunC = mix3(sunC, sunC * V3(1, 0.62, 0.4), sunset * 0.8)
        sunLight.light?.color = nsColor(sunC)
        sunLight.light?.intensity = CGFloat(1500 * (dens > 0.05 ? smooth(-0.12, 0.08, su) : 1) + 0)
        let ambC = mix3(V3(0.35, 0.4, 0.55), p.spec.sky, dens)
        ambLight.light?.color = nsColor(ambC)
        ambLight.light?.intensity = CGFloat(110 + 420 * dens * day + 40 * dens)
        scene.lightingEnvironment.intensity = CGFloat(0.6 + 0.8 * dens * day)
        // controller light bar follows what's going on
        var lc: V3
        switch mode {
        case .warp: lc = mix3(V3(0.3, 0.5, 1), V3(1, 1, 1), 0.5 + 0.5 * sin(time * 12))
        case .fly, .landing, .boarding: lc = dens > 0.1 ? p.spec.sky : V3(0.1, 0.7, 1)
        default: lc = laser.isHidden ? mix3(p.spec.sky, p.spec.low, 0.3) * max(0.25, day) : V3(1, 0.45, 0.05)
        }
        pad.light(simd_clamp(lc, V3(repeating: 0), V3(repeating: 1)))
        updateCityLights(day: day)
        audio.wind = mode == .walk ? 0.4 * dens * (0.5 + 0.5 * day) : (mode == .fly ? 0.3 * dens : 0)
    }

    // MARK: - Plants, rocks and creatures around you

    func updateChunks() {
        guard let p = cur else { return }
        let fp = focusPos()
        let local = fp - p.center
        let alt = simd_length(local) - p.R
        for other in planets where other !== p && !other.chunks.isEmpty {
            for (_, c) in other.chunks { c.decor?.removeFromParentNode(); c.minables.forEach { $0.removeFromParentNode() } }
            other.chunks.removeAll()
        }
        if alt > 700 {
            if !p.chunks.isEmpty {
                for (_, c) in p.chunks { c.decor?.removeFromParentNode(); c.minables.forEach { $0.removeFromParentNode() } }
                p.chunks.removeAll()
            }
            return
        }
        let wanted = p.wantedChunks(near: local, radius: 260)
        let keep = Set(wanted.map { $0.0 })
        for (k, c) in p.chunks where !keep.contains(k) {
            c.decor?.removeFromParentNode()
            c.minables.forEach { $0.removeFromParentNode() }
            p.chunks[k] = nil
        }
        let missing = wanted.filter { p.chunks[$0.0] == nil && !p.building.contains($0.0) }.sorted { $0.1 < $1.1 }
        for (k, _) in missing.prefix(max(0, 6 - buildsInFlight)) {
            p.building.insert(k)
            buildsInFlight += 1
            let minedNow = mined
            buildQ.async {
                let c = p.buildChunk(k, mined: minedNow)
                self.runOnRender {
                    self.buildsInFlight -= 1
                    p.building.remove(k)
                    guard self.cur === p else { return }
                    if let d = c.decor { p.node.addChildNode(d) }
                    for m in c.minables where !self.mined.contains(self.keyOf(m)) { p.node.addChildNode(m) }
                    p.chunks[k] = c
                }
            }
        }
    }

    func keyOf(_ n: SCNNode) -> String {
        guard let nm = n.name else { return "" }
        let parts = nm.split(separator: "|")
        return parts.count > 1 ? String(parts[1]) : ""
    }

    func updateCreatures(_ dt: Float) {
        guard let p = cur else { return }
        let fp = focusPos()
        let local = fp - p.center
        let alt = simd_length(local) - p.R
        if critPlanet !== p || alt > 500 {
            for c in creatures { c.node.removeFromParentNode() }
            creatures.removeAll()
            critPlanet = alt > 500 ? nil : p
            if alt > 500 { return }
        }
        creatures.removeAll { c in
            if simd_distance(c.local, local) > 230 { c.node.removeFromParentNode(); return true }
            return false
        }
        var tries = 0
        while creatures.count < p.spec.fauna && tries < 6 {
            tries += 1
            let up = simd_normalize(local)
            let tdir = simd_normalize(simd_cross(up, rng.dir()))
            let dist = started ? rng.range(70, 170) : rng.range(14, 120)
            let d = simd_normalize(up + tdir * dist / p.R)
            let si = rng.chance(0.5) ? 0 : (rng.chance(0.6) ? 1 : 2)
            if !p.species[si].hover && p.hasSea && p.surfR(d) < p.seaR + 0.5 { continue }
            let c = Creature(planet: p, species: si, local: d * p.surfR(d), r: &rng)
            scene.rootNode.addChildNode(c.node)
            creatures.append(c)
        }
        let pl: V3? = mode == .walk ? pPos - p.center : nil
        for c in creatures { c.update(dt, player: pl, r: &rng, time: time) }
    }

    func allMats(_ n: SCNNode) -> [SCNMaterial] { var m: [SCNMaterial] = []; allMaterials(n, into: &m); return m }

    // MARK: - HUD

    func updateHUD(_ dt: Float) {
        scanT = max(0, scanT - dt)
        if !paused {
            let p = cur
            var info = "☀️ \(sys.spec.name) system"
            if let p = p {
                info += "\n\(p.spec.biome.emoji) \(p.spec.name) · \(p.spec.biome.label)"
                if mode == .walk { info += "\n🌡️ \(p.spec.weather)" }
            }
            hud.info.text = info
            let bt = blocks.values.reduce(0, +)
            hud.inv.text = "💎 Star crystals: \(crystals)\n🪨 Stone: \(stone)\n🌱 Bio: \(bio)\n🧱 Blocks: \(bt)\n🔭 Discoveries: \(finds)\n⭐ Builder level \(level)"
            switch mode {
            case .walk:
                hud.hint.text = padUsed > 0
                    ? "🎮 L-stick walk · R-stick look · ✕ jump · R1 run · R2 dig · L2 build · ◀▶ brush · ▲ detail · touchpad city · □ discover · △ scan · ○ ship"
                    : "WASD walk · Shift run · Space jump · Click dig · Right-click build · [ ] brush · G detail · B robot city · F discover · C scan · E ship · Cmd+, admin"
                hud.stats.text = ""
                hud.jetBG.isHidden = false; hud.jetBar.isHidden = false
                hud.jetBar.xScale = CGFloat(max(0.001, jet))
                hud.cross.isHidden = false
            case .fly, .landing, .boarding, .warp:
                hud.hint.text = padUsed > 0
                    ? "🎮 L-stick steer · R-stick roll · R2 faster · L2 slower · R1 boost · ○ land · △ warp · OPTIONS pause"
                    : "Mouse steer · W/S speed · Shift boost · A/D roll · E land · J warp · Esc pause"
                if let p = p {
                    let alt = simd_distance(sPos, p.center) - p.groundR(simd_normalize(sPos - p.center))
                    hud.stats.text = "SPEED \(Int(sSpeed))   ·   HEIGHT \(alt > 2000 ? String(format: "%.1fk", alt / 1000) : String(Int(alt)))"
                }
                hud.jetBG.isHidden = true; hud.jetBar.isHidden = true
                hud.cross.isHidden = mode != .fly
            case .title:
                break
            }
            hud.prompt.text = promptText
        } else {
            hud.prompt.text = ""
        }
        promptText = ""
        hud.update(dt)
        if paused { return }

        // markers on screen
        let size = view.bounds.size
        func mark(_ w: V3, _ text: String, _ c: NSColor) {
            let pr = view.projectPoint(SCNVector3(w))
            if pr.z <= 0 || pr.z >= 1 { return }
            let x = CGFloat(pr.x), y = CGFloat(pr.y)
            if x < 0 || y < 0 || x > size.width || y > size.height { return }
            let fw = camNode.simdWorldTransform.columns.2
            if simd_dot(V3(fw.x, fw.y, fw.z), w - camNode.simdWorldPosition) > 0 { return }
            hud.marker(text, at: CGPoint(x: x, y: y), color: c)
        }
        func fmt(_ d: Float) -> String { d >= 1000 ? String(format: "%.1f km", d / 1000) : "\(Int(d)) m" }
        if mode == .walk {
            let ds = simd_distance(pPos, sPos)
            if ds > 18 { mark(sPos + simd_normalize(sPos - (cur?.center ?? .zero)) * 4, "🚀 Ship · \(fmt(ds))", NSColor(srgbRed: 1, green: 0.85, blue: 0.4, alpha: 1)) }
            if scanT > 0, let p = cur {
                for (_, c) in p.chunks {
                    for m in c.minables where m.parent != nil && (m.name ?? "").hasSuffix("|crystal") {
                        let d = simd_distance(m.simdWorldPosition, pPos)
                        if d < 600 { mark(m.simdWorldPosition + simd_normalize(m.simdWorldPosition - p.center) * 3.5, "💎 \(fmt(d))", NSColor(srgbRed: 0.5, green: 0.95, blue: 1, alpha: 1)) }
                    }
                }
                for c in creatures {
                    let d = simd_distance(c.node.simdWorldPosition, pPos)
                    if d < 200 {
                        let known = discovered.contains(c.sp.key)
                        mark(c.node.simdWorldPosition + simd_normalize(c.local) * (c.sp.bodyY * 2 + 1), known ? "🐾 \(c.sp.name)" : "🐾 ???", NSColor(srgbRed: 1, green: 0.6, blue: 0.85, alpha: 1))
                    }
                }
            }
        } else if mode == .fly {
            for pl in planets {
                let d = simd_distance(sPos, pl.center) - pl.R
                if d > 600 && (pl !== cur || d > 2500) {
                    mark(pl.center, "\(pl.spec.biome.emoji) \(pl.spec.name) · \(fmt(d))", NSColor(white: 1, alpha: 0.9))
                }
            }
        }
    }

    // MARK: - Screenshot mode for testing

    func debugShot() {
        guard let path = env["SW_SHOT"], !shotDone else { return }
        let want = Int(env["SW_FRAMES"] ?? "150") ?? 150
        if frame == 2 { setupShot() }
        if frame < want || buildsInFlight > 0 || meshBuilding || !voxBuilding.isEmpty || !cityNearBuilding.isEmpty || farBuilding > 0 || futBuilding > 0 || (futPlan != nil && !futQueue.isEmpty) || (mode == .walk && cutCenter == nil && frame < want + 600) { return }
        shotDone = true
        if env["SW_SAVE"] != nil { started = true; saveAll() }
        DispatchQueue.main.async {
            let img = self.view.snapshot()
            if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            var dec = 0, mins = 0, kids = 0
            for (_, c) in self.cur?.chunks ?? [:] { if let d = c.decor { dec += 1; kids += d.childNodes.count + (d.geometry != nil ? 1 : 0); if d.parent == nil { kids -= 1000 } }; mins += c.minables.count }
            if let p = self.cur, let c = self.cities[ObjectIdentifier(p)] { let pl = c.toPlan(self.pPos - p.center); let d = simd_normalize(self.pPos - p.center); print("player plan", pl, "ground h", p.surfR(d) - c.Rp, "near", self.cityNear.count, self.cityNearReady.count, "far", self.cityNodes.count, "mode", self.mode, "cut", self.cutCenter as Any) }; if let v = self.vox { let st = v.stats; print("vox blocks=\(st.blocks) chunks=\(st.chunks) inv=\(self.blocks) gameTime=\(Int(self.gameTime))") }; let ps = self.pad.poll(); print("pad=\(self.pad.name ?? "none") dualshock=\(self.pad.isDualShock) sticks=\(ps.map { [$0.lx, $0.ly, $0.rx, $0.ry] } ?? [])"); print("stone=\(self.stone) bio=\(self.bio) crystals=\(self.crystals) finds=\(self.finds)"); print("shot saved \(path) chunks=\(self.cur?.chunks.count ?? 0) decor=\(dec) geo=\(kids) mins=\(mins) creatures=\(self.creatures.count)")
            exit(0)
        }
    }

    func setupShot() {
        let scn = env["SW_SCENE"] ?? "walk"
        if let j = env["SW_JUMP"], let d = Double(j) { gameTime += d * 86400; erodeNow() }
        if let y = env["SW_YAW"], let yf = Float(y), let p = cur {
            pFwd = simd_quatf(angle: yf, axis: simd_normalize(pPos - p.center)).act(pFwd)
        }
        if let pt = env["SW_PITCH"], let pf = Float(pt) { pPitch = pf }
        guard let p = cur else { return }
        switch scn {
        case "ship":
            let up = simd_normalize(pPos - p.center)
            pFwd = simd_normalize((sPos - pPos) - up * simd_dot(sPos - pPos, up))
            pPitch = -0.05
        case "fly":
            let up = simd_normalize(sPos - p.center)
            mode = .fly
            ship.legs.isHidden = true
            sPos += up * 45
            let f = sQ.act(V3(0, 0, -1))
            sQ = lookQuat(forward: f, up: up)
            camQ = sQ
            sSpeed = 60
        case "space":
            mode = .fly
            ship.legs.isHidden = true
            let d = simd_normalize(simd_normalize(sys.sunPos - p.center) + V3(0.4, 0.3, 0.2))
            sPos = p.center + d * p.R * 2.6
            let toward = simd_normalize(p.center - sPos)
            sQ = lookQuat(forward: simd_normalize(toward + V3(0.25, 0.0, 0.1)), up: V3(0, 1, 0))
            camQ = sQ
            sSpeed = 0
        case "warp":
            crystals = 1
            mode = .fly
            sPos = p.center + simd_normalize(sys.sunPos - p.center) * p.R * 3
            sQ = lookQuat(forward: p.center - sPos, up: V3(0, 1, 0)); camQ = sQ
            startWarp()
        case "creature":
            if let c = creatures.first {
                let up = simd_normalize(c.local)
                let side = simd_normalize(simd_cross(up, c.fwd))
                let lp = c.local + c.fwd * (4 + c.sp.size * 3) + side * 2
                let d = simd_normalize(lp)
                pPos = p.center + d * (p.groundR(d) + 1.7)
                let toC = c.node.simdWorldPosition - pPos
                pFwd = simd_normalize(toC - d * simd_dot(toC, d))
                pPitch = -0.15
            }
        case "city":
            orderCity()
            if let j = env["SW_CITYJUMP"], let d = Double(j) { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.jumpTime(days: d) } }
        case "dig":
            pPitch = -0.75
            if let b = env["SW_BRUSH"], let r = Float(b) { brushR = r }
            input.lmb = true
        case "build":
            pPitch = -0.6
            blocks[SOIL] = 5000
            input.rmb = true
        case "mine", "discover":
            // stand next to the nearest rock (or creature) and look at it
            var target: V3? = nil
            var best: Float = 1e9
            if scn == "mine" {
                for (_, c) in p.chunks { for m in c.minables where m.parent != nil {
                    let d = simd_distance(m.simdWorldPosition, pPos)
                    if d < best { best = d; target = m.simdWorldPosition }
                } }
            } else if let c = creatures.first { target = c.node.simdWorldPosition + simd_normalize(c.local) * c.sp.bodyY }
            if let tg = target {
                let up = simd_normalize(tg - p.center)
                let side = simd_normalize(simd_cross(up, V3(0.3, 0.9, 0.2)))
                let d = simd_normalize(tg + side * 6 - p.center)
                pPos = p.center + d * (p.groundR(d) + 1.7)
                let v = tg - pPos
                let u2 = simd_normalize(pPos - p.center)
                pFwd = simd_normalize(v - u2 * simd_dot(v, u2))
                pPitch = atan2(simd_dot(v, u2), simd_length(v - u2 * simd_dot(v, u2)))
                if scn == "mine" { input.lmb = true } else { autoF = true }
            }
        default: break
        }
    }
}

extension SIMD4 where Scalar == Float {
    var xyz: V3 { V3(x, y, z) }
}
