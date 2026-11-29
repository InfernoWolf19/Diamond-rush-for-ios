import XCTest
import Foundation
@testable import J2MEKit

final class RandomTests: XCTestCase {
    func testJRandomMatchesJava() {
        let r = JRandom(seed: 42)
        XCTAssertEqual(r.next(32), -1170105035)
        XCTAssertEqual(r.next(32), 234785527)
    }
}

final class PNGTests: XCTestCase {
    func testDecodesInflatedAdImage() throws {
        let url = gameDir().appendingPathComponent("ad1")
        let data = [UInt8](try Data(contentsOf: url))
        let bmp = try XCTUnwrap(decodePNG(data))
        XCTAssertEqual(bmp.width, 104)
        XCTAssertEqual(bmp.height, 79)
        XCTAssertTrue(bmp.pixels.contains { $0 != bmp.pixels[0] }, "image should not be a flat colour")
    }
}

final class BootTests: XCTestCase {
    final class Host: VMHost {
        var logs: [String] = []
        func log(_ text: String) { logs.append(text) }
    }

    /// Boots the real Gameloft game and checks it draws its splash screen.
    func testGameBootsAndPaints() throws {
        let host = Host()
        let vm = VM(resources: DirectoryResources(root: gameDir()), host: host)
        try vm.startMIDlet(className: "GloftDIRU")

        let deadline = Date().addingTimeInterval(8)
        var painted = false
        while Date() < deadline {
            vm.paintIfNeeded()
            if vm.frameCounter > 10 { painted = true; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(painted, "game should paint frames; log: \(host.logs)")
        XCTAssertFalse(host.logs.contains { $0.contains("vm error") }, "VM errors: \(host.logs)")

        // The splash shows the Gameloft logo, so the frame cannot be a single flat colour.
        let distinct = vm.withFrame { px, w, h in Set((0..<(w * h)).map { px[$0] }).count }
        XCTAssertGreaterThan(distinct, 4)
    }
}

private func gameDir() -> URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    return url.appendingPathComponent("GameApp/Resources/Game")
}
