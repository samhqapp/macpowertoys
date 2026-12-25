import CoreGraphics
import XCTest
@testable import MPTLogic

final class InputButtonProps: XCTestCase {
    private func settings(_ g: inout Gen) -> InputButtonSettings {
        var settings = InputButtonSettings()
        func map(_ g: inout Gen) -> [Int: InputButtonAction] {
            var map: [Int: InputButtonAction] = [:]
            for button in 2...4 where g.bool() { map[button] = g.pick(InputButtonAction.fixed + [.shortcut("33 256 [")]) }
            return map
        }
        settings.general = map(&g)
        if g.bool() { settings.apps = ["app": map(&g)] }
        if g.bool() { settings.mice = ["mouse": map(&g)] }
        settings.threeFingerClick = g.bool()
        settings.threeFingerTap = g.bool()
        settings.modifierClick = g.pick(InputClickModifier.allCases)
        settings.forceClick = g.bool()
        settings.clickFilter = g.bool()
        settings.clickFilterMilliseconds = g.grid(InputButtonSettings.filterRange, step: 5)
        return settings
    }

    func testSavedSettingsComeBackAsTheyWere() {
        forAll("button settings round trip") { g in
            let saved = settings(&g)
            guard let data = try? JSONEncoder().encode(saved),
                  let restored = try? JSONDecoder().decode(InputButtonSettings.self, from: data) else { return "no coding" }
            return restored == saved ? nil : "\(saved)"
        }
    }

    /// Whatever the rules and force clicks, the app sees the same button go down, drag and come up.
    func testAPressAndItsReleaseAlwaysAgree() {
        forAll("press and release agree") { g in
            var engine = InputButtonEngine()
            let settings = settings(&g)
            var time = 0.0
            for _ in 0..<20 {
                time += 1
                let button = g.int(0...4)
                let context = InputButtonEngine.Context(app: g.pick([nil, "app"]), mouse: g.pick([nil, "mouse"]),
                                                        fingers: g.int(0...4), modifierHeld: g.bool())
                var press = engine.handle(.press, button: button, at: time, context: context, settings: settings)
                if g.bool(), engine.forceClick(settings: settings) {
                    if button != 0 && press == .pass { return "force click took button \(button)" }
                    press = .asMiddle
                }
                let drag = engine.handle(.drag, button: button, at: time + 0.1, context: context, settings: settings)
                let release = engine.handle(.release, button: button, at: time + 0.2, context: context, settings: settings)
                let expected: InputButtonEngine.Output = press == .pass || press == .asMiddle ? press : .drop
                if drag != expected || release != expected { return "button \(button): \(press), \(drag), \(release)" }
            }
            return nil
        }
    }

    func testTheCancelledReleaseLandsOnTheDisplayFarFromThePress() {
        forAll("cancel point") { g in
            let display = CGRect(x: 0, y: 0, width: g.double(800...6000), height: g.double(600...3400))
            let press = CGPoint(x: g.double(0...display.width), y: g.double(0...display.height))
            let away = InputForceClick.cancelPoint(from: press, in: display)
            return display.contains(away) && !InputForceClick.isStill(from: press, to: away) ? nil : "\(press) in \(display)"
        }
    }
}
