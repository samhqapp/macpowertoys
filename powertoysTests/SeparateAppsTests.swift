import XCTest
@testable import powertoys

@MainActor
final class SeparateAppsTests: XCTestCase {
    func testAPageSurvivesTheTripThroughTheAppsDefaults() throws {
        let suite = "com.surajmandal.powertoysTests.separate-page"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(SeparateAppPage.read(defaults))
        let rows: [SeparateAppPage.Row] = [
            .init(id: "a", title: "On", control: .toggle(true)),
            .init(id: "b", title: "Mode", control: .choice("ask", [.init(id: "off", title: "Off"), .init(id: "ask", title: "Ask")]),
                  confirmation: .init(value: "off", title: "Sure?", message: "", button: "Yes")),
            .init(id: "c", title: "Hours", isEnabled: false, control: .number(4, minimum: 1, maximum: 72, unit: "hours")),
            .init(id: "d", title: "Apps", control: .text("", prompt: "Names")),
            .init(id: "e", title: "Curve", control: .button("Open")),
            .init(id: "f", title: "Shortcut", control: .shortcut(GlobalShortcut(keyCode: 49, carbonModifiers: 6144, keyLabel: "Space").text)),
            .init(id: "g", title: "Speed", control: .number(1500, minimum: 1200, maximum: 5700, unit: "RPM"), step: 10),
        ]
        let page = SeparateAppPage(name: "Portman", summary: "Ports", category: ToolCategory.dev.rawValue,
                                   sections: [.init(id: "ports", title: "Ports", rows: rows, chart: Self.chart)], applied: 12)
        defaults.set(try JSONEncoder().encode(page), forKey: SeparateAppPage.key)
        XCTAssertEqual(SeparateAppPage.read(defaults), page)
        XCTAssertFalse(SeparateAppPage.key.contains(".") || SeparateAppPage.changesKey.contains("."), "macOS sends no change of a key with a dot to another app")
    }

    func testChoosingAFansIconRestoresTheHiddenMenuBarSwitch() throws {
        let suite = "FansPlacement.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = MainMenuBarController()
        for mode in [MenuBarDisplayMode.separate, .both] {
            defaults.set(false, forKey: "app.showTray")
            controller.placementChanged(.combined, defaults: defaults)
            controller.placementChanged(.none, defaults: defaults)
            XCTAssertFalse(defaults.bool(forKey: "app.showTray"))
            controller.placementChanged(mode, defaults: defaults)
            XCTAssertTrue(defaults.bool(forKey: "app.showTray"), "Fans must still appear on the next launch")
        }
    }

    func testTheMenuBarRowDecidesWhereAnAppStands() {
        let page = { (value: String, modes: [MenuBarDisplayMode]) in
            SeparateAppPage(name: "Fans", summary: "", category: ToolCategory.system.rawValue, sections: [.init(id: "app", title: "App", rows: [
                .init(id: SeparateAppPage.menuBarID, title: "Menu bar icon", control: .choice(value, modes.map { .init(id: $0.rawValue, title: $0.title) })),
            ])])
        }
        for mode in MenuBarDisplayMode.allCases {
            XCTAssertEqual(page(mode.rawValue, MenuBarDisplayMode.allCases).isInCombinedMenu, mode.includes(.combined), mode.id)
        }
        XCTAssertEqual(SeparateAppSwitch.modes(page("both", MenuBarDisplayMode.allCases)), MenuBarDisplayMode.allCases)
        // An app from before Both offers only what it knows, and an app with no icon offers nothing.
        XCTAssertEqual(SeparateAppSwitch.modes(page("separate", [.none, .combined, .separate])), [.combined, .separate, .none])
        XCTAssertEqual(SeparateAppSwitch.modes(SeparateAppPage(name: "Event Viewer", summary: "", category: "", sections: [])), [])
    }

    func testTheCombinedMenuHasNoRowForAnAppWhoseReadingsItShows() throws {
        func tool(_ id: String, _ mode: MenuBarDisplayMode) -> SeparateAppTool {
            let row = SeparateAppPage.Row(id: SeparateAppPage.menuBarID, title: "Menu bar icon", control: .choice(
                mode.rawValue, MenuBarDisplayMode.allCases.map { .init(id: $0.rawValue, title: $0.title) }))
            return SeparateAppTool(id: id, app: URL(filePath: "/Applications/\(id).app"), bundleID: "test.\(id)", iconFileURL: nil,
                                   page: SeparateAppPage(name: id, summary: "", category: ToolCategory.system.rawValue,
                                                         sections: [.init(id: "app", title: "App", rows: [row])]))
        }
        for mode in MenuBarDisplayMode.allCases {
            let tools = ["fan", "system-control", "example"].map { tool($0, mode) }
            let combined = mode.includes(.combined)
            // The tiles show no fan speed, so Fans keeps its row.
            XCTAssertEqual(CombinedMenuApps.rows(tools).map(\.id), combined ? ["fan", "example"] : [], mode.id)
            XCTAssertEqual(CombinedMenuApps.readings(tools).map(\.id), combined ? ["system-control"] : [], mode.id)
        }
    }

    func testTheMenuShowsTheWindowButtonOnlyWhileItHoldsTheApp() {
        func tool(_ mode: MenuBarDisplayMode, button: String?, symbol: String? = nil) -> SeparateAppTool {
            let row = SeparateAppPage.Row(id: SeparateAppPage.menuBarID, title: "Menu bar icon", control: .choice(
                mode.rawValue, MenuBarDisplayMode.allCases.map { .init(id: $0.rawValue, title: $0.title) }))
            return SeparateAppTool(id: button ?? "none", app: URL(filePath: "/Applications/Test.app"), bundleID: "test", iconFileURL: nil,
                                   page: SeparateAppPage(name: "Test", summary: "", category: ToolCategory.system.rawValue,
                                                         sections: [.init(id: "app", title: "App", rows: [row])], symbol: symbol, menuButton: button))
        }
        // A blank title made a button with no name, and a blank symbol an empty one.
        for blank in ["", " ", "\n\t"] {
            XCTAssertTrue(CombinedMenuApps.windows([tool(.combined, button: blank)]).isEmpty)
            XCTAssertEqual(tool(.combined, button: "Open", symbol: blank).windowButton?.symbol, "macwindow")
            XCTAssertEqual(tool(.combined, button: "Open", symbol: blank).icon, "shippingbox")
        }
        XCTAssertEqual(tool(.combined, button: "Open", symbol: "bolt").windowButton?.symbol, "bolt")
        for mode in MenuBarDisplayMode.allCases {
            let shown = CombinedMenuApps.windows([tool(mode, button: "Open"), tool(mode, button: nil)]).map(\.id)
            XCTAssertEqual(shown, mode == .combined || mode == .both ? ["Open"] : [], mode.id)
        }
    }

    private static let chart = SeparateAppPage.Chart(
        id: "line", title: "Line", valueName: "Load", levelName: "Speed", points: [.init(x: 40, level: 0), .init(x: 60, level: 0.4)],
        end: .init(x: 80, level: 1), endCaption: "", endHelp: "", minimum: 30, maximum: 90, ceiling: 79, maxPoints: 8, ticks: [40, 80],
        unit: "%", heat: [46, 57, 68, 76], levels: [1200, 5700], levelUnit: "RPM",
        target: .init(value: 58, minimum: 40, maximum: 72, band: 2, title: "Hold", shape: [.init(x: -6, level: 0), .init(x: 8, level: 1)]), caption: "")

    func testChartPointsSurviveTheTripAndATargetMovesTheWholeLine() {
        XCTAssertEqual(RisingLine.points(RisingLine.text(Self.chart.points)), Self.chart.points)
        for bad in ["", "40", "40:x", "nan:1", "40:0,50"] { XCTAssertNil(RisingLine.points(bad), bad) }
        let line = Self.chart.line(target: 60)
        XCTAssertEqual(line.level(at: 54), 0)
        XCTAssertEqual(line.level(at: 68), 1)
    }

    func testTheHistoryKeepsOneValueEveryFiveSecondsForFiveMinutes() {
        var samples = CurveHistory.Samples()
        let start = ContinuousClock.now
        for second in 0..<400 { samples.add(Double(second), at: start + .seconds(second)) }
        samples.add(.nan, at: start + .seconds(900))
        XCTAssertEqual(samples.values.count, 60)
        XCTAssertEqual(samples.values.last, 395)
    }

    /// Owner, 2026-12-24: the sidebar shows one-color glyphs, never an app icon.
    func testEverySeparateAppHasAOneColorSidebarGlyph() throws {
        for id in ["fan", "portman", "logs", "system-control"] {
            let asset = try XCTUnwrap(id == "fan" ? SidebarGlyph.fan : SidebarGlyph.assetName(for: id))
            let image = try XCTUnwrap(SidebarGlyph.pixels(asset).flatMap(NSImage.init(data:)), id)
            XCTAssertEqual(image.size, NSSize(width: 16, height: 16), id)
            XCTAssertEqual(image.representations.map(\.pixelsWide).sorted(), [16, 32], id)
            let large = try XCTUnwrap(image.representations.compactMap { $0 as? NSBitmapImageRep }.first { $0.pixelsWide == 32 })
            let alphas = (0..<32).flatMap { x in (0..<32).map { large.colorAt(x: x, y: $0)?.alphaComponent ?? 0 } }
            XCTAssertTrue(alphas.contains { $0 > 0.9 } && alphas.contains(0), "\(id) is a drawing on clear ground, not a tile")
        }
        // The others have no drawing of their own, so their SF Symbol must exist.
        for tool in AppletHooks.all.compactMap({ $0.tool?() }) {
            XCTAssertNotNil(NSImage(systemSymbolName: tool.icon, accessibilityDescription: nil), tool.id)
        }
    }

    func testAShortcutSurvivesAsText() {
        for shortcut in [GlobalShortcut(keyCode: 49, carbonModifiers: 6144, keyLabel: "Space"), .init(keyCode: 24, carbonModifiers: 256, keyLabel: " "), .unset] {
            XCTAssertEqual(GlobalShortcut(text: shortcut.text), shortcut)
        }
        XCTAssertNil(GlobalShortcut(text: "x"))
    }

    func testAnAppAppliesOnlyNewChangesInTheOrderTheyWereMade() {
        let changes: [String: SeparateAppPage.Change] = [
            "late": .init(value: "3", stamp: 30), "old": .init(value: "1", stamp: 10), "early": .init(value: "2", stamp: 20)
        ]
        XCTAssertEqual(SeparateAppPage.pending(changes, after: 10).map(\.id), ["early", "late"])
        XCTAssertTrue(SeparateAppPage.pending(changes, after: 30).isEmpty)
    }

    func testOnlyOurSeparateAppsAreFoundAndEachToolOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("separate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ folder: String, _ name: String, _ info: [String: String]) throws {
            let contents = root.appendingPathComponent("\(folder)/\(name).app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            XCTAssertTrue((info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true))
        }
        let portman = ["CFBundleIdentifier": "com.surajmandal.macpowertoys.portman", "MPTCompanionTool": "portman"]
        try app("Applications", "Portman", portman)
        try app("Installed", "Portman", portman)
        try app("Applications", "MacPowerToys", ["CFBundleIdentifier": "com.surajmandal.macpowertoys"])
        try app("Applications", "Other", ["CFBundleIdentifier": "com.example.fan", "MPTCompanionTool": "fan"])
        let folders = ["Applications", "Installed", "missing"].map { root.appendingPathComponent($0) }
        let found = SeparateApps.find(in: folders, isTrusted: { _ in true })
        XCTAssertEqual(found.map(\.id), ["portman"])
        XCTAssertEqual(found.first?.app.deletingLastPathComponent().lastPathComponent, "Applications")
        XCTAssertEqual(found.first?.name, "Portman", "an app that has not started yet goes by its file name")
        XCTAssertTrue(SeparateApps.find(in: folders).isEmpty, "an app without our signature is never shown")
    }
}
