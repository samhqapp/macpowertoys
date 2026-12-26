import SwiftUI
import XCTest
@testable import powertoys

/// Pins every Open entry point to the surface it shows. Explicit reuse, minimized, and closed-window cases live in
/// `ToolActionRouterTests` (`presentSingleWindow`).
@MainActor
final class ToolOpenRoutingTests: XCTestCase {
    func testRegisteredAppletOpensOnlyWhenEnabled() throws {
        let id = "fixture-applet"
        let settings = SettingsManager.shared
        let wasEnabled = settings.isToolEnabled(id)
        defer { settings.setToolEnabled(wasEnabled, for: id) }
        var opens: [Bool] = []
        var received: URL?
        let fake = AppletHooks(id: id, openWindow: { opens.append($0) }, handleURL: { received = $0 },
                               settings: { XCTFail("Routing created settings"); return AnyView(EmptyView()) })
        let router = ToolActionRouter(applets: [fake])
        let open = try XCTUnwrap(URL(string: "macpowertoys://open/\(id)"))
        let raw = try XCTUnwrap(URL(string: "macpowertoys://\(id)/start?value=a%2Bb"))
        settings.setToolEnabled(false, for: id)
        XCTAssertTrue(router.execute(url: open))
        XCTAssertFalse(router.execute(url: raw))
        XCTAssertTrue(opens.isEmpty)
        XCTAssertNil(received)
        settings.setToolEnabled(true, for: id)
        XCTAssertTrue(router.execute(url: open))
        XCTAssertEqual(opens, [false], "A link opens behind the front app")
        XCTAssertTrue(router.execute(url: open, activateApp: true))
        XCTAssertEqual(opens, [false, true], "A click in a helper app brings the window forward")
        XCTAssertTrue(router.execute(url: raw))
        XCTAssertEqual(received, raw)
    }

    /// Owner, 2026-12-24: with MacPowerToys on the Mac, a separate app never shows a window of its own.
    func testEveryWayToOpenASeparateAppGoesToMacPowerToys() throws {
        let id = "fixture-separate"
        let settings = SettingsManager.shared
        let wasEnabled = settings.isToolEnabled(id)
        defer { settings.setToolEnabled(wasEnabled, for: id) }
        settings.setToolEnabled(true, for: id)
        var opens = 0, sent: [String?] = [], fallback: (() -> Void)?
        let router = ToolActionRouter(applets: [AppletHooks(id: id, openWindow: { _ in opens += 1 })]) { section, _, otherwise in
            sent.append(section)
            fallback = otherwise
            return true
        }
        let link = try XCTUnwrap(URL(string: "macpowertoys://open/\(id)")), settingsLink = try XCTUnwrap(URL(string: "macpowertoys://open/\(id)/settings"))
        let ways: [(String, () -> Void)] = [
            ("Dock icon and launch", { router.open(toolID: "main") }),
            ("Dock icon of an app without settings", { router.open(toolID: id) }),
            ("Settings", { router.open(toolID: id, page: "settings") }),
            ("a page", { router.openMainPage(toolID: id) }),
            ("a link", { XCTAssertTrue(router.execute(url: link)) }),
            ("a Settings link", { XCTAssertTrue(router.execute(url: settingsLink)) }),
        ]
        for (index, way) in ways.enumerated() {
            way.1()
            XCTAssertEqual(sent.count, index + 1, way.0)
        }
        XCTAssertEqual(opens, 0, "The app's own window stayed closed")
        router.open(toolID: "main", page: "settings-about")
        XCTAssertEqual(sent.last, "app", "The app's own Settings are the App part of its page")

        // A row that names the working window opens it here.
        router.open(toolID: id, page: SeparateAppPage.windowPage)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(sent.count, ways.count + 1)
        // MacPowerToys could not open: the app shows its own window, once.
        router.open(toolID: id)
        try XCTUnwrap(fallback)()
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(sent.count, ways.count + 2)
    }

    /// The arrow of every panel shows a window, so the test above covers it. Portman's own panel and a ruler are not windows.
    func testOnlyWindowsMoveToMacPowerToys() {
        for tab in IndividualMenuBarTool.allCases.map(\.id) + ["portman", FanPageView.pageID] where tab != "ruler" {
            XCTAssertTrue(ToolActionRouter.isWindow(ToolActionRouter.panelOpenTarget(for: tab, isEnabled: enabled)), tab)
        }
        XCTAssertFalse(ToolActionRouter.isWindow(.portmanPanel))
    }

    /// A double-click on a tool's row shows its popup when it has one, else its window. A tool that is off shows nothing.
    func testRowDoubleClickOpensThePopupOrTheWindow() {
        let settings = SettingsManager.shared
        let ids = ["fixture-popup", "fixture-window"]
        let wasEnabled = ids.map(settings.isToolEnabled)
        defer { for (id, on) in zip(ids, wasEnabled) { settings.setToolEnabled(on, for: id) } }
        var shown: [String] = []
        let router = ToolActionRouter(applets: [
            AppletHooks(id: ids[0], openWindow: { _ in shown.append("window") }, openPopup: { shown.append("popup") }),
            AppletHooks(id: ids[1], openWindow: { _ in shown.append("window") })
        ])
        ids.forEach { settings.setToolEnabled(false, for: $0) }
        ids.forEach(router.openFromRow)
        XCTAssertEqual(shown, [])
        ids.forEach { settings.setToolEnabled(true, for: $0) }
        ids.forEach(router.openFromRow)
        XCTAssertEqual(shown, ["popup", "window"])
        router.open(toolID: ids[0])
        XCTAssertEqual(shown.last, "window", "The Open tile still opens the window")
    }

    private let enabled: (String) -> Bool = { _ in true }
    private let expected: [String: ToolActionRouter.OpenTarget] = [
        "main": .window("main"),
        "rclone": .window("rclone"),
        "logs": .window("logs"),
        "color-picker": .window("color-picker"),
        "input-devices": .window("input-devices"),
        "ruler": .ruler,
        "portman": .portmanPanel,
        // These have no window of their own: their main-window page is the explicit fallback.
        "text-extractor": .mainPage("tool/text-extractor"),
        "awake": .mainPage("tool/awake"),
        "stage-manager": .mainPage("tool/stage-manager")
    ]

    func testEveryBuiltInToolOpensItsOwnSurface() {
        for tool in ToolRegistry.builtInTools {
            XCTAssertNotNil(expected[tool.id], "Pin the open target of \(tool.id)")
        }
        for (id, target) in expected {
            XCTAssertEqual(ToolActionRouter.openTarget(for: id, isEnabled: enabled), target, id)
        }
        for (alias, id) in ["cloud-sync": "rclone", "cloudsync": "rclone", "rsync": "rclone",
                            "settings": "main", "home": "main",
                            "input-control": "input-devices"] {
            XCTAssertEqual(ToolActionRouter.openTarget(for: alias, isEnabled: enabled), .window(id), alias)
        }
        XCTAssertEqual(ToolActionRouter.openTarget(for: "window-control", isEnabled: enabled),
                       .mainPage("tool/stage-manager"))
        XCTAssertEqual(Set(expected.values.compactMap { target -> String? in
                           if case .window(let id) = target { return id }
                           return nil
                       }),
                       ToolActionRouter.windowIDs, "Every window scene has a tool that opens it")
        XCTAssertEqual(ToolActionRouter.openTarget(for: AppsBySamView.pageID, isEnabled: enabled),
                       .mainPage(AppsBySamView.pageID))
        XCTAssertEqual(ToolActionRouter.openTarget(for: FanPageView.pageID, isEnabled: enabled),
                       .mainPage(FanPageView.pageID))
        XCTAssertEqual(ToolActionRouter.openTarget(for: "some-plugin", isEnabled: enabled), .marketplace("some-plugin"))
    }

    /// Tool windows link to the main window tool page for settings, so no window shows a second copy.
    func testToolWindowSettingsOpenTheMainWindowPage() {
        XCTAssertEqual(ToolActionRouter.mainPageSettingsToolIDs.intersection(ToolActionRouter.windowIDs),
                       ToolActionRouter.windowIDs.subtracting(["main"]))
    }

    /// Mac Tweaks was removed: its links open the main window, and a saved Mac Tweaks page falls back to All tools.
    func testOldMacTweaksLinksAndSavedPageOpenTheMainWindow() throws {
        for path in ["mac-tweaks", "mac-tweaks/finder"] {
            let route = try XCTUnwrap(OpenToolRoute.parse(XCTUnwrap(URL(string: "macpowertoys://open/\(path)"))))
            for isEnabled in [true, false] {
                XCTAssertEqual(ToolActionRouter.openTarget(for: route.tool, isEnabled: { _ in isEnabled }), .window("main"), path)
            }
        }
        for page in ["mac-tweaks", "tool/mac-tweaks"] { XCTAssertFalse(MainPageRoute.canOpen(page), page) }
    }

    /// Share and Sound Control have no window: Settings and every page link change the main window's sidebar.
    func testSettingsOfAToolWithoutAWindowSelectItsSidebarPage() {
        for (id, settingsPage, other) in [("share-control", "settings", "log"), ("sound-control", "general", "equalizer"),
                                          ("media-control", "automatic", "tools")] {
            let key = ToolPages.storageKey(for: id), saved = UserDefaults.standard.string(forKey: key)
            defer { UserDefaults.standard.set(saved, forKey: key) }
            XCTAssertTrue(ToolPages.select(other, for: id))
            XCTAssertEqual(UserDefaults.standard.string(forKey: key), other)
            XCTAssertFalse(ToolPages.select("missing", for: id))
            ToolPages.openSettings(for: id)
            XCTAssertEqual(UserDefaults.standard.string(forKey: key), settingsPage)
            XCTAssertEqual(ToolActionRouter.openTarget(for: id, applets: [AppletHooks(id: id)], isEnabled: enabled),
                           .mainPage("tool/\(id)"))
        }
        for id in ["share-control", "sound-control"] {
            if let applet = AppletHooks.find(id) { XCTAssertNil(applet.openWindow, "\(id) must use the main window") }
        }
    }

    func testDisabledToolsOpenNothingButMainStillOpens() {
        for tool in ToolRegistry.builtInTools {
            XCTAssertEqual(ToolActionRouter.openTarget(for: tool.id, isEnabled: { _ in false }), .ignored, tool.id)
            XCTAssertEqual(ToolActionRouter.panelOpenTarget(for: tool.id, isEnabled: { _ in false }), .ignored, tool.id)
        }
        XCTAssertEqual(ToolActionRouter.openTarget(for: "main", isEnabled: { _ in false }), .window("main"))
    }

    /// The main window tool page's Open tile and Command-O open the tool, never a settings page.
    func testMainWindowOpenButtonsOpenTheToolNotAPage() {
        for tool in ToolRegistry.builtInTools where !["awake", "stage-manager", "text-extractor"].contains(tool.id) {
            let target = ToolActionRouter.openTarget(for: tool.id, isEnabled: enabled)
            if case .mainPage = target { XCTFail("\(tool.id) Open must not show a main-window page") }
        }
    }

    func testPanelArrowOpensTheSelectedTool() {
        let tabs: [TrayTab: ToolActionRouter.OpenTarget] = [
            .home: .window("main"), .cloudSync: .window("rclone"), .inputDevices: .window("input-devices"),
            .stageManager: .mainPage("tool/stage-manager"),
            .openWith: .marketplace("open-with")
        ]
        for tab in TrayTab.allCases {
            XCTAssertEqual(ToolActionRouter.panelOpenTarget(for: tab.openToolID, isEnabled: enabled), tabs[tab], tab.id)
        }
        let separate: [IndividualMenuBarTool: ToolActionRouter.OpenTarget] = [
            .cloudSync: .window("rclone"), .colorPicker: .window("color-picker"),
            .textExtractor: .mainPage("tool/text-extractor"), .inputDevices: .window("input-devices"),
            .awake: .mainPage("tool/awake"), .stageManager: .mainPage("tool/stage-manager"),
            .ruler: .ruler
        ]
        for tool in IndividualMenuBarTool.allCases {
            XCTAssertEqual(ToolActionRouter.panelOpenTarget(for: tool.id, isEnabled: enabled), separate[tool], tool.id)
        }
        // Portman's panel is Portman itself; reopening it from inside would do nothing.
        XCTAssertEqual(ToolActionRouter.panelOpenTarget(for: "portman", isEnabled: enabled), .mainPage("tool/portman"))
    }

    func testOpenLinksUseTheSameTargetsInBothSchemes() throws {
        for scheme in ["macpowertoys", "powertoys"] {
            for (id, target) in expected {
                let route = try XCTUnwrap(OpenToolRoute.parse(XCTUnwrap(URL(string: "\(scheme)://open/\(id)"))))
                XCTAssertNil(route.page)
                XCTAssertEqual(ToolActionRouter.openTarget(for: route.tool, isEnabled: enabled), target, "\(scheme) \(id)")
            }
            let action = try XCTUnwrap(ToolActionRouter.request(from: XCTUnwrap(URL(string: "\(scheme)://run/portman.open"))))
            XCTAssertEqual(action.action, .portmanOpen)
        }
    }
}
