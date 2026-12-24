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
        for id in ["fan", "logs", "companion-two", "mac-tweaks", "portman", "companion-one", "system-control"] {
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
        defaults.setPersistentDomain(["companionTwo.driveTestGB": 4, "app.appearance": "light", "portman.hosts": "private",
                                      "camera-control.script": "private", "main.page": "settings"], forName: host)
        for name in ["companion-history.json", "notes.json"] { try Data("old".utf8).write(to: hostFolder.appendingPathComponent(name)) }

        func copy() { Companion.copyHostSettings(tool: "companion-two", from: host, into: defaults, hostFolder: hostFolder, folder: folder) }
        // A copy that fails leaves the first start open, so the next one tries again.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        copy()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        copy()
        XCTAssertEqual(defaults.integer(forKey: "companionTwo.driveTestGB"), 4)
        XCTAssertEqual(defaults.string(forKey: "app.appearance"), "light")
        for key in ["portman.hosts", "camera-control.script", "main.page"] { XCTAssertNil(defaults.object(forKey: key), key) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["companion-history.json"])

        // A later start keeps what the user changed in the separate app.
        defaults.set(1, forKey: "companionTwo.driveTestGB")
        copy()
        XCTAssertEqual(defaults.integer(forKey: "companionTwo.driveTestGB"), 1)
    }

    func testASeparateAppsOwnLinksReachItsTool() throws {
        XCTAssertFalse(DeepLinkHandler.isSupportedScheme("macpowertoys.companion-one"))
        XCTAssertTrue(DeepLinkHandler.isSupportedScheme("macpowertoys.companion-one", companion: "macpowertoys.companion-one"))
        XCTAssertFalse(DeepLinkHandler.isSupportedScheme("macpowertoys.portman", companion: "macpowertoys.companion-one"))
    }
}
