import Foundation

/// Bit-exact clone of `java.util.Random`.
///
/// The original J2ME game builds its boards from `new Random(100)` and keeps drawing
/// from that one generator for the whole session, so reproducing the same sequence is
/// what makes level layouts match the phone version.
public struct JavaRandom {
    private var seed: Int64
    private static let multiplier: Int64 = 0x5DEECE66D
    private static let addend: Int64 = 0xB
    private static let mask: Int64 = (1 << 48) - 1

    public init(seed: Int64) {
        self.seed = (seed ^ JavaRandom.multiplier) & JavaRandom.mask
    }

    private mutating func next(_ bits: Int) -> Int32 {
        seed = (seed &* JavaRandom.multiplier &+ JavaRandom.addend) & JavaRandom.mask
        return Int32(truncatingIfNeeded: seed >> Int64(48 - bits))
    }

    /// `Random.nextInt()`
    public mutating func nextInt() -> Int32 {
        next(32)
    }

    /// `Random.nextInt(bound)` – uniform in `0..<bound`.
    public mutating func nextInt(_ bound: Int) -> Int {
        precondition(bound > 0, "bound must be positive")
        let b = Int32(bound)
        if b & (0 &- b) == b {
            return Int((Int64(b) &* Int64(next(31))) >> 31)
        }
        var bits: Int32
        var val: Int32
        repeat {
            bits = next(31)
            val = bits % b
        } while bits &- val &+ (b &- 1) < 0
        return Int(val)
    }
}
