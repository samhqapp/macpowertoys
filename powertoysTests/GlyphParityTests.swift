import XCTest
@testable import powertoys

/// The sidebar and the menu bar draw one glyph per tool: same shapes, only the line weight may differ.
final class GlyphParityTests: XCTestCase {
    private static let pairs = [
        ("SidebarGlyphRSync", "MenuBarGlyphCloud"),
        ("SidebarGlyphColorPicker", "MenuBarGlyphColorPicker"),
        ("SidebarGlyphTextExtractor", "MenuBarGlyphTextExtractor"),
        ("SidebarGlyphInputDevices", "MenuBarGlyphInputDevices"),
        ("SidebarGlyphStageManager", "MenuBarGlyphStageManager"),
        ("SidebarGlyphPortman", "PortmanStatusGlyph"),
        ("SidebarGlyphEventViewer", "EventViewerGlyph"),
        ("SidebarGlyphSystemControl", "MenuBarGlyphSystemControl"),
    ]

    func testAwakeSidebarIsTheOpenEyeWithItsRays() throws {
        XCTAssertEqual(try shapes("SidebarGlyphKwake"),
                       try shapes("MenuBarGlyphAwakeOpen") + shapes("MenuBarGlyphAwakeRays"))
    }

    func testSidebarAndMenuBarShareEveryShape() throws {
        for (sidebar, menuBar) in Self.pairs {
            let shapes = try shapes(sidebar)
            XCTAssertFalse(shapes.isEmpty, sidebar)
            XCTAssertEqual(shapes, try self.shapes(menuBar), "\(sidebar) and \(menuBar) drew different shapes")
        }
    }

    /// Fans has no traced glyph: every place draws the SF Symbol `fan`, at the height of the traced ones in the menu bar.
    @MainActor
    func testFansDrawsOneSymbolEverywhere() throws {
        XCTAssertEqual(SidebarGlyph.fan, "fan")
        XCTAssertNil(NSImage(named: "SidebarGlyphFan"))
        XCTAssertNil(NSImage(named: "MenuBarGlyphFan"))
        let image = try XCTUnwrap(StatusItemIcon.largeSymbol(SidebarGlyph.fan))
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(StatusItemIcon.rasterized(image).1.height, 13.6, accuracy: 0.6)
        XCTAssertNotNil(NSImage(named: "FanLogo"), "the full icon stays")
    }

    /// Path data and basic shape geometry, without stroke widths.
    private func shapes(_ asset: String) throws -> [String] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("powertoys/Assets.xcassets/\(asset).imageset")
        let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "svg" }, asset)
        let svg = try String(contentsOf: file, encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"\s(d|cx|cy|r|x|y|rx)="([^"]*)""#)
        return pattern.matches(in: svg, range: NSRange(svg.startIndex..., in: svg)).map {
            (svg as NSString).substring(with: $0.range).trimmingCharacters(in: .whitespaces)
        }
    }
}
