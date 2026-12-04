import Foundation
import XCTest
@testable import MPTLogic

/// Curve as `FanDriver` runs it each tick: `FanInput` (30 s averages and the safety), `FanLevel` (hysteresis and hold),
/// then `FanDriver.coolTarget` (ramp limits). The 2026-12-05 research: the old Balanced (Hold 58 °C) ran the fans at
/// about 4,000 RPM on a Mac that was not even warm.
@MainActor
final class FanControllerProps: XCTestCase {
    private static let (minimum, maximum) = (1_350.0, 5_777.0)
    private static let curves = FanCurvePreset.allCases.compactMap(\.curve)

    private static func reading(_ celsius: Double, hottest: Double? = nil) -> FanTemperatures {
        FanTemperatures(cpu: celsius, gpu: nil, hottest: hottest ?? celsius)
    }

    /// The input after one read: the first read starts the average at that value.
    private static func input(_ celsius: Double) -> FanInput {
        var input = FanInput()
        input.update(reading(celsius))
        return input
    }

    func testPresetPointsMatchTheResearch() {
        let table: [FanCurvePreset: [(Double, Double)]] = [
            .quiet: [(62, 0), (68, 0.1), (74, 0.3), (77, 0.6)],
            .balanced: [(58, 0), (64, 0.1), (70, 0.3), (76, 0.6)],
            .cool: [(50, 0), (56, 0.1), (62, 0.3), (70, 0.6), (78, 0.9)],
        ]
        for (preset, points) in table {
            XCTAssertEqual(preset.curve?.points.map(\.celsius), points.map(\.0), preset.name)
            XCTAssertEqual(preset.curve?.points.map(\.speed), points.map(\.1), preset.name)
        }
        XCTAssertEqual(FanCurve.standard, FanCurvePreset.balanced.curve, "Custom starts from Balanced")
        XCTAssertEqual(FanInput.timeConstant, 30)
        XCTAssertEqual(FanHold.defaultTarget, 64)
    }

    /// Every preset never falls as heat rises, stays under full speed below the locked end, and is full from it.
    func testPresetCurvesAreMonotoneAndUnderTheLockedEndExhaustive() {
        for curve in Self.curves {
            XCTAssertTrue(curve.points.allSatisfy { $0.celsius <= FanCurve.userCeiling })
            var previous = 0.0
            for hundredth in 2_000...10_000 {
                let celsius = Double(hundredth) / 100
                let speed = curve.speed(at: celsius)
                XCTAssertGreaterThanOrEqual(speed, previous - 1e-12, "\(curve.points) at \(celsius)")
                if celsius < FanCurve.lockedEnd.celsius { XCTAssertLessThan(speed, 1, "\(curve.points) at \(celsius)") }
                else { XCTAssertEqual(speed, 1, "\(curve.points) at \(celsius)") }
                previous = speed
            }
        }
    }

    /// No tick moves a fan more than 100 RPM up (1500 toward full speed) or 50 RPM down, and it stays in Mn...Mx.
    func testRampLimitHolds() {
        XCTAssertEqual(FanDriver.coolTarget(speed: 0.5, previous: 1_350, minimum: Self.minimum, maximum: Self.maximum), 1_450)
        XCTAssertEqual(FanDriver.coolTarget(speed: 0, previous: 3_000, minimum: Self.minimum, maximum: Self.maximum), 2_950)
        XCTAssertEqual(FanDriver.coolTarget(speed: 1, previous: 1_350, minimum: Self.minimum, maximum: Self.maximum), 2_850)
        forAll("coolTarget ramp limit") { g in
            var rpm = g.double(Self.minimum...Self.maximum).rounded()
            for tick in 0..<200 {
                let speed = g.int(0...8) == 0 ? 1 : g.double(0...1)
                let next = FanDriver.coolTarget(speed: speed, previous: rpm, minimum: Self.minimum, maximum: Self.maximum)
                let rise = speed >= 1 ? FanDriver.maxRise : FanDriver.coolRise
                guard (Self.minimum...Self.maximum).contains(next), next - rpm <= rise + 0.5,
                      rpm - next <= FanDriver.coolFall + 0.5 else { return "tick \(tick): \(rpm) to \(next) at \(speed)" }
                rpm = next
            }
            return nil
        }
    }

    func testHysteresisExample() {
        let curve = FanCurve.standard
        var level = FanLevel()
        let raised = level.next(Self.input(66), curve: curve)
        XCTAssertGreaterThan(raised, 0.1, "66 °C raises the speed")
        XCTAssertEqual(level.next(Self.input(64), curve: curve), raised, "2 °C lower keeps it")
        for _ in 0..<18 { XCTAssertEqual(level.next(Self.input(62), curve: curve), raised, "62 °C before 20 s keeps it") }
        XCTAssertEqual(level.next(Self.input(62), curve: curve), curve.speed(at: 65), accuracy: 1e-12,
                       "62 °C after 20 s drops to what the curve asks 3 °C warmer")
    }

    /// The speed never sits under what the curve asks; it falls only 20 s after its last rise, and only to what the
    /// curve asks 3 °C warmer (so the input fell at least 3 °C under the temperature that asked for the old speed).
    func testLevelHoldsBeforeEveryDrop() {
        forAll("FanLevel hold and hysteresis", runs: Gen.runs / 4) { g in
            let curve = g.pick(Self.curves)
            var input = FanInput()
            var level = FanLevel()
            var celsius = g.double(40...80)
            var lastRise = -Double.infinity
            var previous = 0.0
            for tick in 0..<300 {
                celsius = min(max(celsius + g.double(-2...2), 35), 85)
                input.update(Self.reading(celsius, hottest: celsius + 10))
                let now = Double(tick)
                let next = level.next(input, curve: curve)
                let asked = input.speed(curve)
                guard next >= asked - 1e-12 else { return "tick \(tick): \(next) under the request \(asked)" }
                if next > previous { lastRise = now }
                if next < previous {
                    guard now - lastRise >= FanCurve.holdSeconds else { return "tick \(tick): fell \(now - lastRise) s after a rise" }
                    guard abs(next - input.speed(curve, warmer: FanCurve.hysteresis)) < 1e-12 else {
                        return "tick \(tick): fell to \(next), not the 3 °C warmer request"
                    }
                }
                previous = next
            }
            return nil
        }
    }

    /// 90 °C on the hottest core for 10 s means full speed, climbing at 1500 RPM a second, whatever the average says.
    func testSafetyForcesFullSpeed() {
        forAll("hottest-core safety") { g in
            var input = FanInput()
            var level = FanLevel()
            let curve = g.pick(Self.curves)
            var rpm = g.double(Self.minimum...Self.maximum).rounded()
            for _ in 0..<g.int(0...30) {
                input.update(Self.reading(g.double(40...60)))
                rpm = FanDriver.coolTarget(speed: level.next(input, curve: curve), previous: rpm,
                                           minimum: Self.minimum, maximum: Self.maximum)
            }
            for second in 1...14 {
                input.update(Self.reading(g.double(40...60), hottest: g.double(90...105)))
                let before = rpm
                rpm = FanDriver.coolTarget(speed: level.next(input, curve: curve), previous: rpm,
                                           minimum: Self.minimum, maximum: Self.maximum)
                if second >= Int(FanInput.hotSeconds) {
                    guard level.level == 1 else { return "\(second) s at 90 °C: level \(level.level)" }
                    guard rpm == min(before + FanDriver.maxRise, Self.maximum) else { return "\(second) s: \(before) to \(rpm)" }
                }
            }
            return nil
        }
    }

    /// The bug to check (2026-12-05: the fans ran at about 4,000 RPM while the palm rest read 31 °C). Replays the
    /// research trace (16 min, 60 s of two busy cores at 600-660 s) through the real controller and checks each preset
    /// against the Python simulation of the proposal (`analyze.py`, straight lines between points).
    func testResearchTraceReplayStaysQuiet() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fan-trace-m4pro-2026-12-05.csv")
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst().map { line in
            line.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        }
        XCTAssertEqual(rows.count, 960)
        // Simulated: mean RPM, peak RPM, rise-and-fall swings of 250 RPM and of 150 RPM.
        let simulated: [FanCurvePreset: (mean: Double, peak: Double, swings: Int, small: Int)] = [
            .quiet: (1_433, 1_740, 1, 2), .balanced: (1_628, 2_277, 3, 4), .cool: (2_522, 3_555, 4, 4),
        ]
        for (preset, sim) in simulated {
            var input = FanInput()
            var level = FanLevel()
            var rpm = Self.minimum
            var series: [Double] = []
            for row in rows {
                input.update(FanTemperatures(cpu: row[1], gpu: row[2], hottest: row[3]))
                rpm = FanDriver.coolTarget(speed: level.next(input, curve: preset.curve!), previous: rpm,
                                           minimum: Self.minimum, maximum: Self.maximum)
                series.append(rpm)
            }
            let mean = series.reduce(0, +) / Double(series.count), peak = series.max() ?? 0
            let swings = Self.swings(series, 250), small = Self.swings(series, 150)
            print("replay \(preset.name): mean \(Int(mean)), peak \(Int(peak)), swings \(swings), small \(small)")
            XCTAssertLessThanOrEqual(mean, sim.mean * 1.05, preset.name)
            XCTAssertLessThanOrEqual(peak, sim.peak * 1.05, preset.name)
            XCTAssertLessThanOrEqual(swings, sim.swings + 1, preset.name)
            XCTAssertLessThanOrEqual(small, sim.small + 1, preset.name)
            if preset == .balanced { XCTAssertLessThan(peak, 2_500, "Balanced never passes 2,500 RPM on this trace") }
        }
    }

    /// `analyze.py swings`: a rise of at least `threshold` RPM followed by a fall of at least `threshold`.
    private static func swings(_ series: [Double], _ threshold: Double) -> Int {
        var legs: [Int] = [], direction = 0, extreme = series[0]
        let start = series[0]
        for value in series.dropFirst() {
            switch direction {
            case 0: if abs(value - start) >= threshold { direction = value > start ? 1 : -1; extreme = value }
            case 1: if value > extreme { extreme = value } else if extreme - value >= threshold { legs.append(1); direction = -1; extreme = value }
            default: if value < extreme { extreme = value } else if value - extreme >= threshold { legs.append(-1); direction = 1; extreme = value }
            }
        }
        if direction != 0 { legs.append(direction) }
        return zip(legs, legs.dropFirst()).filter { $0 == 1 && $1 == -1 }.count
    }

    func testSwingCounterMatchesTheResearchScript() {
        XCTAssertEqual(Self.swings([1_350, 1_350, 1_350], 250), 0)
        XCTAssertEqual(Self.swings([1_350, 2_000, 1_350, 2_000, 1_350], 250), 2)
        XCTAssertEqual(Self.swings([1_350, 1_500, 1_400, 1_550], 250), 0)
    }
}
