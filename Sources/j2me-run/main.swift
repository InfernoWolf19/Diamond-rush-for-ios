import Foundation
import J2MEKit

// Headless runner: j2me-run <unpacked-jar-dir> <MIDlet class> [--seconds N] [--out DIR] [--script "t:cmd:arg ..."]
// Commands: shot:<name>  press:<keycode>  down:<keycode>  up:<keycode>
final class Host: VMHost {
    let t0 = Date()
    let synth = MidiSynth(sampleRate: 44100)
    var recorded: [Float] = []
    let recLock = NSLock()
    var recording = false
    var vmRef: VM?
    var audioCount = 0
    var sizes: [Int: Int] = [:]
    func stamp() -> String { String(format: "%6.2f", Date().timeIntervalSince(t0)) }
    func vibrate(milliseconds: Int) { FileHandle.standardError.write(Data("[\(stamp())] vibrate \(milliseconds)\n".utf8)) }
    func audioCreate(data: [UInt8]) -> Int {
        let id = synth.add(midi: data) ?? 0
        sizes[id] = data.count
        FileHandle.standardError.write(Data("[\(stamp())] audio create id=\(id) bytes=\(data.count)\n".utf8))
        return id
    }
    func audioStart(_ id: Int) {
        FileHandle.standardError.write(Data("[\(stamp())] audio START id=\(id) bytes=\(sizes[id] ?? -1)\n".utf8))
        if id > 0 { synth.start(id) }
    }
    func audioStop(_ id: Int) { synth.stop(id) }
    func audioClose(_ id: Int) {
        FileHandle.standardError.write(Data("[\(stamp())] audio close id=\(id)\n".utf8))
        synth.remove(id)
    }
    func audioSetVolume(_ id: Int, level: Int) { synth.setVolume(id, percent: level) }

    /// Pulls audio at real-time pace like an audio callback would.
    func startRecording() {
        synth.onFinished = { [weak self] id in DispatchQueue.global().async { self?.vmRef?.audioDidFinish(id) } }
        recording = true
        let thread = Thread { [self] in
            var l = [Float](repeating: 0, count: 441), r = l
            while recording {
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    synth.render(frames: 441, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                recLock.lock()
                recorded.append(contentsOf: zip(l, r).map { ($0 + $1) / 2 })
                recLock.unlock()
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        thread.start()
    }

    func writeWAV(_ path: String) {
        recLock.lock(); let samples = recorded; recLock.unlock()
        var data = Data()
        func put32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func put16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!); put32(UInt32(36 + samples.count * 2))
        data.append("WAVEfmt ".data(using: .ascii)!); put32(16); put16(1); put16(1)
        put32(44100); put32(88200); put16(2); put16(16)
        data.append("data".data(using: .ascii)!); put32(UInt32(samples.count * 2))
        for s in samples { put16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    print("usage: j2me-run <dir> <class> [--seconds N] [--out DIR] [--script \"t:cmd:arg ...\"]")
    exit(2)
}
let dir = args.removeFirst(), mainClass = args.removeFirst()
var seconds = 5.0
var outDir = "."
var script = ""
var monkey = false
var wavPath: String?
var nextMonkeyStart = 8.0
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--seconds": seconds = Double(args.removeFirst()) ?? 5
    case "--out": outDir = args.removeFirst()
    case "--script": script = args.removeFirst()
    case "--monkey": monkey = true
    case "--wav": wavPath = args.removeFirst()
    case "--monkey-start": nextMonkeyStart = Double(args.removeFirst()) ?? 8
    default: break
    }
}

struct Event { let t: Double; let cmd: String; let arg: String }
var events: [Event] = script.split(separator: " ").compactMap { item in
    let p = item.split(separator: ":", maxSplits: 2).map(String.init)
    guard p.count == 3, let t = Double(p[0]) else { return nil }
    return Event(t: t, cmd: p[1], arg: p[2])
}.sorted { $0.t < $1.t }

let host = Host()
let vm = VM(resources: DirectoryResources(root: URL(fileURLWithPath: dir)), host: host)
host.vmRef = vm
if wavPath != nil { host.startRecording() }
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func savePPM(_ name: String) {
    vm.withFrame { px, w, h in
        var data = Data("P6\n\(w) \(h)\n255\n".utf8)
        for i in 0..<(w * h) {
            let p = px[i]
            data.append(contentsOf: [UInt8((p >> 16) & 255), UInt8((p >> 8) & 255), UInt8(p & 255)])
        }
        try? data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name + ".ppm"))
    }
}

do {
    try vm.startMIDlet(className: mainClass)
} catch {
    print("startMIDlet failed: \(error)")
    exit(1)
}

let start = Date()
var pendingUps: [(Double, Int)] = []
let monkeyKeys = [-1, -6, -2, -5, -2, -5, -20, -20, -1, -6]
var nextMonkey = nextMonkeyStart
var shots = 0
while Date().timeIntervalSince(start) < seconds {
    let now = Date().timeIntervalSince(start)
    while let e = events.first, e.t <= now {
        events.removeFirst()
        switch e.cmd {
        case "shot": vm.paintIfNeeded(); savePPM(e.arg)
        case "press":
            if let k = Int(e.arg) { vm.sendKey(k, pressed: true); pendingUps.append((now + 0.12, k)) }
        case "down": if let k = Int(e.arg) { vm.sendKey(k, pressed: true) }
        case "up": if let k = Int(e.arg) { vm.sendKey(k, pressed: false) }
        default: break
        }
    }
    if monkey, now >= nextMonkey {
        let k = monkeyKeys.randomElement()!
        vm.sendKey(k, pressed: true)
        pendingUps.append((now + 0.15, k))
        nextMonkey = now + Double.random(in: 0.1...0.5)
        if Int(now) % 10 == 0, shots < Int(now) / 10 { shots = Int(now) / 10; savePPM("monkey\(shots)") }
    }
    for (t, k) in pendingUps where t <= now { vm.sendKey(k, pressed: false) }
    pendingUps.removeAll { $0.0 <= now }
    vm.paintIfNeeded()
    Thread.sleep(forTimeInterval: 1.0 / 60.0)
}
savePPM("final")
if let w = wavPath { host.recording = false; Thread.sleep(forTimeInterval: 0.05); host.writeWAV(w) }
print("frames painted: \(vm.frameCounter)")
exit(0)
