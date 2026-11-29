import SwiftUI
import UIKit
import AVFoundation
import J2MEKit

/// Owns the J2ME virtual machine running the original game and bridges it to iOS.
final class GameRuntime: ObservableObject {
    private(set) var vm: VM?
    private let host = NativeHost()
    private var paintTimer: Timer?
    private var started = false
    private var paused = false

    /// Receives each rendered frame on the main thread.
    var frameSink: ((CGImage) -> Void)?
    private var lastImage: CGImage?

    init() {
        host.onExit = { [weak self] in
            DispatchQueue.main.async { self?.restart() }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        guard let root = Bundle.main.url(forResource: "Game", withExtension: nil) else {
            NSLog("Game resources missing from the app bundle")
            return
        }
        let vm = VM(resources: DirectoryResources(root: root), host: host)
        self.vm = vm
        vm.onFrame = { [weak self] pixels, w, h in
            guard let image = GameRuntime.makeImage(pixels, w, h) else { return }
            DispatchQueue.main.async {
                self?.lastImage = image
                self?.frameSink?(image)
            }
        }
        host.attach(vm)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try vm.startMIDlet(className: "GloftDIRU")
            } catch {
                NSLog("Failed to start game: \(error)")
            }
        }
        paintTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak vm] _ in
            vm?.paintIfNeeded()
        }
    }

    /// The game asked to exit (or crashed): boot a fresh VM, like relaunching the MIDlet.
    func restart() {
        paintTimer?.invalidate()
        host.stopAllAudio()
        vm = nil
        started = false
        start()
    }

    func pause() {
        guard started, !paused else { return }
        paused = true
        host.pauseAudio()
        let vm = self.vm
        DispatchQueue.global().async { vm?.pauseMIDlet() }
    }

    func resume() {
        guard started, paused else { return }
        paused = false
        host.resumeAudio()
        let vm = self.vm
        DispatchQueue.global().async { vm?.resumeMIDlet() }
    }

    func key(_ code: Int, pressed: Bool) {
        guard let vm = vm else { return }
        DispatchQueue.global(qos: .userInteractive).async {
            vm.sendKey(code, pressed: pressed)
        }
    }

    func replayLastFrame() {
        if let image = lastImage { frameSink?(image) }
    }

    private static func makeImage(_ pixels: [UInt32], _ w: Int, _ h: Int) -> CGImage? {
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// iOS side of the MIDP platform services: sound, record stores, vibration.
final class NativeHost: VMHost {
    var onExit: (() -> Void)?
    private weak var vm: VM?
    private var players: [Int: AVMIDIPlayer] = [:]
    private var nextAudioID = 0
    private let lock = NSLock()
    private let storeDirectory: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        storeDirectory = base.appendingPathComponent("DiamondRush", isDirectory: true)
        try? FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func attach(_ vm: VM) { self.vm = vm }

    // MARK: VMHost

    func vibrate(milliseconds: Int) {
        DispatchQueue.main.async {
            UIImpactFeedbackGenerator(style: milliseconds > 200 ? .heavy : .medium).impactOccurred()
        }
    }

    func audioCreate(data: [UInt8]) -> Int {
        lock.lock(); defer { lock.unlock() }
        nextAudioID += 1
        let id = nextAudioID
        if let player = try? AVMIDIPlayer(data: Data(data), soundBankURL: nil) {
            player.prepareToPlay()
            players[id] = player
        }
        return id
    }

    func audioStart(_ id: Int) {
        lock.lock()
        let player = players[id]
        lock.unlock()
        guard let player = player else { return }
        player.stop()
        player.currentPosition = 0
        player.play { [weak self] in
            self?.vm?.audioDidFinish(id)
        }
    }

    func audioStop(_ id: Int) {
        lock.lock(); let player = players[id]; lock.unlock()
        player?.stop()
    }

    func audioClose(_ id: Int) {
        lock.lock(); let player = players.removeValue(forKey: id); lock.unlock()
        player?.stop()
    }

    func audioSetVolume(_ id: Int, level: Int) {
        // AVMIDIPlayer has no per-player volume; the device volume applies.
    }

    func openURL(_ url: String) -> Bool { false }

    func exitRequested() { onExit?() }

    func loadStore(_ name: String) -> [[UInt8]]? {
        guard let data = try? Data(contentsOf: storeURL(name)),
              let records = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        return records.compactMap { Data(base64Encoded: $0).map { [UInt8]($0) } }
    }

    func saveStore(_ name: String, records: [[UInt8]]) {
        let encoded = records.map { Data($0).base64EncodedString() }
        if let data = try? JSONEncoder().encode(encoded) {
            try? data.write(to: storeURL(name), options: .atomic)
        }
    }

    func log(_ text: String) { NSLog("%@", text) }

    // MARK: Audio lifecycle

    func pauseAudio() {
        lock.lock(); let all = Array(players.values); lock.unlock()
        for p in all where p.isPlaying { p.stop() }
    }

    func resumeAudio() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func stopAllAudio() {
        lock.lock(); let all = Array(players.values); players = [:]; lock.unlock()
        all.forEach { $0.stop() }
    }

    private func storeURL(_ name: String) -> URL {
        let safe = name.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return storeDirectory.appendingPathComponent("rms_" + safe + ".json")
    }
}
