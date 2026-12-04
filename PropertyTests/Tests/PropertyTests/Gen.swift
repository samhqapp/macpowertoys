import Foundation
import XCTest

/// SplitMix64: a tiny seeded generator, so every failure replays from its seed. Set PROPS_SEED to try another run.
struct Gen: RandomNumberGenerator {
    static let seed: UInt64 = ProcessInfo.processInfo.environment["PROPS_SEED"].flatMap { UInt64($0) } ?? 0x5EED_2026_1204
    static let runs = ProcessInfo.processInfo.environment["PROPS_RUNS"].flatMap { Int($0) } ?? 2_000

    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func double(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func bool() -> Bool { Bool.random(using: &self) }
    mutating func pick<T>(_ items: [T]) -> T { items[int(0...items.count - 1)] }
    /// A value on a grid of `step`, so edge values (whole and half points) come up often.
    mutating func grid(_ range: ClosedRange<Double>, step: Double) -> Double {
        let count = Int((range.upperBound - range.lowerBound) / step)
        return range.lowerBound + Double(int(0...count)) * step
    }
}

/// Runs `body` on `Gen.runs` fresh generators. The failure message names the seed and run, so one case replays alone.
func forAll(_ name: String, runs: Int = Gen.runs, file: StaticString = #filePath, line: UInt = #line,
            _ body: (inout Gen) -> String?) {
    for run in 0..<runs {
        let runSeed = Gen.seed &+ UInt64(run) &* 0x1_0000_0001
        var gen = Gen(seed: runSeed)
        if let failure = body(&gen) {
            XCTFail("\(name) broke on \(failure) (seed \(runSeed), run \(run))", file: file, line: line)
            return
        }
    }
}
