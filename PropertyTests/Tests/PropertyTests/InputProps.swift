import CoreGraphics
import XCTest
@testable import MPTLogic

final class InputButtonProps: XCTestCase {
    /// Every button macOS can report past left and right click, and both wheel tilts.
    private static let numbers = [InputButtonSettings.tiltRight, InputButtonSettings.tiltLeft] + Array(2...31)

    private func settings(_ g: inout Gen) -> InputButtonSettings {
        var settings = InputButtonSettings()
        func map(_ g: inout Gen) -> [Int: InputButtonAction] {
            var map: [Int: InputButtonAction] = [:]
            for button in Self.numbers where g.bool() { map[button] = g.pick(InputButtonAction.fixed + [.shortcut("33 256 [")]) }
            return map
        }
        for mouse in [nil, "mouse"] where g.bool() {
            settings.add(g.pick(Self.numbers), mouse: mouse)
            settings.rename(g.pick(Self.numbers), to: g.pick(["Thumb button", "Tilt left", " ", "Button 6"]), mouse: mouse)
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

    /// An app rule wins over the mouse's own, which wins over the one for all mice, for every button and tilt.
    func testTheNearestRuleWins() {
        forAll("app, then mouse, then general") { g in
            let settings = settings(&g)
            for button in Self.numbers {
                let expected = settings.apps["app"]?[button] ?? settings.mice["mouse"]?[button] ?? settings.general[button] ?? .system
                if settings.action(button: button, app: "app", mouse: "mouse") != expected { return "button \(button)" }
            }
            return nil
        }
    }

    /// The list holds every button a mouse reports, that was added, or that has an action, each once, with both tilts or none.
    func testTheListHasEveryButtonOnce() {
        forAll("button list") { g in
            let settings = settings(&g)
            let usages = Set((1...32).filter { _ in g.bool() })
            let controls = InputMouseControls(usages: usages, pan: g.bool())
            for mouse in [nil, "mouse"] {
                let list = settings.listed(mouse: mouse, controls: [controls])
                let ruled = mouse == nil ? settings.general : settings.mice["mouse"] ?? [:]
                let wanted = Set(controls.buttons).union(ruled.keys).union(settings.found[mouse ?? ""] ?? [])
                if Set(list).count != list.count { return "twice in \(list)" }
                if !wanted.isSubset(of: list) { return "missing \(wanted.subtracting(list))" }
                if list.contains(0) || list.contains(1) { return "left or right click in \(list)" }
                if list.contains(InputButtonSettings.tiltLeft) != list.contains(InputButtonSettings.tiltRight) { return "half a tilt" }
            }
            return nil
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
                let button = g.int(0...31)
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
