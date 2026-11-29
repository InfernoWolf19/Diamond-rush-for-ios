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

    func playTestSound() { host.playTestSound() }

    func start() {
        guard !started else { return }
        started = true
        host.prepareAudio()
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
        releaseAllKeys()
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

    // MARK: Input

    /// Keys are delivered on one serial queue so a release can never overtake its press, and a
    /// press is held for at least `minimumHold` so a quick tap still lands inside one of the
    /// game's ~55 ms input polls.
    private let inputQueue = DispatchQueue(label: "diamondrush.input", qos: .userInteractive)
    private let minimumHold: TimeInterval = 0.08
    private var pressTimes: [Int: Date] = [:]
    private var releaseTokens: [Int: Int] = [:]
    private var nextToken = 0

    func key(_ code: Int, pressed: Bool) {
        inputQueue.async { [weak self] in
            guard let self = self, let vm = self.vm else { return }
            if pressed {
                self.releaseTokens[code] = nil          // cancels a delayed release
                self.pressTimes[code] = Date()
                vm.sendKey(code, pressed: true)
            } else {
                let held = Date().timeIntervalSince(self.pressTimes[code] ?? .distantPast)
                if held >= self.minimumHold {
                    self.pressTimes[code] = nil
                    vm.sendKey(code, pressed: false)
                } else {
                    self.nextToken += 1
                    let token = self.nextToken
                    self.releaseTokens[code] = token
                    self.inputQueue.asyncAfter(deadline: .now() + (self.minimumHold - held)) { [weak self] in
                        guard let self = self, self.releaseTokens[code] == token else { return }
                        self.releaseTokens[code] = nil
                        self.pressTimes[code] = nil
                        self.vm?.sendKey(code, pressed: false)
                    }
                }
            }
        }
    }

    /// Releases everything currently held (backgrounding, cancelled touches).
    func releaseAllKeys() {
        inputQueue.async { [weak self] in
            guard let self = self, let vm = self.vm else { return }
            for code in Array(self.pressTimes.keys) { vm.sendKey(code, pressed: false) }
            self.pressTimes.removeAll()
            self.releaseTokens.removeAll()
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
    private let synth = MidiSynth(sampleRate: 44100)
    private var engine: AVAudioEngine?
    private let audioLock = NSLock()
    private let audioQueue = DispatchQueue(label: "diamondrush.audio", qos: .userInitiated)
    private let storeDirectory: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        storeDirectory = base.appendingPathComponent("DiamondRush", isDirectory: true)
        try? FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)

        synth.onFinished = { [weak self] id in
            // Called on the audio thread: hop off before touching the VM lock.
            DispatchQueue.global().async { self?.vm?.audioDidFinish(id) }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            if AVAudioSession.InterruptionType(rawValue: raw) == .ended { self?.restartEngine() }
        }
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            self?.restartEngine()
        }
    }

    func attach(_ vm: VM) { self.vm = vm }

    // MARK: VMHost

    func vibrate(milliseconds: Int) {
        DispatchQueue.main.async {
            UIImpactFeedbackGenerator(style: milliseconds > 200 ? .heavy : .medium).impactOccurred()
        }
    }

    func audioCreate(data: [UInt8]) -> Int {
        synth.add(midi: data) ?? 0
    }

    func audioStart(_ id: Int) {
        guard id > 0 else { return }
        // Start the sequence immediately; bring the engine up elsewhere. Doing audio-session work
        // here would run on the game thread while it holds the VM lock.
        synth.start(id)
        audioQueue.async { [weak self] in self?.ensureEngine() }
    }

    /// Creates the audio session/engine ahead of the first sound so nothing stalls later.
    func prepareAudio() {
        audioQueue.async { [weak self] in self?.ensureEngine() }
    }

    /// Plays a short built-in arpeggio so you can tell whether the device's audio path works.
    func playTestSound() {
        guard let id = synth.add(midi: MidiSynth.testSequence()) else { return }
        synth.start(id)
        prepareAudio()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in self?.synth.remove(id) }
    }

    func audioStop(_ id: Int) { synth.stop(id) }
    func audioClose(_ id: Int) { synth.remove(id) }
    func audioSetVolume(_ id: Int, level: Int) { synth.setVolume(id, percent: level) }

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

    // MARK: Audio engine

    private func ensureEngine() {
        audioLock.lock(); defer { audioLock.unlock() }
        if let engine = engine {
            if !engine.isRunning { startEngine(engine) }
            return
        }
        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let synth = self.synth
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            synth.render(frames: Int(frameCount), left: left, right: right)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        self.engine = engine
        startEngine(engine)
    }

    private func startEngine(_ engine: AVAudioEngine) {
        let session = AVAudioSession.sharedInstance()
        // .playback so the ring/silent switch doesn't mute the game; mix so other audio can continue.
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        do { try engine.start() } catch { NSLog("Audio engine failed to start: \(error)") }
    }

    private func restartEngine() {
        audioLock.lock(); defer { audioLock.unlock() }
        if let engine = engine, !engine.isRunning { startEngine(engine) }
    }

    // MARK: Lifecycle

    func pauseAudio() {
        synth.stopAll()
    }

    func resumeAudio() {
        restartEngine()
    }

    func stopAllAudio() {
        synth.stopAll()
    }

    private func storeURL(_ name: String) -> URL {
        let safe = name.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return storeDirectory.appendingPathComponent("rms_" + safe + ".json")
    }
}
