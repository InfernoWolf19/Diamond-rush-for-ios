import SwiftUI
import UIKit
import AVFoundation

/// Loads the game's PNGs from the bundled `Art` folder (a folder reference, so the
/// sub-directory structure is kept).
enum Art {
    private static var cache: [String: UIImage] = [:]

    static func ui(_ name: String) -> UIImage? {
        if let hit = cache[name] { return hit }
        let parts = name.split(separator: "/").map(String.init)
        guard let file = parts.last else { return nil }
        let directory = (["Art"] + parts.dropLast()).joined(separator: "/")
        guard
            let url = Bundle.main.url(forResource: file, withExtension: "png", subdirectory: directory),
            let image = UIImage(contentsOfFile: url.path)
        else { return nil }
        cache[name] = image
        return image
    }

    static func image(_ name: String) -> Image {
        if let image = ui(name) {
            return Image(uiImage: image)
        }
        return Image(systemName: "photo")
    }
}

/// The clear sound effect, honouring the in-game sound toggle.
final class Sound {
    static let shared = Sound()

    var enabled = true
    private var player: AVAudioPlayer?

    private init() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        if let url = Bundle.main.url(forResource: "crack_2", withExtension: "wav") {
            player = try? AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
        }
    }

    func playClear() {
        guard enabled, let player = player else { return }
        player.currentTime = 0
        player.play()
    }
}

enum Haptics {
    static func clear() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func reject() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    static func result(success: Bool) {
        UINotificationFeedbackGenerator().notificationOccurred(success ? .success : .error)
    }
}
