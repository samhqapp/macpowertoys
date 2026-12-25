import XCTest
@testable import powertoys

final class InputButtonRulesTests: XCTestCase {
    func testAppRuleBeatsMouseMapBeatsGeneral() {
        var settings = InputButtonSettings()
        XCTAssertFalse(settings.isActive)
        settings.general = [3: .back]
        settings.mice = ["mouse": [3: .forward]]
        settings.apps = ["com.apple.Safari": [3: .system]]
        XCTAssertEqual(settings.action(button: 3, app: nil, mouse: nil), .back)
        XCTAssertEqual(settings.action(button: 3, app: "other", mouse: "mouse"), .forward)
        XCTAssertEqual(settings.action(button: 3, app: "com.apple.Safari", mouse: "mouse"), .system)
        XCTAssertEqual(settings.action(button: 4, app: nil, mouse: nil), .system)
        XCTAssertTrue(settings.isActive)
    }

    func testSettingsRoundTripAndMissingKeysKeepDefaults() throws {
        var settings = InputButtonSettings()
        settings.general = [4: .shortcut("33 256 [")]
        settings.apps = ["a": [2: .autoscroll]]
        settings.threeFingerTap = true
        let restored = try JSONDecoder().decode(InputButtonSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored, settings)
        XCTAssertEqual(try JSONDecoder().decode(InputButtonSettings.self, from: Data("{}".utf8)), InputButtonSettings())
        let old = InputDevicesSettings.decoded(from: Data(#"{"scrollControlEnabled":true,"eventOverride":"automatic","mouse":{},"trackpad":{}}"#.utf8))
        XCTAssertTrue(old.scrollControlEnabled)
        XCTAssertNil(old.buttons)
    }

    func testGhostClickIsDroppedWithItsReleaseAndCounted() {
        var filter = InputClickFilter()
        XCTAssertTrue(filter.press(0, at: 1, within: 0.05))
        XCTAssertTrue(filter.release(0, at: 1.1))
        XCTAssertFalse(filter.press(0, at: 1.12, within: 0.05))
        XCTAssertFalse(filter.release(0, at: 1.13))
        XCTAssertTrue(filter.press(1, at: 1.14, within: 0.05), "Buttons are filtered one by one")
        XCTAssertTrue(filter.press(0, at: 1.3, within: 0.05), "A human double click passes")
        XCTAssertTrue(filter.release(0, at: 1.4))
        XCTAssertEqual(filter.blocked, 1)
    }

    func testEngineKeepsOnePressAndItsReleaseTogether() {
        var engine = InputButtonEngine()
        var settings = InputButtonSettings()
        settings.general = [3: .back]
        settings.threeFingerClick = true
        var context = InputButtonEngine.Context(fingers: 3)

        XCTAssertEqual(engine.handle(.press, button: 0, at: 1, context: context, settings: settings), .asMiddle)
        context.fingers = 1
        XCTAssertEqual(engine.handle(.drag, button: 0, at: 1.1, context: context, settings: settings), .asMiddle)
        XCTAssertEqual(engine.handle(.release, button: 0, at: 1.2, context: context, settings: settings), .asMiddle)
        XCTAssertEqual(engine.handle(.press, button: 0, at: 2, context: context, settings: settings), .pass)
        XCTAssertEqual(engine.handle(.release, button: 0, at: 2.1, context: context, settings: settings), .pass)
        XCTAssertEqual(engine.handle(.press, button: 3, at: 3, context: context, settings: settings), .perform(.back))
        XCTAssertEqual(engine.handle(.release, button: 3, at: 3.1, context: context, settings: settings), .drop)
        context.modifierHeld = true
        XCTAssertEqual(engine.handle(.press, button: 0, at: 4, context: context, settings: settings), .asMiddle)
        XCTAssertEqual(engine.handle(.press, button: 1, at: 4, context: context, settings: settings), .pass)
    }

    func testThreeFingerTapButNotASwipeAClickOrAHold() {
        func tap(move: Double = 0, hold: Double = 0.1, clicks: Bool = false, fingers: Int = 3) -> Bool {
            var detector = InputTapDetector()
            _ = detector.frame(fingers: fingers, x: 0.5, y: 0.5, at: 0)
            if clicks { detector.clicked() }
            _ = detector.frame(fingers: fingers, x: 0.5 + move, y: 0.5, at: hold / 2)
            return detector.frame(fingers: 0, x: 0, y: 0, at: hold)
        }
        XCTAssertTrue(tap())
        XCTAssertFalse(tap(move: 0.1))
        XCTAssertFalse(tap(hold: 0.5))
        XCTAssertFalse(tap(clicks: true))
        XCTAssertFalse(tap(fingers: 4))
    }

    func testForceClickTurnsTheHeldLeftPressIntoAMiddlePressOnce() throws {
        var engine = InputButtonEngine()
        var settings = InputButtonSettings()
        let context = InputButtonEngine.Context()
        XCTAssertFalse(settings.forceClick, "Off by default")
        _ = engine.handle(.press, button: 0, at: 1, context: context, settings: settings)
        XCTAssertFalse(engine.forceClick(settings: settings))
        settings.forceClick = true
        XCTAssertTrue(settings.isActive, "The tap must exist for Force Click alone")
        XCTAssertTrue(engine.forceClick(settings: settings))
        XCTAssertFalse(engine.forceClick(settings: settings), "Pressure events repeat")
        XCTAssertEqual(engine.handle(.drag, button: 0, at: 1.1, context: context, settings: settings), .asMiddle)
        XCTAssertEqual(engine.handle(.release, button: 0, at: 1.2, context: context, settings: settings), .asMiddle)
        XCTAssertFalse(engine.forceClick(settings: settings), "Nothing is held")
        XCTAssertEqual(engine.handle(.press, button: 0, at: 2, context: context, settings: settings), .pass)

        let restored = try JSONDecoder().decode(InputButtonSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(restored.forceClick)
    }

    func testForceClickCancelsAwayFromThePressAndNeverAfterADrag() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(InputForceClick.cancelPoint(from: CGPoint(x: 10, y: 10), in: display), CGPoint(x: 1400, y: 860))
        XCTAssertEqual(InputForceClick.cancelPoint(from: CGPoint(x: 1400, y: 800), in: display), CGPoint(x: 40, y: 40))
        XCTAssertTrue(InputForceClick.isStill(from: .zero, to: CGPoint(x: 3, y: 4)))
        XCTAssertFalse(InputForceClick.isStill(from: .zero, to: CGPoint(x: 6, y: 6)))
    }

    func testAutoscrollHasADeadZoneAndATopSpeed() {
        XCTAssertEqual(InputAutoscroll.delta(offset: 5), 0)
        XCTAssertEqual(InputAutoscroll.delta(offset: 28), -3, accuracy: 0.001)
        XCTAssertEqual(InputAutoscroll.delta(offset: -28), 3, accuracy: 0.001)
        XCTAssertEqual(InputAutoscroll.delta(offset: 10_000), -InputAutoscroll.fastest)
    }

    func testCleaningLockSwallowsKeysAndAlwaysHasAWayOut() {
        var lock = InputCleaningLock()
        XCTAssertFalse(lock.isLocked, "Off after every launch")
        XCTAssertFalse(lock.swallows(key: 0, isDown: true, at: 0))
        lock.lock(at: 0)
        XCTAssertTrue(lock.swallows(key: 0, isDown: true, at: 1))
        XCTAssertTrue(lock.swallows(key: 0, isDown: false, at: 1.1))
        XCTAssertFalse(lock.swallows(key: 1, isDown: false, at: 1.2), "Held before the lock, so it can be released")

        XCTAssertTrue(lock.swallows(key: InputCleaningLock.escapeKey, isDown: true, at: 2))
        XCTAssertTrue(lock.swallows(key: InputCleaningLock.escapeKey, isDown: true, at: 4), "Key repeat keeps the first time")
        XCTAssertFalse(lock.expire(at: 4.9))
        XCTAssertTrue(lock.expire(at: 5))
        XCTAssertFalse(lock.isLocked)

        lock.lock(at: 10)
        _ = lock.swallows(key: InputCleaningLock.escapeKey, isDown: true, at: 11)
        _ = lock.swallows(key: InputCleaningLock.escapeKey, isDown: false, at: 12)
        XCTAssertFalse(lock.expire(at: 20), "Releasing Escape starts the hold again")
        XCTAssertTrue(lock.expire(at: 10 + InputCleaningLock.timeout))
    }
}
