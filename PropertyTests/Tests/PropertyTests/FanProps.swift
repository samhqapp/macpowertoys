import Foundation
import XCTest
@testable import MPTLogic

@MainActor
final class FanProps: XCTestCase {
    private func randomPoints(_ g: inout Gen) -> [FanCurve.Point] {
        (0..<g.int(0...12)).map { _ in
            let celsius = g.int(0...20) == 0 ? g.pick([Double.nan, .infinity, -.infinity]) : g.double(-20...120)
            let speed = g.int(0...20) == 0 ? g.pick([Double.nan, .infinity]) : g.double(-0.5...1.5)
            return FanCurve.Point(celsius: celsius, speed: speed)
        }
    }

    /// 394659f1, 259b2369, 598d81b6: saved or dragged points always become a valid curve.
    func testCurveInitAlwaysCleansPoints() {
        forAll("FanCurve.init cleans points") { g in
            let raw = randomPoints(&g)
            let points = FanCurve(points: raw).points
            guard !points.isEmpty else { return "\(raw): no points" }
            for (a, b) in zip(points, points.dropFirst()) where !(a.celsius < b.celsius && a.speed <= b.speed) {
                return "\(raw): points not rising \(a) \(b)"
            }
            for p in points where !(FanCurve.temperatureRange.lowerBound...FanCurve.userCeiling).contains(p.celsius)
                || !(0...1).contains(p.speed) {
                return "\(raw): point out of range \(p)"
            }
            return nil
        }
    }

    func testCurveInitIsIdempotentAndSurvivesCodable() throws {
        forAll("FanCurve.init idempotent and Codable round-trip") { g in
            let curve = FanCurve(points: randomPoints(&g))
            guard FanCurve(points: curve.points) == curve else { return "\(curve.points): second init changed it" }
            guard let data = try? JSONEncoder().encode(curve),
                  let back = try? JSONDecoder().decode(FanCurve.self, from: data), back == curve
            else { return "\(curve.points): Codable round-trip changed it" }
            return nil
        }
    }

    /// 394659f1 "never overshoots", 259b2369 "locked end at full speed": speed stays 0-1, never falls as heat rises,
    /// and is full from the locked end.
    func testCurveSpeedIsBoundedMonotoneAndLocked() {
        forAll("FanCurve.speed bounded, rising, full at the locked end", runs: Gen.runs / 4) { g in
            let curve = FanCurve(points: randomPoints(&g))
            var previous = -Double.infinity
            for step in 0...1_200 {
                let celsius = 20 + Double(step) * 0.1
                let speed = curve.speed(at: celsius)
                guard (0...1).contains(speed) else { return "\(curve.points) at \(celsius) °C: speed \(speed)" }
                guard speed >= previous - 1e-12 else { return "\(curve.points) at \(celsius) °C: fell to \(speed)" }
                previous = speed
                if celsius >= FanCurve.lockedEnd.celsius, speed != 1 { return "\(curve.points) at \(celsius) °C: \(speed)" }
            }
            for p in curve.points where abs(curve.speed(at: p.celsius) - p.speed) > 1e-9 {
                return "\(curve.points): misses its own point \(p)"
            }
            return nil
        }
    }

    /// 4c827b13 and the Hold chart entry: the drawn Hold curve is 0% 6 °C under, 50% at, and full 8 °C over the target.
    func testHoldDisplayCurveAnchorsExhaustive() {
        for target in stride(from: FanHold.range.lowerBound, through: FanHold.range.upperBound, by: 1) {
            let curve = FanHold.displayCurve(target: target)
            XCTAssertLessThanOrEqual(curve.points.count, FanCurve.maxPoints, "target \(target)")
            XCTAssertEqual(curve.speed(at: target - 6), 0, accuracy: 1e-12, "target \(target)")
            XCTAssertEqual(curve.speed(at: target), 0.5, accuracy: 1e-12, "target \(target)")
            XCTAssertEqual(curve.speed(at: target + 8), 1, accuracy: 1e-12, "target \(target)")
        }
    }

    /// 0b354dc3 and 04f6c368: Hold's PI loop keeps speed 0-1, moves at most one ramp step per tick, sits still inside
    /// the ±2 °C band, and keeps its target inside 40-70 °C.
    func testHoldLoopStaysBoundedAndCalm() {
        forAll("FanHold.next bounded, ramped, still in band") { g in
            var hold = FanHold(target: g.double(0...120), speed: g.double(-1...2))
            guard FanHold.range.contains(hold.target) else { return "init target \(hold.target)" }
            for tick in 0..<200 {
                if g.int(0...30) == 0 { hold.retarget(g.double(0...120)) }
                let before = hold.speed
                let celsius = g.double(20...110)
                let after = hold.next(celsius: celsius)
                guard (0...1).contains(after), (0...1).contains(hold.integral) else {
                    return "tick \(tick) at \(celsius) °C: speed \(after), integral \(hold.integral)"
                }
                guard abs(after - before) <= FanHold.ramp + 1e-12 else { return "tick \(tick): jumped \(before) to \(after)" }
                if abs(celsius - hold.target) <= FanHold.band, after != before {
                    return "tick \(tick): moved inside the band at \(celsius) °C, target \(hold.target)"
                }
            }
            return nil
        }
    }

    /// Bumpless start (0b354dc3): taking over never changes the fans' current speed on the first in-band tick.
    func testHoldStartsBumpless() {
        forAll("FanHold bumpless start") { g in
            let speed = g.double(0...1)
            var hold = FanHold(target: g.double(40...70), speed: speed)
            let after = hold.next(celsius: hold.target + g.double(-2...2))
            return after == speed ? nil : "start \(speed) became \(after)"
        }
    }
}

@MainActor
final class FanInputProps: XCTestCase {
    /// The Cool SMC entry: dead readings (-4, 0, 40 °C) and anything outside 20-110 °C (20-150 °C for a die) never count.
    func testDeadReadingsNeverCount() {
        forAll("FanTemperatures.live drops dead readings") { g in
            let raw = (0..<g.int(0...12)).map { _ in g.int(0...3) == 0 ? g.pick([-4, 0, 40, .nan, 150]) : g.double(-50...200) }
            for value in FanTemperatures.live(raw) where FanTemperatures.dropouts.contains(value) || !(20..<110).contains(value) {
                return "\(raw): kept \(value)"
            }
            let reading = FanTemperatures.reading(cpu: raw, gpu: raw)
            for value in [reading.cpu, reading.gpu, reading.hottest].compactMap(\.self) where !(20..<FanTemperatures.dieCeiling).contains(value) {
                return "\(raw): reading \(value)"
            }
            return nil
        }
    }

    /// eea81be3 and the one-core spike entry (45 speed jumps): one hot read moves the 20 s average by at most its share.
    func testOneSpikeMovesAverageByItsShare() {
        forAll("FanInput one spike is damped") { g in
            var input = FanInput()
            let base = g.double(30...70)
            for _ in 0..<g.int(1...60) { input.update(FanTemperatures(cpu: base, gpu: nil, hottest: base)) }
            let before = input.cpu ?? base
            let spike = g.double(70...109)
            input.update(FanTemperatures(cpu: spike, gpu: nil, hottest: base))
            let share = 1 - exp(-1 / FanInput.timeConstant)
            let moved = (input.cpu ?? 0) - before
            return moved <= share * (spike - before) + 1e-9 ? nil : "base \(base), spike \(spike): moved \(moved)"
        }
    }

    /// The safety: full speed only after 10 s in a row at 90 °C or more, released only below 85 °C.
    func testSafetyHoldsAndReleases() {
        forAll("FanInput hottest-core safety") { g in
            var input = FanInput()
            var hotRun = 0.0
            var forced = false
            for tick in 0..<120 {
                let hottest = g.pick([g.double(60...84.9), g.double(85...89.9), g.double(90...105)])
                let elapsed = g.double(0.5...3)
                input.update(FanTemperatures(cpu: 50, gpu: nil, hottest: hottest), elapsed: elapsed)
                hotRun = hottest >= FanInput.hotCelsius ? hotRun + elapsed : 0
                if hotRun >= FanInput.hotSeconds { forced = true } else if hottest < FanInput.releaseCelsius { forced = false }
                guard input.forcesFull == forced else { return "tick \(tick) at \(hottest) °C after \(hotRun) s hot: \(input.forcesFull)" }
                let speed = input.speed(.standard)
                guard (0...1).contains(speed), !forced || speed == 1 else { return "tick \(tick): speed \(speed), forced \(forced)" }
            }
            return nil
        }
    }

    /// CPU heat steps never go down as heat rises. Proved by exhaustive check on every 0.01 °C from 0 to 120 °C.
    func testCPUHeatStepsRiseExhaustive() {
        let order: [CPUHeat] = [.normal, .warm, .hot, .veryHot, .nearLimit]
        var previous = 0
        for hundredth in 0...12_000 {
            let celsius = Double(hundredth) / 100
            let rank = order.firstIndex(of: CPUHeat(celsius: celsius))!
            XCTAssertGreaterThanOrEqual(rank, previous, "\(celsius) °C")
            previous = rank
        }
    }
}
