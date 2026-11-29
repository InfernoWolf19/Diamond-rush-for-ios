import Foundation

/// A small self-contained General-MIDI-ish software synthesizer.
///
/// Why not AVMIDIPlayer: it needs a SoundFont on iOS and fails silently without one. The
/// game's music is a handful of tiny Standard MIDI Files written for a 2006 phone synth, so
/// a simple chip-style synth is both reliable and in keeping with the original sound.
///
/// Thread model: control calls (`add`, `start`, `stop`, ...) come from the game thread and
/// `render` from the audio thread; everything is guarded by one lock.
public final class MidiSynth {
    struct Event {
        var time: Double      // seconds from start
        var status: UInt8
        var d1: UInt8
        var d2: UInt8
    }

    final class Sequence {
        var events: [Event] = []
        var duration: Double = 0
        var gain: Float = 1
    }

    struct Voice {
        var channel: Int
        var note: Int
        var velocity: Float
        var phase: Float = 0
        var freq: Float
        var age: Float = 0           // seconds since note on
        var level: Float = 0         // current envelope level
        var released = false
        var releaseAge: Float = 0
        var kind: Kind
        var noiseState: UInt32 = 0x1234567
        var lowpass: Float = 0
        var sustained = false        // held by the sustain pedal after note-off
        var done = false
    }

    enum Kind { case pulse(Float), triangle, saw, square, pianoish, kick, snare, hat(Float), noiseHit(Float), tom }

    final class Playback {
        let sequence: Sequence
        var position: Int = 0        // in samples
        var nextEvent = 0
        var voices: [Voice] = []
        var playing = false
        var volume: Float = 1.0
        var gain: Float = 1.0        // loudness normalisation for this sequence
        var program = [Int](repeating: 0, count: 16)
        var channelVolume = [Float](repeating: 100.0 / 127, count: 16)
        var expression = [Float](repeating: 1, count: 16)
        var pan = [Float](repeating: 0.5, count: 16)
        var bend = [Float](repeating: 0, count: 16)   // semitones
        var sustainPedal = [Bool](repeating: false, count: 16)
        init(_ s: Sequence) { sequence = s }
    }

    public var onFinished: ((Int) -> Void)?
    public var masterVolume: Float = 1.0

    private let lock = NSLock()
    private let sampleRate: Float
    private var sequences: [Int: Playback] = [:]
    private var nextID = 1
    private static let maxVoices = 20

    public init(sampleRate: Double = 44100) {
        self.sampleRate = Float(sampleRate)
    }

    // MARK: Control

    /// Parses a Standard MIDI File. Returns nil if it isn't one.
    public func add(midi data: [UInt8]) -> Int? {
        guard let seq = MidiSynth.parse(data) else { return nil }
        lock.lock(); defer { lock.unlock() }
        let id = nextID
        nextID += 1
        let playback = Playback(seq)
        playback.gain = seq.gain
        sequences[id] = playback
        return id
    }

    /// A short built-in arpeggio, used by the app's sound-test button.
    public static func testSequence() -> [UInt8] {
        var track: [UInt8] = [0x00, 0xC0, 80]                      // square lead
        for note in [60, 64, 67, 72, 67, 72, 76] as [UInt8] {
            track += [0x00, 0x90, note, 100, 0x60, 0x80, note, 0]  // 96-tick notes
        }
        track += [0x00, 0xFF, 0x2F, 0x00]
        var file: [UInt8] = [0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0x01, 0xE0]
        file += [0x4D, 0x54, 0x72, 0x6B]
        let n = track.count
        file += [UInt8((n >> 24) & 255), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)]
        return file + track
    }

    public func start(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        guard let p = sequences[id] else { return }
        p.position = 0
        p.nextEvent = 0
        p.voices.removeAll()
        p.program = [Int](repeating: 0, count: 16)
        p.channelVolume = [Float](repeating: 100.0 / 127, count: 16)
        p.expression = [Float](repeating: 1, count: 16)
        p.pan = [Float](repeating: 0.5, count: 16)
        p.bend = [Float](repeating: 0, count: 16)
        p.sustainPedal = [Bool](repeating: false, count: 16)
        p.playing = true
    }

    public func stop(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        if let p = sequences[id] { p.playing = false; p.voices.removeAll() }
    }

    public func remove(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        sequences[id] = nil
    }

    public func setVolume(_ id: Int, percent: Int) {
        lock.lock(); defer { lock.unlock() }
        sequences[id]?.volume = Float(max(0, min(100, percent))) / 100
    }

    public func stopAll() {
        lock.lock(); defer { lock.unlock() }
        for p in sequences.values { p.playing = false; p.voices.removeAll() }
    }

    public var isAnythingPlaying: Bool {
        lock.lock(); defer { lock.unlock() }
        return sequences.values.contains { $0.playing }
    }

    public func duration(of id: Int) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return sequences[id]?.sequence.duration
    }

    // MARK: Rendering

    /// Mixes all playing sequences into `left`/`right` (overwrites the buffers).
    public func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for i in 0..<frames { left[i] = 0; right[i] = 0 }
        var finished: [Int] = []
        lock.lock()
        for (id, p) in sequences where p.playing {
            renderPlayback(p, frames: frames, left: left, right: right)
            if p.nextEvent >= p.sequence.events.count && p.voices.isEmpty {
                p.playing = false
                finished.append(id)
            }
        }
        lock.unlock()
        // Gentle limiter so overlapping voices can never hard-clip.
        let gain = masterVolume
        for i in 0..<frames {
            left[i] = MidiSynth.softClip(left[i] * gain)
            right[i] = MidiSynth.softClip(right[i] * gain)
        }
        if !finished.isEmpty, let cb = onFinished { finished.forEach(cb) }
    }

    private static func softClip(_ x: Float) -> Float {
        let a = abs(x)
        if a < 0.6 { return x }
        let s: Float = x < 0 ? -1 : 1
        return s * (0.6 + 0.4 * tanh((a - 0.6) / 0.4))
    }

    private func renderPlayback(_ p: Playback, frames: Int, left: UnsafeMutablePointer<Float>,
                                right: UnsafeMutablePointer<Float>) {
        var done = 0
        while done < frames {
            // Handle every event due at or before the current sample.
            let nowSeconds = Double(p.position) / Double(sampleRate)
            while p.nextEvent < p.sequence.events.count, p.sequence.events[p.nextEvent].time <= nowSeconds {
                handle(p.sequence.events[p.nextEvent], p)
                p.nextEvent += 1
            }
            // Render up to the next event (or the end of this block).
            var chunk = frames - done
            if p.nextEvent < p.sequence.events.count {
                let untilNext = Int((p.sequence.events[p.nextEvent].time - nowSeconds) * Double(sampleRate)) + 1
                chunk = max(1, min(chunk, untilNext))
            }
            mix(p, count: chunk, left: left + done, right: right + done)
            p.position += chunk
            done += chunk
        }
        // Songs that never send note-offs still have to end.
        if p.nextEvent >= p.sequence.events.count,
           Double(p.position) / Double(sampleRate) > p.sequence.duration {
            for i in p.voices.indices { p.voices[i].released = true }
        }
        p.voices.removeAll { $0.done }
    }

    private func handle(_ e: Event, _ p: Playback) {
        let ch = Int(e.status & 0x0F)
        switch e.status & 0xF0 {
        case 0x90 where e.d2 > 0:
            noteOn(ch, Int(e.d1), Float(e.d2) / 127, p)
        case 0x80, 0x90:
            noteOff(ch, Int(e.d1), p)
        case 0xB0:
            switch e.d1 {
            case 7: p.channelVolume[ch] = Float(e.d2) / 127
            case 11: p.expression[ch] = Float(e.d2) / 127
            case 10: p.pan[ch] = Float(e.d2) / 127
            case 64:
                let on = e.d2 >= 64
                p.sustainPedal[ch] = on
                if !on {
                    for i in p.voices.indices where p.voices[i].channel == ch && p.voices[i].sustained {
                        p.voices[i].sustained = false
                        p.voices[i].released = true
                    }
                }
            case 120, 123:
                for i in p.voices.indices where p.voices[i].channel == ch { p.voices[i].released = true }
            default: break
            }
        case 0xC0: p.program[ch] = Int(e.d1)
        case 0xE0:
            let v = (Int(e.d2) << 7) | Int(e.d1)
            p.bend[ch] = Float(v - 8192) / 8192 * 2
        default: break
        }
    }

    private func noteOn(_ ch: Int, _ note: Int, _ vel: Float, _ p: Playback) {
        let kind: Kind
        if ch == 9 {
            switch note {
            case 35, 36: kind = .kick
            case 37, 38, 39, 40: kind = .snare
            case 42, 44: kind = .hat(0.05)
            case 46: kind = .hat(0.22)
            case 41, 43, 45, 47, 48, 50: kind = .tom
            default: kind = .noiseHit(0.45)
            }
        } else {
            let prog = p.program[ch]
            switch prog {
            case 0...7, 8...15: kind = .pianoish
            case 16...23: kind = .pulse(0.5)       // organs
            case 24...31: kind = .pianoish         // guitars
            case 32...39: kind = .triangle         // bass
            case 40...55: kind = .saw              // strings, ensembles
            case 56...63: kind = .pulse(0.25)      // brass
            case 64...71: kind = .pulse(0.35)      // reeds
            case 72...79: kind = .triangle         // pipes
            case 80...87: kind = .square           // synth leads
            case 88...103: kind = .saw             // pads, fx
            default: kind = .pulse(0.5)
            }
        }
        // Mono per note: retrigger instead of stacking the same key.
        p.voices.removeAll { $0.channel == ch && $0.note == note && !$0.released }
        if p.voices.count >= MidiSynth.maxVoices {
            if let oldest = p.voices.indices.max(by: { p.voices[$0].age < p.voices[$1].age }) {
                p.voices.remove(at: oldest)
            }
        }
        let freq = 440 * powf(2, Float(note - 69) / 12)
        p.voices.append(Voice(channel: ch, note: note, velocity: vel, freq: freq, kind: kind))
    }

    private func noteOff(_ ch: Int, _ note: Int, _ p: Playback) {
        if ch == 9 { return } // drum hits ring out on their own
        for i in p.voices.indices where p.voices[i].channel == ch && p.voices[i].note == note && !p.voices[i].released {
            if p.sustainPedal[ch] { p.voices[i].sustained = true } else { p.voices[i].released = true }
        }
    }

    private func mix(_ p: Playback, count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        let dt = 1 / sampleRate
        for vi in p.voices.indices {
            var v = p.voices[vi]
            if v.done { continue }
            let chanGain = p.channelVolume[v.channel] * p.expression[v.channel] * p.volume * p.gain * 0.22
            let pan = p.pan[v.channel]
            let lg = cosf(pan * .pi / 2), rg = sinf(pan * .pi / 2)
            let bendRatio = p.bend[v.channel] == 0 ? 1 : powf(2, p.bend[v.channel] / 12)
            let phaseInc = v.freq * bendRatio * dt
            for i in 0..<count {
                v.age += dt
                // Envelope
                var env: Float
                switch v.kind {
                case .kick, .snare, .hat, .noiseHit, .tom:
                    env = 1 // shaped inside the oscillator
                default:
                    let attack: Float = { if case .saw = v.kind { return 0.02 }; return 0.004 }()
                    env = min(1, v.age / attack)
                    if case .pianoish = v.kind { env *= 0.35 + 0.65 * expf(-v.age * 3.2) }
                    else if case .triangle = v.kind { env *= 0.7 + 0.3 * expf(-v.age * 2) }
                    else { env *= 0.85 }
                }
                if v.released {
                    v.releaseAge += dt
                    env *= max(0, 1 - v.releaseAge / 0.09)
                    if v.releaseAge >= 0.09 { v.done = true }
                }
                var s: Float = 0
                switch v.kind {
                case .pulse(let width):
                    s = (v.phase < width ? 1 : -1) * 0.6
                case .square:
                    s = (v.phase < 0.5 ? 1 : -1) * 0.6
                case .triangle:
                    s = (v.phase < 0.5 ? 4 * v.phase - 1 : 3 - 4 * v.phase)
                case .saw:
                    let raw = 2 * v.phase - 1
                    v.lowpass += 0.25 * (raw - v.lowpass)
                    s = v.lowpass * 0.8
                case .pianoish:
                    let tri = v.phase < 0.5 ? 4 * v.phase - 1 : 3 - 4 * v.phase
                    let pul: Float = (v.phase < 0.25 ? 1 : -1) * 0.5
                    s = 0.65 * tri + 0.35 * pul
                case .kick:
                    let f = 45 + 120 * expf(-v.age * 28)
                    v.phase += f * dt
                    v.phase -= floorf(v.phase)
                    s = sinf(v.phase * 2 * .pi) * expf(-v.age * 9)
                    if v.age > 0.45 { v.done = true }
                case .tom:
                    let f = v.freq * 1.2 * (1 + 0.6 * expf(-v.age * 20))
                    v.phase += f * dt
                    v.phase -= floorf(v.phase)
                    s = sinf(v.phase * 2 * .pi) * expf(-v.age * 8)
                    if v.age > 0.4 { v.done = true }
                case .snare:
                    v.noiseState = v.noiseState &* 1664525 &+ 1013904223
                    let n = Float(Int32(bitPattern: v.noiseState)) / Float(Int32.max)
                    v.phase += 190 * dt
                    v.phase -= floorf(v.phase)
                    s = (0.7 * n + 0.35 * sinf(v.phase * 2 * .pi)) * expf(-v.age * 22)
                    if v.age > 0.3 { v.done = true }
                case .hat(let len):
                    v.noiseState = v.noiseState &* 1664525 &+ 1013904223
                    let n = Float(Int32(bitPattern: v.noiseState)) / Float(Int32.max)
                    let hp = n - v.lowpass
                    v.lowpass += 0.6 * (n - v.lowpass)
                    s = hp * 0.6 * expf(-v.age * (4 / len))
                    if v.age > len * 2.5 { v.done = true }
                case .noiseHit(let len):
                    v.noiseState = v.noiseState &* 1664525 &+ 1013904223
                    let n = Float(Int32(bitPattern: v.noiseState)) / Float(Int32.max)
                    s = n * 0.5 * expf(-v.age * (4 / len))
                    if v.age > len * 2.5 { v.done = true }
                }
                switch v.kind {
                case .kick, .tom, .snare, .hat, .noiseHit: break
                default:
                    v.phase += phaseInc
                    v.phase -= floorf(v.phase)
                }
                let out = s * env * v.velocity * chanGain
                left[i] += out * lg * 1.41
                right[i] += out * rg * 1.41
                if v.done { break }
            }
            p.voices[vi] = v
        }
    }

    /// Estimates how loud the mixed sequence gets (sum of simultaneously sounding voices) and returns
    /// the gain that brings its loudest moment to a comfortable level. The game's effects were
    /// authored at wildly different levels; this makes them all audible on a phone speaker.
    static func estimateGain(_ events: [(Double, UInt8, UInt8, UInt8)]) -> Float {
        var vol = [Float](repeating: 100.0 / 127, count: 16)
        var expr = [Float](repeating: 1, count: 16)
        var active: [Int: (amp: Float, until: Double)] = [:]   // key = channel*128+note
        var peak: Float = 0.001
        for (time, status, d1, d2) in events {
            let ch = Int(status & 0x0F)
            switch status & 0xF0 {
            case 0xB0:
                if d1 == 7 { vol[ch] = Float(d2) / 127 }
                if d1 == 11 { expr[ch] = Float(d2) / 127 }
            case 0x90 where d2 > 0:
                let amp = Float(d2) / 127 * vol[ch] * expr[ch] * 0.22 * 1.41 * (ch == 9 ? 0.6 : 0.55)
                active[ch * 128 + Int(d1)] = (amp, ch == 9 ? time + 0.12 : .infinity)
            case 0x80, 0x90:
                active[ch * 128 + Int(d1)] = nil
            default: break
            }
            active = active.filter { $0.value.until > time }
            peak = max(peak, active.values.reduce(0) { $0 + $1.amp })
        }
        return max(0.6, min(6, 0.75 / peak))
    }

    // MARK: Standard MIDI File parsing

    static func parse(_ d: [UInt8]) -> Sequence? {
        var pos = 0
        func u16() -> Int { defer { pos += 2 }; return (Int(d[pos]) << 8) | Int(d[pos + 1]) }
        func u32() -> Int {
            defer { pos += 4 }
            return (Int(d[pos]) << 24) | (Int(d[pos + 1]) << 16) | (Int(d[pos + 2]) << 8) | Int(d[pos + 3])
        }
        guard d.count >= 14, d[0] == 0x4D, d[1] == 0x54, d[2] == 0x68, d[3] == 0x64 else { return nil }
        pos = 8
        _ = u16()
        let tracks = u16()
        let division = u16()
        guard division & 0x8000 == 0, division > 0 else { return nil } // SMPTE time not supported

        struct TickEvent { var tick: Int; var order: Int; var status: UInt8; var d1: UInt8; var d2: UInt8 }
        var raw: [TickEvent] = []
        var tempos: [(tick: Int, micros: Int)] = [(0, 500_000)]
        var order = 0
        for _ in 0..<tracks {
            guard pos + 8 <= d.count, d[pos] == 0x4D, d[pos + 1] == 0x54, d[pos + 2] == 0x72, d[pos + 3] == 0x6B else { break }
            pos += 4
            let len = u32()
            let end = min(d.count, pos + len)
            var tick = 0
            var running: UInt8 = 0
            while pos < end {
                var delta = 0
                while pos < end {
                    let b = Int(d[pos]); pos += 1
                    delta = (delta << 7) | (b & 0x7F)
                    if b & 0x80 == 0 { break }
                }
                tick += delta
                guard pos < end else { break }
                var status = d[pos]
                if status & 0x80 != 0 { pos += 1; if status < 0xF0 { running = status } } else { status = running }
                switch status {
                case 0xFF:
                    guard pos + 1 <= end else { break }
                    let type = d[pos]; pos += 1
                    var l = 0
                    while pos < end {
                        let b = Int(d[pos]); pos += 1
                        l = (l << 7) | (b & 0x7F)
                        if b & 0x80 == 0 { break }
                    }
                    if type == 0x51, l == 3, pos + 3 <= end {
                        tempos.append((tick, (Int(d[pos]) << 16) | (Int(d[pos + 1]) << 8) | Int(d[pos + 2])))
                    }
                    pos += l
                case 0xF0, 0xF7:
                    var l = 0
                    while pos < end {
                        let b = Int(d[pos]); pos += 1
                        l = (l << 7) | (b & 0x7F)
                        if b & 0x80 == 0 { break }
                    }
                    pos += l
                default:
                    let kind = status & 0xF0
                    let dataBytes = (kind == 0xC0 || kind == 0xD0) ? 1 : 2
                    guard pos + dataBytes <= end else { pos = end; break }
                    let a = d[pos], b: UInt8 = dataBytes == 2 ? d[pos + 1] : 0
                    pos += dataBytes
                    if kind != 0xD0 && kind != 0xA0 {
                        raw.append(TickEvent(tick: tick, order: order, status: status, d1: a, d2: b))
                        order += 1
                    }
                }
            }
            pos = end
        }
        raw.sort { $0.tick != $1.tick ? $0.tick < $1.tick : $0.order < $1.order }
        tempos.sort { $0.tick < $1.tick }

        func seconds(at tick: Int) -> Double {
            var t = 0.0, lastTick = 0, micros = 500_000
            for tp in tempos where tp.tick <= tick {
                t += Double(tp.tick - lastTick) * Double(micros) / 1_000_000 / Double(division)
                lastTick = tp.tick
                micros = tp.micros
            }
            return t + Double(tick - lastTick) * Double(micros) / 1_000_000 / Double(division)
        }

        let seq = Sequence()
        seq.gain = estimateGain(raw.map { (seconds(at: $0.tick), $0.status, $0.d1, $0.d2) })
        seq.events = raw.map { Event(time: seconds(at: $0.tick), status: $0.status, d1: $0.d1, d2: $0.d2) }
        seq.duration = (seq.events.last?.time ?? 0) + 0.3
        return seq.events.isEmpty ? nil : seq
    }
}
