import Foundation
import J2MEKit

// Headless runner: j2me-run <unpacked-jar-dir> <MIDlet class> [--seconds N] [--out DIR] [--script "t:cmd:arg ..."]
// Commands: shot:<name>  press:<keycode>  down:<keycode>  up:<keycode>
final class Host: VMHost {
    func vibrate(milliseconds: Int) {}
    func audioCreate(data: [UInt8]) -> Int { audioCount += 1; return audioCount }
    func audioStart(_ id: Int) { FileHandle.standardError.write(Data("[audio] start \(id)\n".utf8)) }
    var audioCount = 0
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
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--seconds": seconds = Double(args.removeFirst()) ?? 5
    case "--out": outDir = args.removeFirst()
    case "--script": script = args.removeFirst()
    case "--monkey": monkey = true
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
let monkeyKeys = [-1, -6, -2, -5, -20, -20, -21, -22, 53, 52, 54, 50, 56, 35, 42]
var nextMonkey = 8.0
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
print("frames painted: \(vm.frameCounter)")
exit(0)
