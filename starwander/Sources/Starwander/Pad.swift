import CoreHaptics
import Foundation
import GameController
import simd

/// PS4 DualShock 4 (and other game controllers) through Apple's GameController framework,
/// the same approach as the ps4 project's ds4.swift / DS4Viewer: sticks, triggers, buttons,
/// light bar colour and rumble via CoreHaptics. Works over Bluetooth or USB.
final class Pad {
    enum Btn: Hashable { case cross, circle, square, triangle, l1, r1, l3, r3, up, down, left, right, options, share, touchpad }

    struct State {
        var lx: Float = 0, ly: Float = 0, rx: Float = 0, ry: Float = 0
        var l2: Float = 0, r2: Float = 0
        var down: Set<Btn> = []
        var hit: Set<Btn> = []
        var active: Bool { !down.isEmpty || abs(lx) + abs(ly) + abs(rx) + abs(ry) + l2 + r2 > 0 }
    }

    private(set) var name: String?
    var isDualShock = false
    var onConnect: ((String) -> Void)?
    var onDisconnect: (() -> Void)?
    private var controller: GCController?
    private var engine: CHHapticEngine?
    private var prev: Set<Btn> = []
    private var lastLight = SIMD3<Float>(-1, -1, -1)
    private var lastLightTime = Date.distantPast
    private var rumbleUntil = Date.distantPast
    private let lock = NSLock()

    init() {
        GCController.shouldMonitorBackgroundEvents = true
        let center = NotificationCenter.default
        center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            if let c = note.object as? GCController { self?.attach(c) }
        }
        center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let self, let c = note.object as? GCController, c === self.controller else { return }
            self.lock.lock()
            self.controller = nil
            self.engine = nil
            self.name = nil
            self.lock.unlock()
            self.onDisconnect?()
            GCController.controllers().forEach(self.attach)
        }
        GCController.controllers().forEach(attach)
    }

    private func attach(_ c: GCController) {
        guard controller == nil, c.extendedGamepad != nil else { return }
        lock.lock()
        controller = c
        isDualShock = c.extendedGamepad is GCDualShockGamepad
        name = isDualShock ? "DualShock 4" : (c.vendorName ?? "Controller")
        engine = c.haptics?.createEngine(withLocality: .default)
        engine?.resetHandler = { [weak self] in try? self?.engine?.start() }
        try? engine?.start()
        lastLight = SIMD3<Float>(-1, -1, -1)
        lock.unlock()
        onConnect?(name ?? "Controller")
    }

    /// Read the controller once per frame. Returns nil when nothing is connected.
    func poll() -> State? {
        lock.lock()
        let c = controller
        lock.unlock()
        guard let pad = c?.extendedGamepad else { return nil }
        func dz(_ v: Float) -> Float {
            let d: Float = 0.14
            if abs(v) < d { return 0 }
            return (abs(v) - d) / (1 - d) * (v < 0 ? -1 : 1)
        }
        var s = State()
        s.lx = dz(pad.leftThumbstick.xAxis.value)
        s.ly = dz(pad.leftThumbstick.yAxis.value)
        s.rx = dz(pad.rightThumbstick.xAxis.value)
        s.ry = dz(pad.rightThumbstick.yAxis.value)
        s.l2 = pad.leftTrigger.value
        s.r2 = pad.rightTrigger.value
        let map: [(GCControllerButtonInput?, Btn)] = [
            (pad.buttonA, .cross), (pad.buttonB, .circle), (pad.buttonX, .square), (pad.buttonY, .triangle),
            (pad.leftShoulder, .l1), (pad.rightShoulder, .r1),
            (pad.leftThumbstickButton, .l3), (pad.rightThumbstickButton, .r3),
            (pad.dpad.up, .up), (pad.dpad.down, .down), (pad.dpad.left, .left), (pad.dpad.right, .right),
            (pad.buttonMenu, .options), (pad.buttonOptions, .share),
            ((pad as? GCDualShockGamepad)?.touchpadButton, .touchpad),
        ]
        for (b, k) in map where b?.isPressed == true { s.down.insert(k) }
        s.hit = s.down.subtracting(prev)
        prev = s.down
        return s
    }

    /// Light bar colour (0...1). Throttled so Bluetooth isn't flooded.
    func light(_ c: SIMD3<Float>) {
        guard let ctl = controller, let l = ctl.light else { return }
        let now = Date()
        if simd_distance(c, lastLight) < 0.04 || now.timeIntervalSince(lastLightTime) < 0.15 { return }
        lastLight = c
        lastLightTime = now
        DispatchQueue.main.async { l.color = GCColor(red: c.x, green: c.y, blue: c.z) }
    }

    /// A rumble. Short repeated calls (like while mining) are merged.
    func rumble(_ intensity: Float, _ duration: TimeInterval, sharp: Float = 0.3) {
        guard let engine = engine else { return }
        let now = Date()
        if now < rumbleUntil && duration < 0.2 { return }
        rumbleUntil = now.addingTimeInterval(duration * 0.8)
        let ev = CHHapticEvent(eventType: .hapticContinuous,
                               parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                                            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharp)],
                               relativeTime: 0, duration: duration)
        DispatchQueue.main.async {
            do {
                let p = try CHHapticPattern(events: [ev], parameters: [])
                try engine.makePlayer(with: p).start(atTime: CHHapticTimeImmediate)
            } catch {}
        }
    }
}
