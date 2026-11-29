import SwiftUI
import DiamondRushCore

struct ScoreEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var score: Int
    var date: Date
}

/// Navigation, saved progress, settings and the local high-score table.
final class AppModel: ObservableObject {
    enum Screen {
        case menu, levels, game, scores, help
    }

    /// Scores above this are offered for the high-score table (as in the original).
    static let highScoreThreshold = 8000
    static let maxScores = 10

    private enum Keys {
        static let sound = "dr.sound"
        static let unlocked = "dr.unlocked"
        static let scores = "dr.scores"
    }

    @Published var screen: Screen = .menu
    @Published private(set) var unlocked: Set<Int>
    @Published private(set) var scores: [ScoreEntry]
    @Published var soundOn: Bool {
        didSet {
            defaults.set(soundOn, forKey: Keys.sound)
            Sound.shared.enabled = soundOn
        }
    }

    let session = GameSession()
    private let defaults = UserDefaults.standard

    init() {
        let storedSound = defaults.object(forKey: Keys.sound) as? Bool ?? true
        soundOn = storedSound
        Sound.shared.enabled = storedSound

        let storedLevels = defaults.array(forKey: Keys.unlocked) as? [Int] ?? []
        unlocked = Set(storedLevels).union([1])

        if let data = defaults.data(forKey: Keys.scores),
           let decoded = try? JSONDecoder().decode([ScoreEntry].self, from: data) {
            scores = decoded
        } else {
            scores = []
        }
    }

    // MARK: Navigation

    func startGame(level: Int) {
        session.start(level: level, carriedScore: 0)
        screen = .game
    }

    func goHome() {
        session.pause()
        screen = .menu
    }

    // MARK: Progress

    func isUnlocked(_ level: Int) -> Bool {
        unlocked.contains(level)
    }

    func unlock(_ level: Int) {
        let clamped = min(level, LevelSpec.maxLevel)
        guard !unlocked.contains(clamped) else { return }
        unlocked.insert(clamped)
        defaults.set(Array(unlocked).sorted(), forKey: Keys.unlocked)
    }

    // MARK: High scores

    func qualifiesForHighScore(_ score: Int) -> Bool {
        guard score > AppModel.highScoreThreshold else { return false }
        if scores.count < AppModel.maxScores { return true }
        return score > (scores.last?.score ?? 0)
    }

    func addScore(name: String, score: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = ScoreEntry(name: trimmed.isEmpty ? "Player" : String(trimmed.prefix(16)),
                               score: score, date: Date())
        scores.append(entry)
        scores.sort { $0.score > $1.score }
        scores = Array(scores.prefix(AppModel.maxScores))
        if let data = try? JSONEncoder().encode(scores) {
            defaults.set(data, forKey: Keys.scores)
        }
    }
}
