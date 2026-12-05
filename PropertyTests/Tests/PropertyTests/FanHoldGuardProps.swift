import Foundation
import XCTest
@testable import MPTLogic

/// Max and every manual mode stay on until the user changes them. Each property runs on the real `FanHoldGuard`
/// (must pass) and on the old rule or a broken guard (must fail), so the check can still catch the bug.
@MainActor
final class FanHoldGuardProps: XCTestCase {
    private typealias Step = (Bool) -> FanHoldGuard.Action

    private func real() -> Step {
        var guardState = FanHoldGuard()
        return { guardState.tick(healthy: $0) }
    }

    /// The old driver: two bad read-backs in a row returned the fans to Auto.
    private func oldRule() -> Step {
        var bad = 0
        return { healthy in
            bad = healthy ? 0 : bad + 1
            return bad >= 2 ? .giveUp : .write
        }
    }

    /// A guard that takes control back every tick and never stops.
    private func endless() -> Step { { $0 ? .write : .reassert } }

    /// A guard that stops trying and waits forever without telling anyone.
    private func silent() -> Step {
        var tried = false
        return { healthy in
            if healthy { tried = false; return .write }
            defer { tried = true }
            return tried ? .wait : .reassert
        }
    }

    // 1-2 bad ticks between good ones never end manual control, and the first bad tick takes control back.
    private func transientProblem(_ make: () -> Step) -> String? {
        var g = Gen(seed: 7)
        for _ in 0..<200 {
            let step = make()
            var trace: [Bool] = []
            for _ in 0..<g.int(1...12) {
                trace += Array(repeating: true, count: g.int(1...5))
                trace += Array(repeating: false, count: g.int(1...2))
            }
            var previousHealthy = true
            for healthy in trace {
                let action = step(healthy)
                if action == .giveUp { return "\(trace): gave up on a short problem" }
                if !healthy, previousHealthy, action != .reassert { return "\(trace): first bad tick did \(action)" }
                previousHealthy = healthy
            }
        }
        return nil
    }

    // A lasting problem gets a bounded number of tries with growing waits, then the Fix notice, and stays there.
    private func lastingProblem(_ make: () -> Step) -> String? {
        let step = make()
        let actions = (0..<200).map { _ in step(false) }
        let tries = actions.indices.filter { actions[$0] == .reassert }
        guard (1...FanHoldGuard.backoff.count).contains(tries.count) else { return "\(tries.count) tries" }
        let gaps = zip(tries, tries.dropFirst()).map { $1 - $0 }
        guard gaps == gaps.sorted(), (gaps.max() ?? 1) <= FanHoldGuard.backoff.max()! + 1 else { return "waits \(gaps)" }
        guard let end = actions.firstIndex(of: .giveUp) else { return "never showed the Fix notice" }
        guard end <= FanHoldGuard.backoff.reduce(0, +) + FanHoldGuard.backoff.count + 1 else { return "gave up at tick \(end)" }
        guard actions[end...].allSatisfy({ $0 == .giveUp }) else { return "left the Fix notice" }
        return nil
    }

    func testShortProblemsNeverEndManualControl() {
        XCTAssertNil(transientProblem(real))
        XCTAssertNotNil(transientProblem(oldRule), "the old two-strikes rule must fail this check")
    }

    func testTriesAreBoundedWithGrowingWaits() {
        XCTAssertNil(lastingProblem(real))
        XCTAssertNotNil(lastingProblem(endless), "a guard that retries every tick must fail this check")
    }

    func testLastingProblemEndsInTheFixNoticeNeverSilently() {
        XCTAssertNil(lastingProblem(real))
        XCTAssertNotNil(lastingProblem(silent), "a guard that waits forever must fail this check")
    }

    func testControlComingBackResetsTheTries() {
        forAll("good tick resets the tries") { g in
            var guardState = FanHoldGuard()
            for _ in 0..<g.int(1...30) { _ = guardState.tick(healthy: false) }
            guard guardState.tick(healthy: true) == .write, guardState.attempts == 0 else { return "tries kept after control came back" }
            return guardState.tick(healthy: false) == .reassert ? nil : "a new problem did not take control back at once"
        }
    }

    /// Arguments: the saved mode is manual, sleep paused it, the fans read Auto.
    private func wakeProblem(_ reapplies: (Bool, Bool, Bool) -> Bool) -> String? {
        if !reapplies(true, true, false) { return "skipped a mode that sleep paused while the fans still read manual" }
        if !reapplies(true, false, true) { return "skipped a mode that macOS took back during sleep" }
        if reapplies(false, true, true) { return "took control for a saved Auto" }
        if reapplies(true, false, false) { return "took control again while it still held" }
        return nil
    }

    func testWakeAppliesTheSavedModeAgain() {
        XCTAssertNil(wakeProblem(FanHoldGuard.reappliesAfterWake(savedIsManual:pausedForSleep:fansOnAuto:)))
        XCTAssertNotNil(wakeProblem { saved, _, onAuto in saved && onAuto }, "the old wake rule must fail this check")
    }
}
