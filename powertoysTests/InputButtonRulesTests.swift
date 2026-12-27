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

    func testExtraButtonsAndTiltFollowAppThenMouseThenGeneral() {
        for button in [5, 8, 31, InputButtonSettings.tiltLeft, InputButtonSettings.tiltRight] {
            var settings = InputButtonSettings()
            settings.set(.missionControl, button: button, mouse: nil)
            XCTAssertEqual(settings.action(button: button, app: "a", mouse: "m"), .missionControl)
            settings.set(.shortcut("33 256 ["), button: button, mouse: "m")
            XCTAssertEqual(settings.action(button: button, app: "a", mouse: "m"), .shortcut("33 256 ["))
            XCTAssertEqual(settings.action(button: button, app: "a", mouse: "other"), .missionControl)
            settings.apps["a"] = [button: .off]
            XCTAssertEqual(settings.action(button: button, app: "a", mouse: "m"), .off)
            XCTAssertTrue(settings.isActive)
            XCTAssertEqual(settings.remapsTilt, button < 0, "Only a tilt rule asks for scroll events")
        }
        var engine = InputButtonEngine()
        var settings = InputButtonSettings()
        settings.general = [31: .back]
        XCTAssertEqual(engine.handle(.press, button: 31, at: 1, context: .init(), settings: settings), .perform(.back))
        XCTAssertEqual(engine.handle(.release, button: 31, at: 1.1, context: .init(), settings: settings), .drop)
        settings.set(nil, button: 31, mouse: "m")
        XCTAssertTrue(settings.mice.isEmpty, "A mouse with no rules left is no longer configured")
    }

    func testSettingsSavedBeforeExtraButtonsStillLoad() throws {
        let saved = Data("""
        {"general":{"3":{"back":{}},"2":{"shortcut":{"_0":"33 256 ["}}},"apps":{"com.apple.Safari":{"4":{"off":{}}}},
         "mice":{"1133-1-A":{"4":{"forward":{}}}},"threeFingerTap":true,"modifierClick":"option"}
        """.utf8)
        let old = try JSONDecoder().decode(InputButtonSettings.self, from: saved)
        XCTAssertEqual(old.general, [3: .back, 2: .shortcut("33 256 [")])
        XCTAssertEqual(old.apps, ["com.apple.Safari": [4: .off]])
        XCTAssertEqual(old.mice, ["1133-1-A": [4: .forward]])
        XCTAssertTrue(old.threeFingerTap)
        XCTAssertEqual(old.modifierClick, .option)
        XCTAssertTrue(old.labels.isEmpty && old.found.isEmpty && old.names.isEmpty)

        var new = old
        new.set(.back, button: InputButtonSettings.tiltLeft, mouse: nil)
        new.add(9, mouse: "1133-1-A")
        new.rename(9, to: "Thumb button", mouse: "1133-1-A")
        XCTAssertEqual(try JSONDecoder().decode(InputButtonSettings.self, from: JSONEncoder().encode(new)), new)
    }

    func testControlsComeFromWhatTheMouseReports() {
        let plain = InputMouseControls(usages: [1, 2], pan: false)
        XCTAssertEqual(plain.buttons, [])
        let nine = InputMouseControls(usages: Set(1...9), pan: true)
        XCTAssertEqual(nine.buttons, Array(2...8))
        XCTAssertTrue(nine.tilts)
        XCTAssertEqual(InputMouseControls(usages: Set(1...20), pan: false).buttons.last, 19)
        let receiver = InputMouseControls(usages: Set(1...16), pan: true)
        XCTAssertEqual(receiver.buttons, [2, 3, 4], "A receiver names 16 buttons whatever mouse it has")
        XCTAssertFalse(receiver.tilts)
    }

    func testTheListShowsWhatEachMouseHas() {
        var settings = InputButtonSettings()
        let two = InputMouseControls(usages: [1, 2], pan: false)
        let five = InputMouseControls(usages: Set(1...5), pan: false)
        let nine = InputMouseControls(usages: Set(1...9), pan: true)
        let tilts = [InputButtonSettings.tiltLeft, InputButtonSettings.tiltRight]
        XCTAssertEqual(settings.listed(mouse: nil, controls: []), [])
        XCTAssertEqual(settings.listed(mouse: "two", controls: [two]), [])
        XCTAssertEqual(settings.listed(mouse: "five", controls: [five]), [3, 4, 2])
        XCTAssertEqual(settings.listed(mouse: "nine", controls: [nine]), [3, 4, 2, 5, 6, 7, 8] + tilts)
        XCTAssertEqual(settings.listed(mouse: nil, controls: [two, nine]), [3, 4, 2, 5, 6, 7, 8] + tilts)
        XCTAssertEqual(settings.listed(mouse: "away", controls: [nil]), [3, 4, 2])

        settings.add(11, mouse: "five")
        settings.add(InputButtonSettings.tiltRight, mouse: "five")
        XCTAssertEqual(settings.listed(mouse: "five", controls: [five]), [3, 4, 2, 11] + tilts, "A tilt brings both ways")
        XCTAssertEqual(settings.listed(mouse: "two", controls: [two]), [])
        settings.set(.back, button: 11, mouse: "five")
        settings.remove(11, mouse: "five")
        settings.remove(InputButtonSettings.tiltLeft, mouse: "five")
        XCTAssertEqual(settings, InputButtonSettings(), "Removing a button leaves nothing behind")
    }

    func testNamesAndProfiles() {
        var settings = InputButtonSettings()
        XCTAssertEqual([5, 6, -1, -2].map { settings.name(of: $0, mouse: nil) },
                       ["Button 6", "Button 7", "Wheel tilt left", "Wheel tilt right"])
        settings.rename(5, to: " Thumb button ", mouse: nil)
        settings.rename(5, to: "Gesture", mouse: "a")
        XCTAssertEqual(settings.name(of: 5, mouse: "a"), "Gesture")
        XCTAssertEqual(settings.name(of: 5, mouse: "b"), "Thumb button")
        settings.rename(5, to: "", mouse: "a")
        XCTAssertEqual(settings.name(of: 5, mouse: "a"), "Thumb button")
        settings.rename(5, to: "Button 6", mouse: nil)
        XCTAssertTrue(settings.labels.isEmpty, "The default name is not saved")

        settings.set(.back, button: 5, mouse: "away")
        settings.names["away"] = "M650"
        let connected = [InputMouseProfile(id: "a", name: "MX", controls: nil), InputMouseProfile(id: "a", name: "MX", controls: nil),
                         InputMouseProfile(id: "b", name: "MX", controls: nil)]
        XCTAssertEqual(settings.profiles(connected: connected).map(\.name), ["MX", "MX 2", "M650"])
    }

    func testATiltIsTheSidewaysWheelAndRunsOncePerTilt() {
        func tilt(_ x: Double, _ y: Double = 0, phase: Bool = false, inverted: Bool = false) -> Int? {
            InputButtonSettings.tilt(horizontal: x, vertical: y, hasPhase: phase, isInverted: inverted)
        }
        XCTAssertEqual(tilt(1), InputButtonSettings.tiltLeft)
        XCTAssertEqual(tilt(-1), InputButtonSettings.tiltRight)
        XCTAssertEqual(tilt(-1, inverted: true), InputButtonSettings.tiltLeft, "Natural scrolling flips the numbers")
        XCTAssertNil(tilt(0, 3))
        XCTAssertNil(tilt(2, 3))
        XCTAssertNil(tilt(5, phase: true), "Fingers on a trackpad or Magic Mouse")

        var gate = InputTiltGate()
        XCTAssertTrue(gate.starts(-1, at: 1))
        XCTAssertFalse(gate.starts(-1, at: 1.2))
        XCTAssertFalse(gate.starts(-1, at: 1.4), "A held tilt keeps sending")
        XCTAssertTrue(gate.starts(-2, at: 1.5))
        XCTAssertTrue(gate.starts(-2, at: 2))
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
