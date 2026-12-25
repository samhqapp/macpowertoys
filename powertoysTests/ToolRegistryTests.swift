import SamUI
import XCTest
@testable import powertoys

final class ToolRegistryTests: XCTestCase {
    func testRegistryContainsEveryShippedTool() {
        XCTAssertEqual(
            Set(ToolRegistry.builtInTools.map(\.id)),
            Set(["rclone", "logs", "ruler", "awake", "color-picker", "text-extractor", "input-devices", "portman", "stage-manager"])
        )
    }

    func testAllToolsStartsWithBuiltIns() {
        XCTAssertEqual(
            Array(ToolRegistry.allTools.prefix(ToolRegistry.builtInTools.count)).map(\.id),
            ToolRegistry.builtInTools.map(\.id)
        )
    }

    /// A tool's ID is written out in several tables; a new tool must be in each of them.
    @MainActor
    func testEveryBuiltInToolIsInEveryTable() {
        for id in ToolRegistry.builtInTools.map(\.id) {
            XCTAssertNotNil(ToolGlyph(rawValue: id), "ToolGlyph: \(id)")
            XCTAssertNotNil(SidebarGlyph.assetName(for: id), "SidebarGlyph: \(id)")
            let target = ToolActionRouter.openTarget(for: id, isEnabled: { _ in true })
            XCTAssertNotEqual(target, .marketplace(id), "ToolActionRouter: \(id)")
            guard case .window(let window) = target else { continue }
            XCTAssertNotNil(SamWindowCanvas.appTool(window), "ToolWindowCanvas: \(id)")
            XCTAssertEqual(WindowStateManager.storageIdentifier(for: window), window, "WindowStateManager: \(id)")
            XCTAssertEqual(AppDelegate.quitCommandToolID(for: window), id, "AppDelegate quit: \(id)")
            XCTAssertNotEqual(AppDelegate.dockIconAsset(for: window), "AppIcon", "AppDelegate Dock icon: \(id)")
        }
    }

    func testToolIdentifiersAreUnique() {
        let identifiers = ToolRegistry.allTools.map(\.id)
        XCTAssertEqual(identifiers.count, Set(identifiers).count)
    }
}
