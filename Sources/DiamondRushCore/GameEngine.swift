import Foundation

public struct Position: Hashable {
    public let row: Int
    public let col: Int
    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }
}

public struct Gem: Identifiable, Equatable {
    public let id: Int
    public var color: Int
    public var row: Int
    public var col: Int
}

public enum GamePhase: Equatable {
    /// Waiting for a tap; the clock is running.
    case playing
    /// A group was tapped and is being removed / the board is refilling.
    case clearing
    /// Score reached the level target.
    case won
    /// Time ran out first.
    case lost
}

/// Per-level difficulty, reconstructed from the original game's level setup code.
public struct LevelSpec: Equatable {
    public static let maxLevel = 27

    public let level: Int
    public let colorCount: Int
    /// Points to earn *on top of* the score carried into the level.
    public let targetPoints: Int

    public static func make(level requested: Int) -> LevelSpec {
        let level = min(max(requested, 1), maxLevel)
        switch level {
        case 1, 2:
            return LevelSpec(level: level, colorCount: 3, targetPoints: 7000 + level * 600)
        case 3...7:
            return LevelSpec(level: level, colorCount: 4, targetPoints: 6000 + level * 175)
        case 8...12:
            return LevelSpec(level: level, colorCount: 5, targetPoints: 5000 + level * 30)
        default:
            return LevelSpec(level: level, colorCount: 6, targetPoints: 4000 + level * 20)
        }
    }
}

/// The rules of Diamond Rush: a 9x9 board of coloured gems. Tap a gem that belongs to a
/// group (two or more orthogonally connected gems of one colour) to clear the group for
/// 50 points per gem. Gems above fall down and new random gems drop in from the top.
/// Reach the level's target score before the 60-unit clock runs out.
///
/// Pure value logic with no UI dependencies; the app drives it step by step so it can
/// animate each phase (`tap` → `removePending` → `collapseAndRefill` → `endClear`).
public final class GameEngine {
    public static let rows = 9
    public static let cols = 9
    public static let pointsPerGem = 50
    /// Score subtracted when a level is retried after running out of time.
    public static let failPenalty = 7000
    public static let levelTimeUnits: Double = 60
    /// One "time unit" lasts 20 ticks of the original 80 ms timer.
    public static let secondsPerUnit: Double = 1.6

    public private(set) var grid: [[Gem?]]
    public private(set) var level = 1
    public private(set) var score = 0
    public private(set) var target = 0
    public private(set) var colorCount = 3
    public private(set) var phase: GamePhase = .playing
    public private(set) var elapsedUnits: Double = 0
    public private(set) var limitUnits: Double = 120
    /// Time bonus granted when the current level started (0 for the first level).
    public private(set) var lastBonus = 0

    private var rng: JavaRandom
    private var nextID = 0
    private var pending: [Position] = []

    public init(seed: Int64 = 100) {
        rng = JavaRandom(seed: seed)
        grid = Array(repeating: Array(repeating: nil, count: GameEngine.cols), count: GameEngine.rows)
    }

    // MARK: Queries

    public var allGems: [Gem] {
        grid.flatMap { $0.compactMap { $0 } }
    }

    public var remainingUnits: Double {
        max(0, limitUnits - elapsedUnits)
    }

    /// 1.0 at the start of a level down to 0.0 when time is up.
    public var timeFraction: Double {
        guard limitUnits > 0 else { return 0 }
        return remainingUnits / limitUnits
    }

    /// The original blinks the timer bar red during the last 8 units.
    public var isTimeCritical: Bool {
        remainingUnits <= 8 && phase != .won
    }

    /// Whole units left, as the original computes the carry-over bonus.
    private var remainingWholeUnits: Int {
        Int(limitUnits) - Int(elapsedUnits)
    }

    // MARK: Level flow

    /// Starts `level` carrying `carriedScore` over from the previous one.
    public func startLevel(_ requested: Int, carriedScore: Int) {
        let spec = LevelSpec.make(level: requested)
        var score = carriedScore

        // Bonus for finishing the previous level with time to spare.
        lastBonus = 0
        if score > 100, spec.level > 1 {
            let leftover = remainingWholeUnits
            if leftover > 0 {
                lastBonus = (leftover << 1) + spec.level * 50
                score += lastBonus
            }
        }

        level = spec.level
        colorCount = spec.colorCount
        self.score = score
        target = score + spec.targetPoints
        limitUnits = GameEngine.levelTimeUnits
        elapsedUnits = 0
        phase = .playing
        pending = []

        for row in 0..<GameEngine.rows {
            for col in 0..<GameEngine.cols {
                grid[row][col] = makeGem(row: row, col: col)
            }
        }
    }

    /// Replays the current level after a loss, with the original's score penalty.
    public func retryAfterLoss() {
        startLevel(level, carriedScore: max(0, score - GameEngine.failPenalty))
    }

    public func startNextLevel() {
        startLevel(level + 1, carriedScore: score)
    }

    // MARK: Time

    /// Advances the clock by `seconds` of real time.
    public func tick(seconds: Double) {
        guard phase == .playing || phase == .clearing else { return }
        elapsedUnits += seconds / GameEngine.secondsPerUnit
        evaluateOutcome()
    }

    // MARK: Moves

    /// The connected same-colour group containing `position` (empty if no gem there).
    public func group(at position: Position) -> [Position] {
        guard inBounds(position), let start = grid[position.row][position.col] else { return [] }
        var seen: Set<Position> = [position]
        var stack = [position]
        var result: [Position] = []
        while let current = stack.popLast() {
            result.append(current)
            for n in neighbours(of: current) where !seen.contains(n) {
                if let gem = grid[n.row][n.col], gem.color == start.color {
                    seen.insert(n)
                    stack.append(n)
                }
            }
        }
        return result
    }

    /// Taps a gem. Groups of two or more are scored and queued for removal; returns the
    /// queued positions (empty when the tap does nothing).
    @discardableResult
    public func tap(_ position: Position) -> [Position] {
        guard phase == .playing else { return [] }
        let cleared = group(at: position)
        guard cleared.count > 1 else { return [] }
        pending = cleared
        score += cleared.count * GameEngine.pointsPerGem
        phase = .clearing
        return cleared
    }

    /// Step 2: remove the tapped group from the board.
    public func removePending() {
        for p in pending {
            grid[p.row][p.col] = nil
        }
        pending = []
    }

    /// Step 3: gems fall to fill the gaps, then fresh random gems fill the top of each
    /// column. Columns are processed left to right and new gems are drawn bottom to top,
    /// matching the original's random-number order.
    public func collapseAndRefill() {
        for col in 0..<GameEngine.cols {
            var write = GameEngine.rows - 1
            for row in stride(from: GameEngine.rows - 1, through: 0, by: -1) {
                if var gem = grid[row][col] {
                    grid[row][col] = nil
                    gem.row = write
                    grid[write][col] = gem
                    write -= 1
                }
            }
            if write >= 0 {
                for row in stride(from: write, through: 0, by: -1) {
                    grid[row][col] = makeGem(row: row, col: col)
                }
            }
        }
    }

    /// Step 4: the board is stable again; check for a win or a loss.
    public func endClear() {
        guard phase == .clearing else { return }
        phase = .playing
        evaluateOutcome()
    }

    /// All four steps at once (used by tests and non-animated callers).
    @discardableResult
    public func tapAndResolve(_ position: Position) -> [Position] {
        let cleared = tap(position)
        guard !cleared.isEmpty else { return [] }
        removePending()
        collapseAndRefill()
        endClear()
        return cleared
    }

    // MARK: Helpers

    private func evaluateOutcome() {
        guard phase == .playing else { return }
        if score >= target {
            phase = .won
        } else if elapsedUnits >= limitUnits {
            phase = .lost
        }
    }

    private func makeGem(row: Int, col: Int) -> Gem {
        defer { nextID += 1 }
        return Gem(id: nextID, color: rng.nextInt(colorCount), row: row, col: col)
    }

    private func inBounds(_ p: Position) -> Bool {
        p.row >= 0 && p.row < GameEngine.rows && p.col >= 0 && p.col < GameEngine.cols
    }

    private func neighbours(of p: Position) -> [Position] {
        [
            Position(row: p.row - 1, col: p.col), Position(row: p.row + 1, col: p.col),
            Position(row: p.row, col: p.col - 1), Position(row: p.row, col: p.col + 1)
        ].filter(inBounds)
    }
}
