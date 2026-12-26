import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import powertoys

@MainActor
final class StageWindowLayoutTests: XCTestCase {
    /// A 16-inch MacBook Pro in AX coordinates: menu bar on top, no Dock.
    private let visible = CGRect(x: 0, y: 38, width: 1728, height: 1079)
    private let band = StageStripLook.windowBandWidth

    func testWindowBandEndsAtTheRestingCardsNotTheHoverWidth() {
        // 6 inset + 11 outer padding + 127.35 (second back window: 0.94² x 126.01 + 16) + 8 gap.
        XCTAssertEqual(band, 152.35, accuracy: 0.01)
        let oldBand = StageStripLook.screenInset + StageStripLook.stripWidth + 10
        XCTAssertEqual(oldBand, 192)
        XCTAssertLessThan(band, StageStripLook.screenInset + StageStripLook.stripWidth,
                          "a hovered card may float over the window; the panel keeps room for it")
        let front = StageStripLook.cardSize.width * cos(34 * CGFloat.pi / 180)
        XCTAssertGreaterThan(band, StageStripLook.screenInset + StageStripLook.outerPadding + front + StageStripLook.windowGap,
                             "back windows step inward past the front one")
    }

    func testEveryPlacementFillsItsShareOfTheArea() throws {
        let window = CGRect(x: 300, y: 200, width: 900, height: 600)
        for (edge, bandWidth) in [(StageStripEdge.left, band), (.right, band), (.left, 0)] {
            let area = StageWindowLayout.area(visible: visible, edge: edge, band: bandWidth)
            XCTAssertEqual(area.width, visible.width - bandWidth, accuracy: 0.001)
            XCTAssertEqual(area.minX, edge == .left ? bandWidth : 0, accuracy: 0.001)
            let halfWidth = area.width / 2
            let halfHeight = area.height / 2
            let expected: [StageWindowAction: CGRect] = [
                .leftHalf: CGRect(x: area.minX, y: 38, width: halfWidth, height: 1079),
                .rightHalf: CGRect(x: area.midX, y: 38, width: halfWidth, height: 1079),
                .topHalf: CGRect(x: area.minX, y: 38, width: area.width, height: halfHeight),
                .bottomHalf: CGRect(x: area.minX, y: area.midY, width: area.width, height: halfHeight),
                .topLeft: CGRect(x: area.minX, y: 38, width: halfWidth, height: halfHeight),
                .topRight: CGRect(x: area.midX, y: 38, width: halfWidth, height: halfHeight),
                .bottomLeft: CGRect(x: area.minX, y: area.midY, width: halfWidth, height: halfHeight),
                .bottomRight: CGRect(x: area.midX, y: area.midY, width: halfWidth, height: halfHeight),
                .maximize: area,
                .center: CGRect(x: area.midX - 450, y: area.midY - 300, width: 900, height: 600),
                .left80: CGRect(x: area.minX, y: 38, width: min(1660, area.width), height: 1079),
                .right80: CGRect(x: area.maxX - min(1660, area.width), y: 38, width: min(1660, area.width), height: 1079),
                .centerHalf: CGRect(x: area.midX - halfWidth / 2, y: area.midY - 1079 * 0.3, width: halfWidth, height: 1079 * 0.6),
            ].merging(thirds(of: area)) { first, _ in first }
            for action in StageWindowAction.allCases where action != .nextDisplay {
                let frame = try XCTUnwrap(StageWindowLayout.frame(for: action, window: window, in: area))
                assertEqual(frame, try XCTUnwrap(expected[action]), "\(action) \(edge) band \(bandWidth)")
                XCTAssertTrue(area.insetBy(dx: -0.001, dy: -0.001).contains(frame), "\(action) leaves the area")
            }
            XCTAssertNil(StageWindowLayout.frame(for: .nextDisplay, window: window, in: area))
        }
    }

    func testThirdsAreExactOnNormalAndWideDisplays() throws {
        // The x edges of the thirds with no strip, a strip on the left, and a strip on the right (152.35 points kept).
        let displays: [(visible: CGRect, none: [CGFloat], left: [CGFloat], right: [CGFloat])] = [
            (CGRect(x: 0, y: 25, width: 1440, height: 875), [0, 480, 960, 1440], [153, 582, 1011, 1440], [0, 429, 858, 1287]),
            (CGRect(x: 0, y: 38, width: 1728, height: 1079), [0, 576, 1152, 1728], [153, 678, 1203, 1728], [0, 525, 1050, 1575]),
            // A Dock on the left, and a display left of and above the main one.
            (CGRect(x: 70, y: 25, width: 1370, height: 875), [70, 527, 983, 1440], [223, 629, 1034, 1440], [70, 476, 881, 1287]),
            (CGRect(x: -2560, y: -1415, width: 2560, height: 1415), [-2560, -1707, -853, 0], [-2407, -1605, -802, 0],
             [-2560, -1758, -955, -153]),
            (CGRect(x: 0, y: 25, width: 3440, height: 1415), [0, 1147, 2293, 3440], [153, 1249, 2344, 3440], [0, 1096, 2191, 3287]),
            (CGRect(x: 0, y: 25, width: 5120, height: 1345), [0, 1707, 3413, 5120], [153, 1809, 3464, 5120], [0, 1656, 3311, 4967]),
        ]
        let spans: [(StageWindowAction, Int, Int)] = [
            (.firstThird, 0, 1), (.centerThird, 1, 2), (.lastThird, 2, 3), (.firstTwoThirds, 0, 2), (.lastTwoThirds, 1, 3),
        ]
        for (visible, none, left, right) in displays {
            for (edge, bandWidth, x) in [(StageStripEdge.left, 0, none), (.left, band, left), (.right, band, right)] {
                let area = StageWindowLayout.area(visible: visible, edge: edge, band: bandWidth)
                for (action, from, to) in spans {
                    let frame = try XCTUnwrap(StageWindowLayout.frame(for: action, window: .zero, in: area))
                    XCTAssertEqual(frame, CGRect(x: x[from], y: visible.minY, width: x[to] - x[from], height: visible.height),
                                   "\(action) on \(visible), strip \(edge) \(bandWidth)")
                    XCTAssertTrue(area.contains(frame), "\(action) leaves the area")
                }
            }
        }
    }

    func testNeighboringThirdsShareAnEdgeAtEveryWidth() throws {
        for width in 800...5120 {
            for (edge, bandWidth) in [(StageStripEdge.left, 0), (.left, band), (.right, band)] {
                let area = StageWindowLayout.area(visible: CGRect(x: 0, y: 25, width: width, height: 875), edge: edge, band: bandWidth)
                func frame(_ action: StageWindowAction) throws -> CGRect {
                    try XCTUnwrap(StageWindowLayout.frame(for: action, window: .zero, in: area))
                }
                let first = try frame(.firstThird), center = try frame(.centerThird), last = try frame(.lastThird)
                XCTAssertEqual(first.maxX, center.minX, "\(width)")
                XCTAssertEqual(center.maxX, last.minX, "\(width)")
                XCTAssertEqual(try frame(.firstTwoThirds), first.union(center), "\(width)")
                XCTAssertEqual(try frame(.lastTwoThirds), center.union(last), "\(width)")
                XCTAssertTrue([first, center, last].allSatisfy { $0 == $0.integral }, "\(width) is not on whole points")
                let widths = [first, center, last].map(\.width)
                XCTAssertLessThanOrEqual(widths.max()! - widths.min()!, 1, "\(width) has uneven thirds")
                XCTAssertTrue(area.contains(first.union(last)), "\(width) leaves the area")
                XCTAssertLessThan(area.width - first.union(last).width, 1, "\(width) leaves a gap at the edge")
            }
        }
    }

    func testThirdShortcutsStartEmptyAndCanBeRecordedChangedAndRemoved() throws {
        let manager = GlobalShortcutManager.shared
        let defaults = UserDefaults.standard
        let wasOn = manager.windowShortcutsEnabled
        // Off, so no key is taken from the system while the test runs.
        manager.windowShortcutsEnabled = false
        defer { manager.windowShortcutsEnabled = wasOn }

        let thirds: [GlobalShortcutAction] = [.windowFirstThird, .windowCenterThird, .windowLastThird,
                                              .windowFirstTwoThirds, .windowLastTwoThirds]
        XCTAssertEqual(thirds.map(\.title), ["First Third", "Center Third", "Last Third", "First Two Thirds", "Last Two Thirds"])
        XCTAssertEqual(thirds.map(\.defaultsName), ["first-third", "center-third", "last-third", "first-two-thirds", "last-two-thirds"]
            .map { "stage-manager.window." + $0 })
        for (index, action) in thirds.enumerated() {
            let keys = ["keyCode", "modifiers", "keyLabel"].map { "shortcut.\(action.defaultsName).\($0)" }
            let saved = manager.shortcut(for: action), savedValues = keys.map { defaults.object(forKey: $0) }
            defer {
                manager.setShortcut(saved, for: action)
                for (key, value) in zip(keys, savedValues) { defaults.set(value, forKey: key) }
            }
            keys.forEach(defaults.removeObject)
            XCTAssertEqual(GlobalShortcutManager.storedShortcut(for: action), .unset, "\(action.title) has a default key")

            let digit = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5][index]
            for flags in [NSEvent.ModifierFlags.control, [.control, .option]] {
                let recorded = try XCTUnwrap(ShortcutRecorderField.shortcut(from: keyDown(digit, flags)))
                XCTAssertTrue(recorded.isSet)
                XCTAssertTrue(manager.setShortcut(recorded, for: action))
                XCTAssertEqual(manager.shortcut(for: action), recorded)
                XCTAssertEqual(GlobalShortcutManager.storedShortcut(for: action), recorded, "\(action.title) is lost at the next launch")
            }

            let removed = try XCTUnwrap(ShortcutRecorderField.shortcut(from: keyDown(kVK_Delete, [])))
            XCTAssertTrue(manager.setShortcut(removed, for: action))
            XCTAssertEqual(manager.shortcut(for: action).display, "Not set")
            XCTAssertEqual(GlobalShortcutManager.storedShortcut(for: action), .unset, "\(action.title) comes back at the next launch")
        }
    }

    func testOnlyDeleteAloneRemovesAShortcut() throws {
        XCTAssertEqual(ShortcutRecorderField.shortcut(from: try keyDown(kVK_Delete, [])), .unset)
        XCTAssertEqual(ShortcutRecorderField.shortcut(from: try keyDown(kVK_ForwardDelete, .function)), .unset)
        XCTAssertEqual(ShortcutRecorderField.shortcut(from: try keyDown(kVK_Delete, .command))?.display, "⌘⌫")
        XCTAssertNil(ShortcutRecorderField.shortcut(from: try keyDown(kVK_ANSI_1, [])), "a key alone is not a shortcut")
    }

    private func keyDown(_ keyCode: Int, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                       keyCode: UInt16(keyCode)))
    }

    private func thirds(of area: CGRect) -> [StageWindowAction: CGRect] {
        let left = ceil(area.minX), third = (floor(area.maxX) - left) / 3
        func frame(_ from: CGFloat, _ to: CGFloat) -> CGRect {
            let x = (left + from * third).rounded()
            return CGRect(x: x, y: area.minY, width: (left + to * third).rounded() - x, height: area.height)
        }
        return [.firstThird: frame(0, 1), .centerThird: frame(1, 2), .lastThird: frame(2, 3),
                .firstTwoThirds: frame(0, 2), .lastTwoThirds: frame(1, 3)]
    }

    func testWideWidthIsClampedOnASmallScreen() throws {
        let small = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let area = StageWindowLayout.area(visible: small, edge: .left, band: band)
        let left = try XCTUnwrap(StageWindowLayout.frame(for: .left80, window: .zero, in: area))
        let right = try XCTUnwrap(StageWindowLayout.frame(for: .right80, window: .zero, in: area))
        assertEqual(left, area, "left 80")
        assertEqual(right, area, "right 80")
        let center = try XCTUnwrap(StageWindowLayout.frame(for: .center, window: CGRect(x: 0, y: 0, width: 2000, height: 1200), in: area))
        assertEqual(center, area, "an oversized window is centered at the area size")
    }

    func testNextDisplayKeepsSharesBetweenDisplaysOfDifferentSizes() {
        // Main 1728 x 1117 laptop with the strip band, and a 2560 x 1440 display above-left of it.
        let laptop = StageWindowLayout.area(visible: visible, edge: .left, band: band)
        let external = CGRect(x: -2560, y: -1440 + 25, width: 2560, height: 1415)
        let leftHalf = CGRect(x: laptop.minX, y: laptop.minY, width: laptop.width / 2, height: laptop.height)
        assertEqual(StageWindowLayout.moved(leftHalf, from: laptop, to: external),
                    CGRect(x: -2560, y: -1415, width: 1280, height: 1415), "left half stays a left half")

        let custom = CGRect(x: laptop.minX + laptop.width * 0.25, y: laptop.minY + laptop.height * 0.1,
                            width: laptop.width * 0.5, height: laptop.height * 0.6)
        assertEqual(StageWindowLayout.moved(custom, from: laptop, to: external),
                    CGRect(x: -1920, y: -1415 + 141.5, width: 1280, height: 849), "a custom rect keeps its shares")

        let backOnLaptop = StageWindowLayout.moved(CGRect(x: -2560, y: -1415, width: 1280, height: 1415), from: external, to: laptop)
        assertEqual(backOnLaptop, leftHalf, "and maps back beside the strip")

        let tooTall = CGRect(x: laptop.minX, y: laptop.minY - 200, width: 400, height: laptop.height + 400)
        let clamped = StageWindowLayout.moved(tooTall, from: laptop, to: external)
        XCTAssertTrue(external.insetBy(dx: -0.001, dy: -0.001).contains(clamped), "clamped to the new visible frame")
    }

    func testMacOSTileOnTheStripMovesBesideIt() {
        let leftArea = StageWindowLayout.area(visible: visible, edge: .left, band: band)
        let leftTile = CGRect(x: 0, y: 38, width: 864, height: 1079)
        XCTAssertTrue(StageWindowLayout.isTiledOverStrip(leftTile, visible: visible, area: leftArea, edge: .left))
        assertEqual(StageWindowLayout.clearOfStrip(leftTile, visible: visible, area: leftArea, edge: .left),
                    CGRect(x: leftArea.minX, y: 38, width: 864, height: 1079), "left tile")

        let marginTile = CGRect(x: 8, y: 46, width: 856, height: 1063)
        XCTAssertTrue(StageWindowLayout.isTiledOverStrip(marginTile, visible: visible, area: leftArea, edge: .left),
                      "tiles with margins still count")

        let zoomed = visible
        XCTAssertTrue(StageWindowLayout.isTiledOverStrip(zoomed, visible: visible, area: leftArea, edge: .left))
        assertEqual(StageWindowLayout.clearOfStrip(zoomed, visible: visible, area: leftArea, edge: .left), leftArea, "zoom")

        let dragged = CGRect(x: 60, y: 200, width: 900, height: 700)
        XCTAssertFalse(StageWindowLayout.isTiledOverStrip(dragged, visible: visible, area: leftArea, edge: .left),
                       "a window the user dragged over the strip stays")
        let beside = CGRect(x: leftArea.minX, y: 38, width: 864, height: 1079)
        XCTAssertFalse(StageWindowLayout.isTiledOverStrip(beside, visible: visible, area: leftArea, edge: .left))
        assertEqual(StageWindowLayout.clearOfStrip(beside, visible: visible, area: leftArea, edge: .left), beside, "already clear")

        let rightArea = StageWindowLayout.area(visible: visible, edge: .right, band: band)
        let topRightQuarter = CGRect(x: 864, y: 38, width: 864, height: 539.5)
        XCTAssertTrue(StageWindowLayout.isTiledOverStrip(topRightQuarter, visible: visible, area: rightArea, edge: .right))
        let fitted = StageWindowLayout.clearOfStrip(topRightQuarter, visible: visible, area: rightArea, edge: .right)
        XCTAssertEqual(fitted.maxX, rightArea.maxX, accuracy: 0.001)
        XCTAssertEqual(fitted.size, topRightQuarter.size)

        let noBand = StageWindowLayout.area(visible: visible, edge: .left, band: 0)
        XCTAssertFalse(StageWindowLayout.isTiledOverStrip(leftTile, visible: visible, area: noBand, edge: .left),
                       "an auto-hiding strip keeps no band")
    }

    func testWindowShortcutsDefaultToRectangleProKeysAndRouteByLink() {
        let hyper = UInt32(controlKey | optionKey | cmdKey)
        let controlOption = UInt32(controlKey | optionKey)
        let controlCommand = UInt32(controlKey | cmdKey)
        let expected: [StageWindowAction: (Int, UInt32)] = [
            .leftHalf: (kVK_LeftArrow, hyper), .rightHalf: (kVK_RightArrow, hyper), .maximize: (kVK_UpArrow, hyper),
            .bottomLeft: (kVK_LeftArrow, controlOption), .topLeft: (kVK_UpArrow, controlOption),
            .topRight: (kVK_RightArrow, controlOption), .bottomRight: (kVK_DownArrow, controlOption),
            .nextDisplay: (kVK_DownArrow, controlCommand), .left80: (kVK_LeftArrow, controlCommand),
            .right80: (kVK_RightArrow, controlCommand), .centerHalf: (kVK_UpArrow, controlCommand),
        ]
        var chords: [GlobalShortcut] = []
        for action in StageWindowAction.allCases {
            let shortcutAction = GlobalShortcutAction.allCases.first { $0.windowAction == action }
            XCTAssertNotNil(shortcutAction, "\(action) has no shortcut")
            let toolAction = ToolActionID(rawValue: StageWindowAction.toolActionPrefix + action.rawValue)
            XCTAssertEqual(toolAction?.windowAction, action)
            XCTAssertEqual(toolAction?.toolID, "stage-manager")
            XCTAssertEqual(shortcutAction?.toolAction, toolAction)
            let shortcut = shortcutAction?.defaultShortcut ?? .unset
            if let chord = expected[action] {
                XCTAssertEqual(shortcut.keyCode, UInt32(chord.0), "\(action)")
                XCTAssertEqual(shortcut.carbonModifiers, chord.1, "\(action)")
                XCTAssertFalse(chords.contains { $0.hasSameChord(as: shortcut) }, "\(action) repeats a chord")
                chords.append(shortcut)
            } else {
                XCTAssertEqual(shortcut, .unset, "\(action) has no default")
            }
        }
        XCTAssertNil(ToolActionID.stageManagerToggle.windowAction)
    }

    private func assertEqual(_ frame: CGRect, _ expected: CGRect, _ message: String, line: UInt = #line) {
        XCTAssertEqual(frame.minX, expected.minX, accuracy: 0.001, "\(message) x", line: line)
        XCTAssertEqual(frame.minY, expected.minY, accuracy: 0.001, "\(message) y", line: line)
        XCTAssertEqual(frame.width, expected.width, accuracy: 0.001, "\(message) width", line: line)
        XCTAssertEqual(frame.height, expected.height, accuracy: 0.001, "\(message) height", line: line)
    }
}
