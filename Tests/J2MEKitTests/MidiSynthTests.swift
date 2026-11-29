import XCTest
import Foundation
@testable import J2MEKit

final class MidiSynthTests: XCTestCase {
    private func soundEntries() throws -> [[UInt8]] {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }
        let data = [UInt8](try Data(contentsOf: url.appendingPathComponent("GameApp/Resources/Game/snd.f")))
        let n = Int(data[0])
        let header = 1 + 8 * n
        func le32(_ p: Int) -> Int { Int(data[p]) | Int(data[p + 1]) << 8 | Int(data[p + 2]) << 16 | Int(data[p + 3]) << 24 }
        return (0..<n).map { i in
            let off = le32(1 + 8 * i), size = le32(5 + 8 * i)
            return Array(data[(header + off)..<(header + off + size)])
        }
    }

    private func renderAll(_ synth: MidiSynth, id: Int, seconds: Double) -> [Float] {
        synth.start(id)
        var out: [Float] = []
        let block = 512
        var l = [Float](repeating: 0, count: block), r = [Float](repeating: 0, count: block)
        let frames = Int(seconds * 44100)
        while out.count < frames && synth.isAnythingPlaying {
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    synth.render(frames: block, left: lp.baseAddress!, right: rp.baseAddress!)
                }
            }
            out.append(contentsOf: zip(l, r).map { ($0 + $1) / 2 })
        }
        return out
    }

    func testEveryGameTrackIsAudibleFiniteAndEnds() throws {
        let entries = try soundEntries()
        XCTAssertEqual(entries.count, 21)
        for (index, bytes) in entries.enumerated() {
            let synth = MidiSynth()
            let id = try XCTUnwrap(synth.add(midi: bytes), "track \(index) should parse")
            let duration = try XCTUnwrap(synth.duration(of: id))
            XCTAssertGreaterThan(duration, 0.2, "track \(index)")
            let samples = renderAll(synth, id: id, seconds: duration + 3)
            let peak = samples.map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.02, "track \(index) is silent")
            XCTAssertLessThanOrEqual(peak, 1.0, "track \(index) clips")
            XCTAssertFalse(samples.contains { !$0.isFinite }, "track \(index) has NaN/inf")
            XCTAssertFalse(synth.isAnythingPlaying, "track \(index) never finished")

            if let dir = ProcessInfo.processInfo.environment["J2ME_WAV_DIR"] {
                try writeWAV(samples, to: URL(fileURLWithPath: dir).appendingPathComponent("track\(index).wav"))
            }
        }
    }

    func testFinishedCallbackFires() throws {
        let entries = try soundEntries()
        let synth = MidiSynth()
        var finished: [Int] = []
        synth.onFinished = { finished.append($0) }
        let id = try XCTUnwrap(synth.add(midi: entries[0]))
        _ = renderAll(synth, id: id, seconds: 30)
        XCTAssertEqual(finished, [id])
    }

    func testStopSilencesImmediately() throws {
        let entries = try soundEntries()
        let synth = MidiSynth()
        let id = try XCTUnwrap(synth.add(midi: entries[19]))
        synth.start(id)
        var l = [Float](repeating: 0, count: 4096), r = l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            synth.render(frames: 4096, left: lp.baseAddress!, right: rp.baseAddress!)
        } }
        synth.stop(id)
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            synth.render(frames: 1024, left: lp.baseAddress!, right: rp.baseAddress!)
        } }
        XCTAssertEqual(l.prefix(1024).map { abs($0) }.max() ?? 1, 0)
    }

    func testGarbageIsRejected() {
        XCTAssertNil(MidiSynth().add(midi: [1, 2, 3]))
        XCTAssertNil(MidiSynth().add(midi: Array(repeating: 0, count: 64)))
    }

    private func writeWAV(_ samples: [Float], to url: URL) throws {
        var data = Data()
        func put32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func put16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!); put32(UInt32(36 + samples.count * 2))
        data.append("WAVEfmt ".data(using: .ascii)!); put32(16); put16(1); put16(1)
        put32(44100); put32(88200); put16(2); put16(16)
        data.append("data".data(using: .ascii)!); put32(UInt32(samples.count * 2))
        for s in samples { put16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
        try data.write(to: url)
    }
}
