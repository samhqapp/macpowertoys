import SwiftUI
import XCTest
@testable import powertoys

final class IndividualMenuBarControllerTests: XCTestCase {
    func testMenuBarModesPreserveLegacyPreferences() {
        let suiteName = "IndividualMenuBarControllerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(IndividualMenuBarTool.cloudSync.displayMode(in: defaults), .combined)
        XCTAssertEqual(IndividualMenuBarTool.colorPicker.displayMode(in: defaults), .none)
        // Files are dropped on Convert Control's icon, so it shows with no setup. The free build does not have the tool.
        if let convert = IndividualMenuBarTool(rawValue: "media-control") {
            XCTAssertEqual(convert.displayMode(in: defaults), .separate)
        }

        defaults.set(true, forKey: IndividualMenuBarTool.colorPicker.legacyPreferenceKey)
        XCTAssertEqual(IndividualMenuBarTool.colorPicker.displayMode(in: defaults), .separate)

        defaults.set(
            MenuBarDisplayMode.combined.rawValue,
            forKey: IndividualMenuBarTool.colorPicker.preferenceKey
        )
        XCTAssertEqual(IndividualMenuBarTool.colorPicker.displayMode(in: defaults), .combined)

        for tool in IndividualMenuBarTool.allCases {
            for mode in MenuBarDisplayMode.allCases {
                defaults.set(mode.rawValue, forKey: tool.preferenceKey)
                XCTAssertEqual(tool.displayMode(in: defaults), mode, "\(tool.id): \(mode.id)")
            }
        }
    }

    @MainActor
    func testSupportedToolsHaveStableUniquePreferencesAndActions() throws {
        let tools = IndividualMenuBarTool.allCases
        let builtIns = ["rclone", "awake", "color-picker", "text-extractor", "input-devices", "stage-manager", "ruler"]
        // Compiled-in applets follow the built-ins; the free build has none.
        let added = AppletHooks.all.filter { $0.panel != nil && !builtIns.contains($0.id) }.map(\.id)

        XCTAssertEqual(tools.map(\.id), builtIns + added)
        XCTAssertEqual(Set(tools.map(\.preferenceKey)).count, tools.count)
        XCTAssertEqual(Set(tools.map(\.autosaveName)).count, tools.count)
        XCTAssertEqual(tools.map(\.autosaveName), (builtIns + added).map { "MacPowerToys.\($0)" })

        // A one-action item runs it on left click and opens its panel on right click.
        var oneAction: [String: ToolActionID] = [
            "awake": .awakeToggle, "color-picker": .colorPickerPick, "text-extractor": .textExtractorCapture,
            "ruler": .rulerOpen
        ]
        for applet in AppletHooks.all {
            guard let action = applet.actions.first(where: \.onClick) else { continue }
            oneAction[applet.id] = try XCTUnwrap(ToolActionID(rawValue: "\(applet.id).\(action.name)"))
        }
        XCTAssertEqual(tools.map { IndividualMenuBarController.clickResult(for: $0, secondary: false) },
                       tools.map { oneAction[$0.id].map(IndividualMenuBarController.ClickResult.execute) ?? .togglePanel })
        XCTAssertEqual(tools.map { IndividualMenuBarController.clickResult(for: $0, secondary: true) },
                       tools.map { oneAction[$0.id] == nil ? .appMenu : .togglePanel })
        // Swapped, only a one-action item changes: a click opens its panel and a right click runs the action.
        XCTAssertEqual(tools.map { IndividualMenuBarController.clickResult(for: $0, secondary: false, opensPanel: true) },
                       tools.map { _ in .togglePanel })
        XCTAssertEqual(tools.map { IndividualMenuBarController.clickResult(for: $0, secondary: true, opensPanel: true) },
                       tools.map { oneAction[$0.id].map(IndividualMenuBarController.ClickResult.execute) ?? .appMenu })
    }

    /// macOS tracks status item clicks inside the button (MenuBarAgent), so a button that sends its action only
    /// on left mouse down ignores right clicks completely; no event monitor sees them.
    @MainActor
    func testStatusItemButtonsSendTheirActionOnRightClick() throws {
        XCTAssertTrue(StatusItemClick.actionMask.contains(.rightMouseDown))
        XCTAssertTrue(StatusItemClick.actionMask.contains(.leftMouseDown))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for file in ["powertoys/Core/IndividualMenuBarController.swift", "powertoys/Core/MainMenuBarController.swift",
                     "powertoys/Views/Portman/PortmanPanelView.swift", "powertoys/Core/FanMonitor.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(source.contains("sendAction(on: StatusItemClick.actionMask)"),
                          "\(file): a status button must use StatusItemClick.actionMask, or right click does nothing.")
            XCTAssertFalse(source.contains("sendAction(on: [.leftMouseDown])"),
                           "\(file): use StatusItemClick.actionMask so right click reaches the action.")
        }
        let right = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        let left = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        let control = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                         windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        XCTAssertTrue(StatusItemClick.isSecondary(right))
        XCTAssertTrue(StatusItemClick.isSecondary(control))
        XCTAssertFalse(StatusItemClick.isSecondary(left))
        XCTAssertEqual(StatusItemClick.release(after: right)?.type, .rightMouseUp)
        XCTAssertEqual(StatusItemClick.release(after: control)?.type, .leftMouseUp)
        XCTAssertNil(StatusItemClick.release(after: nil))
    }

    /// A panel host sized by hand before its container resizes is drawn half a width to the right.
    func testSeparatePanelsSizeThroughThePresenterOnly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("powertoys/Core/IndividualMenuBarController.swift"),
                                encoding: .utf8)
        XCTAssertFalse(source.contains("host.view.setFrameSize") || source.contains("host.view.frame.size"),
                       "Size the panel with popover.contentSize and host.sizeThatFits, never the host view itself.")
    }

    /// Every separate glyph keeps the main item's optical height (13.6 pt ink, 0.4 pt anti-alias slack).
    @MainActor
    func testMenuBarGlyphsAreNoTallerThanTheMainIcon() {
        for tool in IndividualMenuBarTool.allCases {
            let traced = !tool.menuBarGlyph.isEmpty
            // An applet that draws its own image has no traced glyph, and asking it for the image can start the tool.
            if !traced, AppletHooks.find(tool.id)?.image != nil { continue }
            guard let image = traced ? StatusItemIcon.glyph(tool.menuBarGlyph) : StatusItemIcon.symbol(tool.symbol)
            else { return XCTFail(tool.id) }
            let ink = StatusItemIcon.rasterized(image).1
            XCTAssertLessThanOrEqual(ink.height, 14.0, "\(tool.id) ink is \(ink.height) pt tall; scale its glyph down.")
        }
        // An applet can draw its traced glyph inside its own image, which stays blank if the asset is not bundled.
        for applet in AppletHooks.all {
            if let glyph = applet.glyph { XCTAssertNotNil(StatusItemIcon.glyph(glyph), applet.id) }
        }
    }

    func testEveryMenuBarToolSupportsACombinedTab() {
        XCTAssertTrue(IndividualMenuBarTool.allCases.allSatisfy { tool in
            ToolRegistry.tool(for: tool.id)?.hasTrayTab == true
        })
    }

    func testTheFourPlacesAndWhatEachShows() {
        XCTAssertEqual(MenuBarDisplayMode.allCases.map(\.title), ["Combined", "Separate", "Both", "Hidden"])
        // Saved values: "none" is older than the name Hidden, and a saved choice must keep working.
        XCTAssertEqual(MenuBarDisplayMode.allCases.map(\.rawValue), ["combined", "separate", "both", "none"])
        XCTAssertEqual(MenuBarDisplayMode.allCases.map { $0.includes(.combined) }, [true, false, true, false])
        XCTAssertEqual(MenuBarDisplayMode.allCases.map { $0.includes(.separate) }, [false, true, true, false])
    }

    /// The titlebar and the page's "Menu bar icon" row save one key, and the menu and the icons read it.
    @MainActor
    func testTheTitlebarPlaceReachesTheMenuAndTheIcons() {
        let tool = IndividualMenuBarTool.ruler, defaults = UserDefaults.standard, old = defaults.string(forKey: tool.preferenceKey)
        defer { defaults.set(old, forKey: tool.preferenceKey) }
        let menu = PlacementMenuSession(modes: MenuBarDisplayMode.allCases, mode: .combined,
                                        desk: MenuBarDesk(tool: .init(id: "ruler", name: "Ruler", image: nil), summary: "", logo: AnyView(EmptyView())))
        @AppStorage(tool.preferenceKey) var page = MenuBarDisplayMode.combined
        menu.pick = { page = $0 }
        for mode in MenuBarDisplayMode.allCases {
            menu.pick(mode)
            XCTAssertEqual(tool.displayMode(), mode)
            XCTAssertEqual(tool.usesMenuBarMode(.combined, enabled: true), mode.includes(.combined))
            XCTAssertEqual(tool.usesMenuBarMode(.separate, enabled: true), mode.includes(.separate))
        }
    }

    @MainActor
    func testArrowKeysPreviewAPlaceWithoutPickingIt() {
        let menu = PlacementMenuSession(modes: MenuBarDisplayMode.allCases, mode: .both,
                                        desk: MenuBarDesk(tool: .init(id: "awake", name: "Awake", image: nil), summary: "", logo: AnyView(EmptyView())))
        XCTAssertEqual(menu.shown, .both)
        menu.move(1)
        XCTAssertEqual(menu.shown, .none)
        menu.move(1)
        XCTAssertEqual(menu.shown, .combined)
        menu.move(-1)
        XCTAssertEqual(menu.shown, .none)
        XCTAssertEqual(menu.mode, .both)
    }

    @MainActor
    func testARowThatThePointerLeavesTakesOnlyItsOwnHighlightAway() async throws {
        let menu = PlacementMenuSession(modes: MenuBarDisplayMode.allCases, mode: .both,
                                        desk: MenuBarDesk(tool: .init(id: "awake", name: "Awake", image: nil), summary: "", logo: AnyView(EmptyView())))
        // The pointer rests on Combined, the Down key moves on to Separate, then the pointer leaves the list.
        menu.hover(.combined, true)
        menu.move(1)
        menu.hover(.combined, false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(menu.shown, .separate, "Return must pick the row that the arrow keys chose")

        // The next row may hear the pointer before the last row loses it.
        menu.hover(.none, true)
        menu.hover(.separate, false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(menu.highlighted, MenuBarDisplayMode.none)

        // A row that still has the highlight loses it, and the picture goes back to the saved place.
        menu.hover(.none, false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(menu.highlighted)
        XCTAssertEqual(menu.shown, .both)
    }

    func testEveryModeUsesItsPlacementsAndDisabledToolsUseNone() {
        let suiteName = "IndividualMenuBarPlacementTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for tool in IndividualMenuBarTool.allCases {
            for mode in MenuBarDisplayMode.allCases {
                defaults.set(mode.rawValue, forKey: tool.preferenceKey)
                for placement in MenuBarDisplayMode.allCases {
                    XCTAssertEqual(
                        tool.usesMenuBarMode(placement, enabled: true, in: defaults),
                        placement == mode || (mode == .both && placement != .none),
                        "\(tool.id): \(mode.id) -> \(placement.id)"
                    )
                    XCTAssertFalse(tool.usesMenuBarMode(placement, enabled: false, in: defaults))
                }
            }
        }
    }

    func testRefreshPlanKeepsExistingItemsAndChangesOnlyPlacementDelta() {
        let current: Set<IndividualMenuBarTool> = [.cloudSync, .colorPicker]

        let unchanged = IndividualMenuBarRefreshPlan(
            current: current,
            desired: [.cloudSync, .colorPicker]
        )
        XCTAssertTrue(unchanged.insertions.isEmpty)
        XCTAssertTrue(unchanged.removals.isEmpty)

        let changed = IndividualMenuBarRefreshPlan(
            current: current,
            desired: [.awake, .colorPicker]
        )
        XCTAssertEqual(changed.insertions, [.awake])
        XCTAssertEqual(changed.removals, [.cloudSync])
    }
}
