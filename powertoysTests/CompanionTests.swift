import XCTest
@testable import powertoys

@MainActor
final class CompanionTests: XCTestCase {
    func testMacPowerToysShowsEveryToolItHoldsAndASeparateAppShowsOnlyItsOwn() {
        for id in ["awake", "portman"] { XCTAssertTrue(Companion.shows(id, companion: nil)) }
        XCTAssertTrue(Companion.shows("portman", companion: "portman"))
        XCTAssertFalse(Companion.shows("awake", companion: "portman"))
        XCTAssertFalse(Companion.isActive)
    }

    /// Fans once saved "all-tools" as its last page and then opened on an empty list of tools.
    func testASeparateAppOpensOnItsToolAndNeverOnAllTools() {
        for id in ["fan", "logs", "portman", "system-control", "example"] {
            for page in ["all-tools", "favorites", id] { XCTAssertEqual(MainPageRoute.page(page, companion: id), id) }
            XCTAssertEqual(MainPageRoute.page("settings", companion: id), "settings")
        }
        XCTAssertEqual(MainPageRoute.page("all-tools", companion: nil), "all-tools")
    }

    func testFirstStartCopiesOnlyTheToolsOwnSettingsAndFilesOnce() throws {
        let host = "com.surajmandal.powertoysTests.companion-host", app = "com.surajmandal.powertoysTests.companion"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: app))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("companion-\(UUID().uuidString)")
        let hostFolder = root.appendingPathComponent("host"), folder = root.appendingPathComponent("app")
        for url in [hostFolder, folder] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer {
            defaults.removePersistentDomain(forName: host)
            defaults.removePersistentDomain(forName: app)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.setPersistentDomain(["example.size": 4, "app.appearance": "light", "portman.hosts": "private",
                                      "notes.text": "private", "main.page": "settings"], forName: host)
        for name in ["example.json", "notes.json"] { try Data("old".utf8).write(to: hostFolder.appendingPathComponent(name)) }

        func copy() {
            Companion.copyHostSettings(tool: "example-tool", from: host, into: defaults, hostFolder: hostFolder, folder: folder,
                                       ownKeys: ["example-tool": ["example."], "portman": ["portman."]],
                                       ownFiles: ["example-tool": ["example.json"]])
        }
        // A copy that fails leaves the first start open, so the next one tries again.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        copy()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        copy()
        XCTAssertEqual(defaults.integer(forKey: "example.size"), 4)
        XCTAssertEqual(defaults.string(forKey: "app.appearance"), "light")
        for key in ["portman.hosts", "notes.text", "main.page"] { XCTAssertNil(defaults.object(forKey: key), key) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["example.json"])

        // A later start keeps what the user changed in the separate app.
        defaults.set(1, forKey: "example.size")
        copy()
        XCTAssertEqual(defaults.integer(forKey: "example.size"), 1)
    }

    /// These prefixes are on people's Macs: another one would skip their settings on the first start.
    func testTheSettingKeysOfThePublicSeparateAppsStay() {
        XCTAssertEqual(Companion.ownKeys["portman"], ["portman.", "systemMonitor.remoteHost"])
        XCTAssertEqual(Companion.ownKeys["fan"], ["fan."])
        XCTAssertEqual(Companion.ownKeys["logs"], ["logs."])
    }

    private func infoPlist(of tool: String, _ more: String...) throws -> NSDictionary {
        let plist = FileManager.default.temporaryDirectory.appendingPathComponent("companion-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: plist) }
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let script = Process()
        script.executableURL = URL(filePath: "/bin/zsh")
        script.arguments = [repo.appending(path: "scripts/companion.zsh").path, tool, "Example", plist.path] + more
        try script.run()
        script.waitUntilExit()
        XCTAssertEqual(script.terminationStatus, 0)
        return try XCTUnwrap(NSDictionary(contentsOf: plist))
    }

    /// Task Manager Pro reads this to show a separate app under MacPowerToys.
    func testASeparateAppNamesMacPowerToysAsItsParent() throws {
        let info = try infoPlist(of: "example")
        XCTAssertEqual(info["SamParentBundleIdentifier"] as? String, AppIdentity.bundleIdentifier)
        XCTAssertEqual(info["MPTCompanionTool"] as? String, "example")
    }

    /// Only an app that installs the root helper names it, and an app can bring keys of its own.
    func testTheInfoPlistOfASeparateAppNamesTheRootHelperOnlyWhenAsked() throws {
        XCTAssertNil(try infoPlist(of: "example")["SMPrivilegedExecutables"])
        XCTAssertEqual(try infoPlist(of: "example", "1")["SMPrivilegedExecutables"] as? [String: String],
                       [MacPowerToysHelperContract.label: MacPowerToysHelperContract.helperRequirement])
        let more = FileManager.default.temporaryDirectory.appendingPathComponent("more keys \(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: more) }
        try PropertyListSerialization.data(fromPropertyList: ["MPTSupportFolders": ["Example"], "MPTCompanionTool": "other"],
                                           format: .xml, options: 0).write(to: more)
        let info = try infoPlist(of: "example", "", more.path)
        XCTAssertEqual(info["MPTSupportFolders"] as? [String], ["Example"])
        XCTAssertEqual(info["MPTCompanionTool"] as? String, "example")
    }

    /// Every separate app once stood in the Dock and in Command-Tab all day.
    func testASeparateAppIsInTheDockOnlyWhileAWindowIsOpen() throws {
        XCTAssertEqual(try infoPlist(of: "example")["LSUIElement"] as? Bool, true)
        XCTAssertNil(try infoPlist(of: "logs")["LSUIElement"], "It has no menu bar icon, only its window.")
        XCTAssertTrue(DockPresence.isMenuBarApp("example"))
        for tool in [nil, "logs"] { XCTAssertFalse(DockPresence.isMenuBarApp(tool)) }
        // MacPowerToys opens the app that is only a window. A switch would start it with no window, and it quits.
        for tool in ["logs", "portman", "fan"] {
            let app = InstalledApp(id: tool, name: tool, app: URL(filePath: "/\(tool).app"), bundleID: "org.example.\(tool)")
            XCTAssertEqual(app.isOnlyWindow, !DockPresence.isMenuBarApp(tool))
            let page = SeparateAppTool(id: tool, app: app.app, bundleID: app.bundleID, iconFileURL: nil)
            XCTAssertEqual(page.isOnlyWindow, app.isOnlyWindow)
        }

        XCTAssertEqual(DockPresence.policy(hasWindow: false, isOpening: false), .accessory)
        XCTAssertEqual(DockPresence.policy(hasWindow: false, isOpening: true), .regular)
        XCTAssertEqual(DockPresence.policy(hasWindow: true, isOpening: false), .regular)

        // AppKit lets only a window that is really on the screen become main, and the test shows none.
        final class Shown: NSWindow { override var isVisible: Bool { true }; override var canBecomeMain: Bool { true } }
        final class ShownPanel: NSPanel { override var isVisible: Bool { true } }
        let frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertTrue(DockPresence.isOpenWindow(Shown(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: true)))
        XCTAssertFalse(DockPresence.isOpenWindow(NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)), "Closed")
        XCTAssertFalse(DockPresence.isOpenWindow(ShownPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)), "Popover")
    }

    func testOnlyAPersonsSecondOpenAsksForTheFront() {
        func event(_ id: AEEventID, _ value: Int32?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: id, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let value { event.setParam(NSAppleEventDescriptor(int32: value), forKeyword: 0x6161_7064) }
            return event
        }
        XCTAssertTrue(AppDelegate.asksForFront(event(kAEReopenApplication, 1)))
        XCTAssertFalse(AppDelegate.asksForFront(event(kAEReopenApplication, nil)), "open -g")
        XCTAssertFalse(AppDelegate.asksForFront(event(kAEOpenApplication, 1)))
        XCTAssertFalse(AppDelegate.asksForFront(nil))
    }

    func testAButtonInMacPowerToysBringsTheSeparateAppForward() {
        for id in ["com.surajmandal.macpowertoys", "com.surajmandal.macpowertoys.example"] { XCTAssertTrue(AppDelegate.isOwnApp(id), id) }
        for id in [nil, "com.surajmandal.macpowertoysX", "com.example.browser"] { XCTAssertFalse(AppDelegate.isOwnApp(id)) }
    }

    func testASeparateAppsOwnLinksReachItsTool() throws {
        let scheme = "macpowertoys.example-tool"
        XCTAssertFalse(DeepLinkHandler.isSupportedScheme(scheme))
        XCTAssertTrue(DeepLinkHandler.isSupportedScheme(scheme, companion: scheme))
        XCTAssertFalse(DeepLinkHandler.isSupportedScheme("macpowertoys.portman", companion: scheme))
        // The button in the menu opens the app's own window, so its link must name the scheme that only this app takes.
        let link = try XCTUnwrap(SeparateApps.windowLink(id: "example", bundleID: "com.surajmandal.macpowertoys.example-tool"))
        XCTAssertEqual(link.absoluteString, "macpowertoys.example-tool://open/example/window")
        XCTAssertTrue(DeepLinkHandler.isSupportedScheme(link.scheme, companion: scheme))
        // Only our prefix at the front goes, once.
        XCTAssertEqual(SeparateApps.windowLink(id: "a", bundleID: "com.surajmandal.x.com.surajmandal.y")?.scheme, "x.com.surajmandal.y")
        for bundleID in ["org.example.tool", "org.com.surajmandal.tool", ""] { XCTAssertNil(SeparateApps.windowLink(id: "example", bundleID: bundleID), bundleID) }
        for id in ["", "Example", "a/b", "a b", "../x", "a?quiet", "é"] {
            XCTAssertNil(SeparateApps.windowLink(id: id, bundleID: "com.surajmandal.macpowertoys.example-tool"), id)
        }
    }
}
