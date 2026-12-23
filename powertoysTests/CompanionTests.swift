import XCTest
@testable import powertoys

final class CompanionTests: XCTestCase {
    func testMacPowerToysShowsEveryToolItHoldsAndASeparateAppShowsOnlyItsOwn() {
        for id in ["awake", "portman"] { XCTAssertTrue(Companion.shows(id, companion: nil)) }
        XCTAssertTrue(Companion.shows("portman", companion: "portman"))
        XCTAssertFalse(Companion.shows("awake", companion: "portman"))
        XCTAssertFalse(Companion.isActive)
    }

    func testFirstStartCopiesTheToolsSettingsOnceButNotTheAppsOwnKeys() throws {
        let host = "com.surajmandal.powertoysTests.companion-host", app = "com.surajmandal.powertoysTests.companion"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: app))
        defer {
            defaults.removePersistentDomain(forName: host)
            defaults.removePersistentDomain(forName: app)
        }
        defaults.setPersistentDomain(["portman.hosts": "saved", "main.page": "settings", "shortcut.main-panel": "x"], forName: host)
        Companion.copyHostSettings(from: host, into: defaults)
        XCTAssertEqual(defaults.string(forKey: "portman.hosts"), "saved")
        XCTAssertNil(defaults.string(forKey: "main.page"))
        XCTAssertNil(defaults.string(forKey: "shortcut.main-panel"))
        // A later start keeps what the user changed in the separate app.
        defaults.set("changed", forKey: "portman.hosts")
        Companion.copyHostSettings(from: host, into: defaults)
        XCTAssertEqual(defaults.string(forKey: "portman.hosts"), "changed")
    }
}
