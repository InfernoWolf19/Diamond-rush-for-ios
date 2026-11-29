import XCTest
@testable import DiamondRushCore

final class JavaRandomTests: XCTestCase {
    func testMatchesJavaForSeed42() {
        // Well-known java.util.Random(42) outputs.
        var r = JavaRandom(seed: 42)
        XCTAssertEqual(r.nextInt(), -1170105035)
        XCTAssertEqual(r.nextInt(), 234785527)
    }

    func testBoundedValuesStayInRange() {
        var r = JavaRandom(seed: 100)
        for bound in [3, 4, 5, 6, 8, 16] {
            for _ in 0..<500 {
                let v = r.nextInt(bound)
                XCTAssertTrue((0..<bound).contains(v))
            }
        }
    }

    func testPowerOfTwoBoundUsesHighBits() {
        // First 31-bit draw for seed 42 is 1562431130 (= unsigned 0xBA419... >> 1),
        // so (16 * 1562431130) >> 31 == 11, as java.util.Random computes it.
        var r = JavaRandom(seed: 42)
        XCTAssertEqual(r.nextInt(16), 11)
    }
}

final class LevelSpecTests: XCTestCase {
    func testTiers() {
        XCTAssertEqual(LevelSpec.make(level: 1), LevelSpec(level: 1, colorCount: 3, targetPoints: 7600))
        XCTAssertEqual(LevelSpec.make(level: 2), LevelSpec(level: 2, colorCount: 3, targetPoints: 8200))
        XCTAssertEqual(LevelSpec.make(level: 3), LevelSpec(level: 3, colorCount: 4, targetPoints: 6525))
        XCTAssertEqual(LevelSpec.make(level: 7), LevelSpec(level: 7, colorCount: 4, targetPoints: 7225))
        XCTAssertEqual(LevelSpec.make(level: 8), LevelSpec(level: 8, colorCount: 5, targetPoints: 5240))
        XCTAssertEqual(LevelSpec.make(level: 12), LevelSpec(level: 12, colorCount: 5, targetPoints: 5360))
        XCTAssertEqual(LevelSpec.make(level: 13), LevelSpec(level: 13, colorCount: 6, targetPoints: 4260))
        XCTAssertEqual(LevelSpec.make(level: 27), LevelSpec(level: 27, colorCount: 6, targetPoints: 4540))
    }

    func testLevelIsClamped() {
        XCTAssertEqual(LevelSpec.make(level: 99).level, 27)
        XCTAssertEqual(LevelSpec.make(level: 0).level, 1)
    }
}

final class GameEngineTests: XCTestCase {
    private func freshEngine(level: Int = 1) -> GameEngine {
        let e = GameEngine()
        e.startLevel(level, carriedScore: 0)
        return e
    }

    func testBoardIsFullAndDeterministic() {
        let a = freshEngine()
        let b = freshEngine()
        XCTAssertEqual(a.allGems.count, 81)
        XCTAssertEqual(a.allGems.map(\.color), b.allGems.map(\.color))
        XCTAssertTrue(a.allGems.allSatisfy { $0.color >= 0 && $0.color < 3 })
    }

    func testGemsKnowTheirCell() {
        let e = freshEngine()
        for row in 0..<9 {
            for col in 0..<9 {
                let gem = e.grid[row][col]
                XCTAssertEqual(gem?.row, row)
                XCTAssertEqual(gem?.col, col)
            }
        }
    }

    func testFirstLevelTarget() {
        let e = freshEngine()
        XCTAssertEqual(e.target, 7600)
        XCTAssertEqual(e.score, 0)
        XCTAssertEqual(e.colorCount, 3)
    }

    func testGroupIsConnectedSameColour() {
        let e = freshEngine()
        for row in 0..<9 {
            for col in 0..<9 {
                let g = e.group(at: Position(row: row, col: col))
                let colour = e.grid[row][col]!.color
                XCTAssertTrue(g.contains(Position(row: row, col: col)))
                XCTAssertTrue(g.allSatisfy { e.grid[$0.row][$0.col]!.color == colour })
            }
        }
    }

    func testLoneGemDoesNothing() {
        let e = freshEngine(level: 13)
        guard let lone = firstPosition(in: e, where: { e.group(at: $0).count == 1 }) else {
            return // every gem is in a group on this seed – nothing to check
        }
        let before = e.allGems
        XCTAssertTrue(e.tap(lone).isEmpty)
        XCTAssertEqual(e.score, 0)
        XCTAssertEqual(e.phase, .playing)
        XCTAssertEqual(e.allGems, before)
    }

    func testClearingScoresFiftyPerGemAndKeepsBoardFull() {
        let e = freshEngine()
        let pos = firstPosition(in: e) { e.group(at: $0).count > 1 }!
        let size = e.group(at: pos).count
        let cleared = e.tapAndResolve(pos)
        XCTAssertEqual(cleared.count, size)
        XCTAssertEqual(e.score, size * 50)
        XCTAssertEqual(e.allGems.count, 81)
        XCTAssertTrue(e.allGems.allSatisfy { $0.color >= 0 && $0.color < e.colorCount })
        // Every gem still sits in the cell it claims.
        for row in 0..<9 {
            for col in 0..<9 {
                XCTAssertEqual(e.grid[row][col]?.row, row)
                XCTAssertEqual(e.grid[row][col]?.col, col)
            }
        }
    }

    func testStepwiseClearMatchesOneShot() {
        let a = freshEngine()
        let b = freshEngine()
        let pos = firstPosition(in: a) { a.group(at: $0).count > 1 }!
        a.tapAndResolve(pos)
        XCTAssertEqual(b.tap(pos).count, a.score / 50)
        XCTAssertEqual(b.phase, .clearing)
        b.removePending()
        XCTAssertEqual(b.allGems.count, 81 - b.score / 50)
        b.collapseAndRefill()
        b.endClear()
        XCTAssertEqual(a.allGems.map(\.color), b.allGems.map(\.color))
        XCTAssertEqual(b.phase, .playing)
    }

    func testSurvivorsFallWithoutChangingOrder() {
        let e = freshEngine()
        let pos = firstPosition(in: e) { e.group(at: $0).count > 1 }!
        let removed = Set(e.group(at: pos))
        var expected: [[Int]] = []
        for col in 0..<9 {
            var column: [Int] = []
            for row in 0..<9 where !removed.contains(Position(row: row, col: col)) {
                column.append(e.grid[row][col]!.color)
            }
            expected.append(column)
        }
        e.tapAndResolve(pos)
        for col in 0..<9 {
            let kept = expected[col].count
            let actual = (9 - kept..<9).map { e.grid[$0][col]!.color }
            XCTAssertEqual(actual, expected[col], "column \(col)")
        }
    }

    func testTapIgnoredWhileClearing() {
        let e = freshEngine()
        let pos = firstPosition(in: e) { e.group(at: $0).count > 1 }!
        XCTAssertFalse(e.tap(pos).isEmpty)
        XCTAssertTrue(e.tap(pos).isEmpty)
    }

    func testLosesWhenTimeRunsOut() {
        let e = freshEngine()
        e.tick(seconds: 1.6 * 59.9)
        XCTAssertEqual(e.phase, .playing)
        e.tick(seconds: 1.6)
        XCTAssertEqual(e.phase, .lost)
        XCTAssertEqual(e.remainingUnits, 0)
    }

    func testWinsWhenTargetReached() {
        let e = freshEngine()
        var guardCount = 0
        while e.phase == .playing && guardCount < 400 {
            guardCount += 1
            guard let p = firstPosition(in: e, where: { e.group(at: $0).count > 1 }) else { break }
            e.tapAndResolve(p)
        }
        XCTAssertEqual(e.phase, .won)
        XCTAssertGreaterThanOrEqual(e.score, e.target)
    }

    func testTimeCarriesIntoBonusOnNextLevel() {
        let e = freshEngine()
        e.tick(seconds: 1.6 * 20.5)          // 20 whole units used
        playUntilWon(e)
        let scoreAtWin = e.score
        e.startNextLevel()
        XCTAssertEqual(e.level, 2)
        // (60 - 20) * 2 + level * 50
        XCTAssertEqual(e.lastBonus, 40 * 2 + 2 * 50)
        XCTAssertEqual(e.score, scoreAtWin + 180)
        XCTAssertEqual(e.target, e.score + 8200)
        XCTAssertEqual(e.elapsedUnits, 0)
        XCTAssertEqual(e.colorCount, 3)
    }

    func testNoBonusAfterLoss() {
        let e = freshEngine()
        e.tick(seconds: 1.6 * 61)
        XCTAssertEqual(e.phase, .lost)
        e.retryAfterLoss()
        XCTAssertEqual(e.lastBonus, 0)
        XCTAssertEqual(e.score, 0)
        XCTAssertEqual(e.level, 1)
        XCTAssertEqual(e.phase, .playing)
    }

    func testRetryPenaltyIsFlooredAtZero() {
        let e = freshEngine()
        let p = firstPosition(in: e) { e.group(at: $0).count > 1 }!
        e.tapAndResolve(p)
        XCTAssertGreaterThan(e.score, 0)
        e.tick(seconds: 1.6 * 61)
        e.retryAfterLoss()
        XCTAssertEqual(e.score, 0)
    }

    func testRetryKeepsScoreAbovePenalty() {
        let e = GameEngine()
        e.startLevel(1, carriedScore: 10_000)
        e.tick(seconds: 1.6 * 61)
        XCTAssertEqual(e.phase, .lost)
        e.retryAfterLoss()
        XCTAssertEqual(e.score, 3_000)
        XCTAssertEqual(e.target, 3_000 + 7_600)
    }

    func testBonusNeedsMoreThanHundredPoints() {
        let e = GameEngine()
        e.startLevel(1, carriedScore: 0)
        e.startLevel(2, carriedScore: 100)
        XCTAssertEqual(e.lastBonus, 0)
    }

    func testHigherLevelUsesMoreColours() {
        let e = freshEngine(level: 13)
        XCTAssertEqual(e.colorCount, 6)
        XCTAssertTrue(e.allGems.contains { $0.color >= 3 })
    }

    // MARK: Helpers

    private func firstPosition(in e: GameEngine, where predicate: (Position) -> Bool) -> Position? {
        for row in 0..<9 {
            for col in 0..<9 {
                let p = Position(row: row, col: col)
                if predicate(p) { return p }
            }
        }
        return nil
    }

    private func playUntilWon(_ e: GameEngine) {
        var guardCount = 0
        while e.phase == .playing && guardCount < 400 {
            guardCount += 1
            guard let p = firstPosition(in: e, where: { e.group(at: $0).count > 1 }) else { return }
            e.tapAndResolve(p)
        }
    }
}
