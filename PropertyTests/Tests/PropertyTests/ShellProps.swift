import AppKit
import Foundation
import XCTest
@testable import MPTLogic

@MainActor
final class QuitProps: XCTestCase {
    /// 5f57cace, 9ccd5fbd, f84b2572: logs and Fan never block quit; logout, restart, and shutdown always quit; a failed
    /// save of user data asks only when the owner can see it. Proved by exhaustive check (4 steps x 2 x 2).
    func testQuitDecisionExhaustive() {
        for step in AppShutdownStep.allCases {
            for systemQuit in [false, true] {
                for active in [false, true] {
                    let decision = QuitDecision.after(failed: step, systemQuit: systemQuit, appIsActive: active)
                    let expected: QuitDecision = !step.holdsUserState || systemQuit ? .terminate : active ? .ask : .cancel
                    XCTAssertEqual(decision, expected, "\(step) system \(systemQuit) active \(active)")
                }
            }
        }
        XCTAssertEqual(Set(AppShutdownStep.allCases.filter(\.holdsUserState)), [.colorPicker, .rsync])
    }
}

@MainActor
final class WindowFrameProps: XCTestCase {
    private func rect(_ g: inout Gen, origin: ClosedRange<Double> = -6_000...6_000, size: ClosedRange<Double> = 1...4_000) -> NSRect {
        NSRect(x: g.grid(origin, step: 0.5), y: g.grid(origin, step: 0.5), width: g.grid(size, step: 0.5), height: g.grid(size, step: 0.5))
    }

    private func inside(_ inner: NSRect, _ outer: NSRect) -> Bool {
        inner.minX >= outer.minX && inner.minY >= outer.minY && inner.maxX <= outer.maxX && inner.maxY <= outer.maxY
    }

    /// dcb87546, 9624f7d4 and the bad-saved-frame entry: a clamped frame always fits the visible frame (negative and
    /// large multi-monitor coordinates too), and clamping twice changes nothing.
    func testClampFitsAndIsIdempotent() {
        forAll("clamped fits and is idempotent") { g in
            let frame = rect(&g), screen = rect(&g, size: 200...4_000)
            let once = WindowStateManager.clamped(frame, to: screen)
            guard inside(once, screen) else { return "\(frame) on \(screen): \(once)" }
            guard WindowStateManager.clamped(once, to: screen) == once else { return "\(frame) on \(screen): not idempotent" }
            if inside(frame, screen), once != frame { return "\(frame) on \(screen): moved a frame that already fit" }
            return nil
        }
    }

    /// dcb87546: a restored window always lands whole on one of the screens that still exist.
    func testRestoreLandsOnASurvivingScreen() {
        forAll("frameOnSurvivingScreen lands on a screen") { g in
            let screens = (0..<g.int(1...4)).map { _ in rect(&g, size: 200...4_000) }
            let frame = rect(&g)
            let current = g.bool() ? screens[g.int(0...screens.count - 1)] : nil
            let restored = WindowStateManager.frameOnSurvivingScreen(frame, visibleFrames: screens, currentScreen: current)
            return screens.contains { inside(restored, $0) } ? nil : "\(frame) on \(screens): \(restored)"
        }
    }

    /// 9624f7d4: a fixed applet keeps its saved top-left corner and its own size.
    func testPositionOnlyKeepsTopLeft() {
        forAll("positionOnlyFrame keeps top-left") { g in
            let saved = rect(&g), size = rect(&g).size
            let frame = WindowStateManager.positionOnlyFrame(saved: saved, currentSize: size)
            return frame.minX == saved.minX && frame.maxY == saved.maxY && frame.size == size ? nil : "\(saved) \(size): \(frame)"
        }
    }
}

@MainActor
final class AttentionBudgetProps: XCTestCase {
    private func activity(_ g: inout Gen) -> MenuBarAttentionBudget.Activity {
        switch g.int(0...5) {
        case 0: .idle
        case 1: .paused
        case 2: .failed
        case 3: .running(eta: nil)
        default: .running(eta: g.double(20...20_000))
        }
    }

    /// 64d56386 and DESIGN.md "Attention budget": the window is 8% of the ETA within 20 s to 4 min, 45 s without one.
    func testWindowLengthWithinBounds() {
        forAll("windowLength within 20 s to 4 min") { g in
            let eta = g.double(20...1_000_000)
            let length = MenuBarAttentionBudget.windowLength(eta: eta)
            let longer = MenuBarAttentionBudget.windowLength(eta: eta + g.double(0...10_000))
            return (20...240).contains(length) && longer >= length ? nil : "eta \(eta): \(length), longer \(longer)"
        }
    }

    /// 6ebc07a3, 9d6cb068, 315d91c5: with motion off nothing moves; errors show the error glyph; paused and idle never
    /// animate; Awake never plays a finish cycle; and with an ETA of 20 s or more, motion ends 4 min after it starts.
    func testGlyphRules() {
        forAll("attention budget glyph rules", runs: Gen.runs / 2) { g in
            let policy: MenuBarAttentionBudget.Policy = g.bool() ? .transfer : .awake
            var budget = MenuBarAttentionBudget(policy: policy)
            var now = Date(timeIntervalSinceReferenceDate: 0)
            var lastStart: Date?
            var wasRunning = false
            for tick in 0..<300 {
                now = now.addingTimeInterval(g.pick([1, 5, 30, 120, 900]))
                let next = activity(&g), motion = g.int(0...4) != 0
                let isRunning = if case .running = next { true } else { false }
                if isRunning, !wasRunning { lastStart = now }
                let glyph = budget.update(next, now: now, motionAllowed: motion)
                wasRunning = isRunning
                let where_ = "\(policy) tick \(tick) \(next) motion \(motion): \(glyph)"
                if !motion, glyph == .animating || glyph == .finishing { return where_ }
                if next == .failed, glyph != .error { return where_ }
                if next == .paused || next == .idle, glyph == .animating || glyph == .working { return where_ }
                if policy == .awake, glyph == .finishing { return where_ }
                if glyph == .animating, let start = lastStart, now.timeIntervalSince(start) >= MenuBarAttentionBudget.longWindow {
                    return where_ + " still moving \(now.timeIntervalSince(start)) s after start"
                }
            }
            return nil
        }
    }
}

@MainActor
final class RulerTimerProps: XCTestCase {
    /// The hidden-ruler 30 Hz timer entry: the timer runs only while a ruler is visible, nothing is suspended, and the
    /// app state is known; then foreground speed when active. Checked on random event orders.
    func testMouseTickTimerOnlyWhenNeeded() {
        forAll("MouseTickTimerPolicy runs only when needed") { g in
            let policy = MouseTickTimerPolicy(foregroundInterval: 1.0 / 30, backgroundInterval: 1.0 / 5)
            let owners = (0..<3).map { _ in NSObject() }
            var known = false, active = false, visible = false
            var suspended = Set<ObjectIdentifier>()
            for step in 0..<60 {
                switch g.int(0...4) {
                case 0: policy.applicationDidBecomeActive(); known = true; active = true
                case 1: policy.applicationDidResignActive(); known = true; active = false
                case 2: visible = g.bool(); policy.updateVisibleRulers(visible)
                case 3: let o = g.pick(owners); policy.suspend(owner: o); suspended.insert(ObjectIdentifier(o))
                default: let o = g.pick(owners); policy.resume(owner: o); suspended.remove(ObjectIdentifier(o))
                }
                let expected: TimeInterval? = known && visible && suspended.isEmpty ? (active ? 1.0 / 30 : 1.0 / 5) : nil
                if policy.desiredInterval != expected { return "step \(step): \(String(describing: policy.desiredInterval)) not \(String(describing: expected))" }
            }
            return nil
        }
    }
}

final class OrderedWriterProps: XCTestCase {
    /// 3f19b12f, 859e5a15, d44a62fc: Cloud Sync snapshots land in revision order. However the writes interleave, the
    /// file ends with the newest revision's bytes.
    func testNewestRevisionWins() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mpt-props-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var g = Gen(seed: Gen.seed)
        for run in 0..<200 {
            let url = folder.appendingPathComponent("\(run).json")
            let writer = OrderedAtomicFileWriter()
            let revisions = (1...g.int(1...12)).shuffled(using: &g)
            await withTaskGroup(of: Void.self) { group in
                for revision in revisions {
                    group.addTask { try? await writer.write(Data("\(revision)".utf8), revision: revision, to: url) }
                }
            }
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(text, "\(revisions.max()!)", "run \(run) order \(revisions) (seed \(Gen.seed))")
        }
    }
}
