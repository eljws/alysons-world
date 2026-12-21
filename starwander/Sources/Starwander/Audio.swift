import AVFoundation
import Foundation

/// Everything you hear is synthesised live: engine, wind, laser, music pad and little sound effects.
final class Audio {
    enum Sfx: Int { case pickup, crystal, discover, warp, land, bump, scan, error, board, hot }

    struct Voice { var kind: Sfx; var t: Double; var ph: Double; var ph2: Double }

    let engine = AVAudioEngine()
    var src: AVAudioSourceNode?
    // live controls (set from the game loop)
    var thrust: Float = 0
    var boost: Float = 0
    var wind: Float = 0
    var laser: Float = 0
    var jet: Float = 0
    var musicRoot: Float = 0
    var musicVol: Float = 1

    private var voices: [Voice] = []
    private var pending: [Sfx] = []
    private let lock = NSLock()
    private var sr: Double = 48000
    private var seed: UInt32 = 22222
    private var brown: Float = 0
    private var windLP: Float = 0
    private var windLP2: Float = 0
    private var engLP: Float = 0
    private var t: Double = 0
    private var ph = [Double](repeating: 0, count: 12)
    private var sm = (thrust: Float(0), wind: Float(0), laser: Float(0), jet: Float(0), boost: Float(0))

    func play(_ s: Sfx) {
        lock.lock(); pending.append(s); lock.unlock()
    }

    func start() {
        let out = engine.outputNode.inputFormat(forBus: 0)
        sr = out.sampleRate > 0 ? out.sampleRate : 48000
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2) else { return }
        let node = AVAudioSourceNode(format: fmt) { [unowned self] _, _, frames, abl -> OSStatus in
            self.render(Int(frames), abl)
            return noErr
        }
        src = node
        let reverb = AVAudioUnitReverb()
        reverb.loadFactoryPreset(.largeHall2)
        reverb.wetDryMix = 30
        engine.attach(node)
        engine.attach(reverb)
        engine.connect(node, to: reverb, format: fmt)
        engine.connect(reverb, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = 0.85
        do { try engine.start() } catch { print("audio failed: \(error)") }
    }

    @inline(__always) private func rnd() -> Float {
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
        return Float(seed) / Float(UInt32.max) * 2 - 1
    }

    private func render(_ n: Int, _ abl: UnsafeMutablePointer<AudioBufferList>) {
        if lock.try() {
            for p in pending { voices.append(Voice(kind: p, t: 0, ph: 0, ph2: 0)) }
            pending.removeAll()
            lock.unlock()
        }
        let bufs = UnsafeMutableAudioBufferListPointer(abl)
        guard let L = bufs[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let R = bufs.count > 1 ? bufs[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let dt = 1.0 / sr
        let twoPi = 2.0 * Double.pi
        // music chord (changes every 8 seconds)
        let chords: [[Float]] = [[0, 4, 7, 11], [5, 9, 12, 16], [-3, 0, 4, 7], [-5, -1, 2, 7]]
        for i in 0..<n {
            let k: Float = 0.0004
            sm.thrust += (thrust - sm.thrust) * k
            sm.wind += (wind - sm.wind) * k
            sm.laser += (laser - sm.laser) * k * 4
            sm.jet += (jet - sm.jet) * k * 3
            sm.boost += (boost - sm.boost) * k
            let w = rnd()
            brown = (brown + 0.02 * w) / 1.02
            var s: Float = 0

            // engine rumble + whine
            if sm.thrust > 0.001 {
                engLP += (brown * 3 - engLP) * 0.05
                let f = 45.0 + Double(sm.thrust) * 60 + Double(sm.boost) * 50
                ph[0] += twoPi * f * dt
                ph[1] += twoPi * (300 + Double(sm.thrust) * 500 + Double(sm.boost) * 400) * dt
                s += (engLP * 0.9 + Float(sin(ph[0])) * 0.25) * sm.thrust * 0.35
                s += Float(sin(ph[1])) * 0.012 * sm.thrust
                s += w * 0.03 * sm.boost
            }
            // wind
            if sm.wind > 0.001 {
                windLP += (w - windLP) * 0.02
                windLP2 += (windLP - windLP2) * 0.05
                let gust = 0.6 + 0.4 * Float(sin(t * 0.37) * sin(t * 0.91))
                s += windLP2 * 2.2 * sm.wind * gust
            }
            // mining laser
            if sm.laser > 0.001 {
                ph[2] += twoPi * 640 * dt
                ph[3] += twoPi * 33 * dt
                s += Float(sin(ph[2]) * (0.6 + 0.4 * sin(ph[3]))) * 0.06 * sm.laser + w * 0.025 * sm.laser
            }
            // jetpack hiss
            if sm.jet > 0.001 { s += windLP * 1.5 * sm.jet + w * 0.02 * sm.jet }

            // dreamy music pad
            let ci = Int(t / 8) % 4
            let local = t.truncatingRemainder(dividingBy: 8)
            let env = Float(min(1, local / 2.5) * min(1, (8 - local) / 2.5))
            var pad: Float = 0
            for (j, semi) in chords[ci].enumerated() {
                let f = 110.0 * pow(2.0, Double(semi + musicRoot) / 12.0) * (j == 0 ? 1 : 2)
                ph[4 + j] += twoPi * f * dt
                ph[8 + j] += twoPi * f * 1.004 * dt
                pad += Float(sin(ph[4 + j]) + sin(ph[8 + j])) * (j == 0 ? 0.6 : 0.35)
            }
            s += pad * 0.022 * env * musicVol

            // one-shot sound effects
            var vi = 0
            while vi < voices.count {
                var v = voices[vi]
                var o: Float = 0
                var dur = 1.0
                switch v.kind {
                case .pickup:
                    dur = 0.3
                    let f = v.t < 0.08 ? 880.0 : 1320.0
                    v.ph += twoPi * f * dt
                    o = Float(sin(v.ph)) * Float(exp(-v.t * 10)) * 0.18
                case .crystal:
                    dur = 1.2
                    let notes = [72.0, 76, 79, 84, 88]
                    let idx = min(4, Int(v.t / 0.09))
                    let f = 440 * pow(2, (notes[idx] - 69) / 12)
                    v.ph += twoPi * f * dt
                    o = Float(sin(v.ph) + 0.3 * sin(v.ph * 2)) * Float(exp(-(v.t - Double(idx) * 0.09) * 6)) * 0.12
                case .discover:
                    dur = 1.8
                    let notes = [67.0, 71, 74, 79, 83, 86]
                    let idx = min(5, Int(v.t / 0.12))
                    let f = 440 * pow(2, (notes[idx] - 69) / 12)
                    v.ph += twoPi * f * dt
                    v.ph2 += twoPi * f * 3 * dt
                    o = Float(sin(v.ph) + 0.2 * sin(v.ph2)) * Float(exp(-(v.t - Double(idx) * 0.12) * 4)) * 0.13
                case .warp:
                    dur = 4.5
                    let f = 60 + pow(min(v.t, 2.2) / 2.2, 2) * 1400
                    v.ph += twoPi * f * dt
                    let build = Float(min(1, v.t / 2.2))
                    o = Float(sin(v.ph)) * 0.08 * build * (v.t < 2.2 ? 1 : 0) + w * 0.12 * build * Float(v.t < 2.25 ? 1 : exp(-(v.t - 2.25) * 1.5))
                    if v.t > 2.2 {
                        v.ph2 += twoPi * 42 * dt
                        o += Float(sin(v.ph2)) * 0.45 * Float(exp(-(v.t - 2.2) * 1.6))
                    }
                case .land:
                    dur = 0.8
                    v.ph += twoPi * (70 - v.t * 40) * dt
                    o = Float(sin(v.ph)) * Float(exp(-v.t * 6)) * 0.4 + brown * 2 * Float(exp(-v.t * 5))
                case .bump:
                    dur = 0.4
                    v.ph += twoPi * 55 * dt
                    o = Float(sin(v.ph)) * Float(exp(-v.t * 10)) * 0.4 + w * 0.15 * Float(exp(-v.t * 14))
                case .scan:
                    dur = 1.6
                    let f = 500 + v.t.truncatingRemainder(dividingBy: 0.4) * 2500
                    v.ph += twoPi * f * dt
                    o = Float(sin(v.ph)) * Float(exp(-v.t.truncatingRemainder(dividingBy: 0.4) * 6)) * 0.07 * Float(1 - v.t / 1.6)
                case .error:
                    dur = 0.4
                    v.ph += twoPi * 150 * dt
                    o = (sin(v.ph) > 0 ? 1 : -1) * 0.05 * Float(v.t.truncatingRemainder(dividingBy: 0.2) < 0.13 ? 1 : 0)
                case .board:
                    dur = 1.4
                    windLP += 0
                    o = w * Float(sin(.pi * v.t / 1.4)) * 0.12
                    v.ph += twoPi * (200 + v.t * 300) * dt
                    o += Float(sin(v.ph)) * 0.03 * Float(sin(.pi * v.t / 1.4))
                case .hot:
                    dur = 0.6
                    o = w * 0.2 * Float(exp(-v.t * 5))
                }
                v.t += dt
                s += o
                if v.t > dur { voices.remove(at: vi) } else { voices[vi] = v; vi += 1 }
            }
            t += dt
            s = max(-1, min(1, s))
            L[i] = s
            R?[i] = s
        }
    }
}
