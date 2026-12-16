import XCTest
@testable import powertoys

final class IndividualMenuBarControllerTests: XCTestCase {
    func testMenuBarModesPreserveLegacyPreferences() {
        let suiteName = "IndividualMenuBarControllerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(IndividualMenuBarTool.cloudSync.displayMode(in: defaults), .combined)
        XCTAssertEqual(IndividualMenuBarTool.colorPicker.displayMode(in: defaults), .none)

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

    func testSupportedToolsHaveStableUniquePreferencesAndActions() {
        let tools = IndividualMenuBarTool.allCases

        XCTAssertEqual(tools.map(\.id), [
            "rclone",
            "awake",
            "color-picker",
            "text-extractor",
            "input-devices",
            "stage-manager"
        ])
        XCTAssertEqual(Set(tools.map(\.preferenceKey)).count, tools.count)
        XCTAssertEqual(Set(tools.map(\.autosaveName)).count, tools.count)
        XCTAssertEqual(tools.map(\.autosaveName), [
            "MacPowerToys.rclone",
            "MacPowerToys.awake",
            "MacPowerToys.color-picker",
            "MacPowerToys.text-extractor",
            "MacPowerToys.input-devices",
            "MacPowerToys.stage-manager"
        ])
        XCTAssertEqual(tools.map { IndividualMenuBarController.clickResult(for: $0, secondary: false) }, [
            .togglePanel,
            .execute(.awakeToggle),
            .execute(.colorPickerPick),
            .execute(.textExtractorCapture),
            .togglePanel,
            .togglePanel
        ])
        XCTAssertEqual(tools.map { IndividualMenuBarController.clickResult(for: $0, secondary: true) }, [
            .appMenu,
            .togglePanel,
            .togglePanel,
            .togglePanel,
            .appMenu,
            .appMenu
        ])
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
            guard let image = StatusItemIcon.glyph(tool.menuBarGlyph) else { return XCTFail(tool.id) }
            let ink = StatusItemIcon.rasterized(image).1
            XCTAssertLessThanOrEqual(ink.height, 14.0, "\(tool.menuBarGlyph) ink is \(ink.height) pt tall; scale the SVG down.")
        }
    }

    func testEveryMenuBarToolSupportsACombinedTab() {
        XCTAssertTrue(IndividualMenuBarTool.allCases.allSatisfy { tool in
            ToolRegistry.tool(for: tool.id)?.hasTrayTab == true
        })
    }

    func testEveryModeUsesOnePlacementAndDisabledToolsUseNone() {
        let suiteName = "IndividualMenuBarPlacementTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for tool in IndividualMenuBarTool.allCases {
            for mode in MenuBarDisplayMode.allCases {
                defaults.set(mode.rawValue, forKey: tool.preferenceKey)
                for placement in MenuBarDisplayMode.allCases {
                    XCTAssertEqual(
                        tool.usesMenuBarMode(placement, enabled: true, in: defaults),
                        placement == mode,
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
