import XCTest
@testable import powertoys

@MainActor
final class SettingsManagerTests: XCTestCase {
    func testToolEnablementRoundTrip() {
        let defaults = UserDefaults.standard
        let toolsKey = "powertoys.disabledTools"
        let savedTools = defaults.object(forKey: toolsKey)
        defer {
            if let savedTools { defaults.set(savedTools, forKey: toolsKey) }
            else { defaults.removeObject(forKey: toolsKey) }
        }

        defaults.removeObject(forKey: toolsKey)
        SettingsManager.shared.setToolEnabled(true, for: "test-toggle")
        XCTAssertTrue(SettingsManager.shared.isToolEnabled("test-toggle"))

        SettingsManager.shared.setToolEnabled(false, for: "test-toggle")
        XCTAssertFalse(SettingsManager.shared.isToolEnabled("test-toggle"))
        XCTAssertTrue((defaults.stringArray(forKey: toolsKey) ?? []).contains("test-toggle"))
        SettingsManager.shared.setToolEnabled(true, for: "test-toggle")
    }
}
