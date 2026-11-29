import SwiftUI
import DiamondRushCore

struct ScorePopup: Identifiable {
    let id = UUID()
    let amount: Int
    /// Centre of the cleared group, in board cells.
    let row: Double
    let col: Double
}

/// Drives `GameEngine` for the UI: runs the clock, animates the clear / fall / refill
/// steps, and publishes everything the views need.
final class GameSession: ObservableObject {
    private let engine = GameEngine()

    @Published private(set) var gems: [Gem] = []
    @Published private(set) var score = 0
    @Published private(set) var target = 0
    @Published private(set) var level = 1
    @Published private(set) var bonus = 0
    @Published private(set) var timeFraction = 1.0
    @Published private(set) var timeCritical = false
    @Published private(set) var phase: GamePhase = .playing
    @Published private(set) var popups: [ScorePopup] = []
    @Published var paused = false

    /// Bumped whenever a level (re)starts so delayed animation steps from the previous
    /// board can't touch the new one.
    private var generation = 0
    private var lastResult: GamePhase = .playing

    // MARK: Level flow

    func start(level: Int, carriedScore: Int) {
        engine.startLevel(level, carriedScore: carriedScore)
        beginRound()
    }

    func startNextLevel() {
        engine.startNextLevel()
        beginRound()
    }

    func retry() {
        engine.retryAfterLoss()
        beginRound()
    }

    func restartLevel() {
        engine.startLevel(engine.level, carriedScore: 0)
        beginRound()
    }

    private func beginRound() {
        generation += 1
        paused = false
        popups = []
        lastResult = .playing
        withAnimation(nil) { publish() }
    }

    func pause() {
        if phase == .playing || phase == .clearing {
            paused = true
        }
    }

    func resume() {
        paused = false
    }

    // MARK: Clock

    func tick(seconds: Double) {
        guard !paused else { return }
        engine.tick(seconds: seconds)
        publishClock()
    }

    // MARK: Moves

    func tap(row: Int, col: Int) {
        guard !paused, engine.phase == .playing else { return }
        let cleared = engine.tap(Position(row: row, col: col))
        guard !cleared.isEmpty else {
            Haptics.reject()
            return
        }
        Sound.shared.playClear()
        Haptics.clear()
        addPopup(for: cleared)
        publishScores()
        publishClock()

        let token = generation
        withAnimation(.easeOut(duration: 0.18)) {
            engine.removePending()
            gems = engine.allGems
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self = self, self.generation == token else { return }
            withAnimation(.easeIn(duration: 0.3)) {
                self.engine.collapseAndRefill()
                self.gems = self.engine.allGems
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                guard let self = self, self.generation == token else { return }
                self.engine.endClear()
                self.publish()
            }
        }
    }

    // MARK: Publishing

    private func publish() {
        gems = engine.allGems
        level = engine.level
        bonus = engine.lastBonus
        publishScores()
        publishClock()
    }

    private func publishScores() {
        score = engine.score
        target = engine.target
    }

    private func publishClock() {
        timeFraction = engine.timeFraction
        timeCritical = engine.isTimeCritical
        if phase != engine.phase {
            phase = engine.phase
            if phase == .won || phase == .lost, lastResult != phase {
                lastResult = phase
                Haptics.result(success: phase == .won)
            }
        }
    }

    private func addPopup(for cleared: [Position]) {
        let rows = cleared.map { Double($0.row) }
        let cols = cleared.map { Double($0.col) }
        let popup = ScorePopup(
            amount: cleared.count * GameEngine.pointsPerGem,
            row: rows.reduce(0, +) / Double(rows.count),
            col: cols.reduce(0, +) / Double(cols.count)
        )
        popups.append(popup)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.popups.removeAll { $0.id == popup.id }
        }
    }
}
