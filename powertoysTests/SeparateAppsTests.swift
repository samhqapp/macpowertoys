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
        ]
        let page = SeparateAppPage(name: "Portman", summary: "Ports", category: ToolCategory.dev.rawValue,
                                   sections: [.init(id: "ports", title: "Ports", rows: rows)], applied: 12)
        defaults.set(try JSONEncoder().encode(page), forKey: SeparateAppPage.key)
        XCTAssertEqual(SeparateAppPage.read(defaults), page)
        XCTAssertFalse(SeparateAppPage.key.contains(".") || SeparateAppPage.changesKey.contains("."), "macOS sends no change of a key with a dot to another app")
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
