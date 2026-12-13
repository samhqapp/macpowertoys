import Foundation
import XCTest
@testable import MPTLogic

/// The owner's 2026-12-05 Fan picks: the heat alert never spams, a Fixed slider never asks a fan for a speed outside
/// its own range, and an unnamed sensor shows as "Sensor <KEY>".
@MainActor
final class FanPicksProps: XCTestCase {
    func testAlertNeverSendsTwiceInsideTheCooldownAndOnlyAtTheLine() {
        forAll("FanAlertGate sends at most once per cooldown, only at or over the line") { g in
            let alert = FanAlert(sensor: .hottestCore, celsius: g.int(FanAlert.range), boost: g.bool(), enabled: g.bool())
            var gate = FanAlertGate()
            var now = g.double(0...1_000_000)
            var sent: [TimeInterval] = []
            for _ in 0..<g.int(1...400) {
                now += g.pick([1, 5, 5, 5, 30, 120, 700])
                let reading = g.pick([g.double(20...120), Double(alert.celsius), Double(alert.celsius) - FanAlert.cooler, .nan])
                guard gate.shouldSend(reading, alert: alert, now: now) else { continue }
                guard alert.enabled else { return "sent at \(reading) °C with the alert off" }
                guard reading >= Double(alert.celsius) else { return "sent at \(reading) °C under the \(alert.celsius) °C line" }
                if let last = sent.last, now - last < FanAlert.cooldown { return "two alerts \(now - last) s apart" }
                sent.append(now)
            }
            return nil
        }
    }

    func testFixedTargetStaysInsideEachFansRange() {
        forAll("FanFixed.target is inside Mn-Mx and keeps an in-range pick") { g in
            let minimum = g.double(0...3_000), maximum = minimum + g.double(1...6_000)
            let rpm = (0..<g.int(0...4)).map { _ in g.pick([g.double(-10_000...20_000), .nan, .infinity, -.infinity, minimum, maximum]) }
            let index = g.int(0...4)
            let target = FanFixed.target(rpm, fan: index, minimum: minimum, maximum: maximum)
            guard target >= minimum.rounded(.down), target <= maximum.rounded(.up) else {
                return "fan \(index) asked \(target) outside \(minimum)...\(maximum)"
            }
            if rpm.indices.contains(index), (minimum...maximum).contains(rpm[index]), target != rpm[index].rounded() {
                return "in-range \(rpm[index]) became \(target)"
            }
            let saved = rpm.filter(\.isFinite).map { String(Int($0.rounded())) }.joined(separator: ",")
            guard FanFixed.parse(saved) ?? [] == rpm.filter(\.isFinite).map({ $0.rounded() }) else { return "\(saved) does not parse back" }
            return nil
        }
        XCTAssertNil(FanFixed.parse(""), "An empty save means Fixed is off")
        XCTAssertEqual(FanFixed.parse("3240,3240"), [3240, 3240])
    }

    func testUnnamedKeyShowsAsSensorKeyInTheLastGroup() {
        let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        forAll("An unnamed live key is labeled Sensor <KEY> under Unlabeled", runs: Gen.runs / 4) { g in
            let keys = Array(Set((0..<g.int(1...30)).map { _ in "T" + String((0..<3).map { _ in g.pick(letters) }) })).sorted()
            let entries = FanSensorCatalog.entries(for: keys)
            for key in keys where !FanSensorCatalog.isNamed(key) {
                guard let entry = entries[key] else { return "\(key): no row" }
                guard entry == FanSensorCatalog.Entry(name: "Sensor \(key)", group: "Unlabeled", symbol: "thermometer.medium") else {
                    return "\(key): \(entry)"
                }
                guard FanSensor.key(key).detail == key else { return "\(key): detail is not the key" }
            }
            return nil
        }
        XCTAssertEqual(FanSensorCatalog.groups.last, "Unlabeled", "Unlabeled is the menu's last group")
        XCTAssertEqual(FanSensorCatalog.entries(for: ["TD00"])["TD00"]?.name, "Sensor TD00")
    }
}
