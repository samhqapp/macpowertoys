import Foundation
import XCTest

/// Source scans for two bugs a compiler cannot see. Each scan has one known-bad and one known-good sample.
final class SourceScanProps: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private static func swiftFiles(under folder: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    // MARK: SwiftUI views that start the Metal renderer

    /// A `Canvas` or a `.shadow(.inner)` fill makes SwiftUI start its in-process Metal renderer: about 130 MB for a
    /// second and 20 MB kept, each time a window shows the first one (Fan page, sensor menu, Portman charts).
    static func metalRendererUses(in source: String) -> [String] {
        source.components(separatedBy: .newlines).filter { line in
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//"), !code.hasPrefix("///") else { return false }
            return code.range(of: #"(^|[^A-Za-z])Canvas\s*(\{|\()"#, options: .regularExpression) != nil
                || code.contains(".shadow(.inner")
        }
    }

    func testMetalScanCatchesBadAndPassesGood() {
        XCTAssertEqual(Self.metalRendererUses(in: "Canvas { context, size in }\nshape.fill(fill.shadow(.inner(color: c)))").count, 2)
        XCTAssertEqual(Self.metalRendererUses(in: "Path { $0.addLines(points) }.stroke(color)\nwindow.samFixedCanvas(.main)\n// Canvas { }").count, 0)
    }

    func testAppAndSamUIViewsNeverStartTheMetalRenderer() {
        let folders = [Self.root.appendingPathComponent("powertoys"),
                       Self.root.deletingLastPathComponent().appendingPathComponent("sam-ui/Sources/SamUI")]
        var hits: [String] = []
        for file in folders.flatMap(Self.swiftFiles(under:)) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            hits += Self.metalRendererUses(in: source).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(hits, [], "Draw charts with Path shapes and inner shadows with SamInnerShadowFill, never Canvas or .shadow(.inner).")
    }

    // MARK: Install never deletes an app bundle inside /Applications

    /// AppCleaner's SmartDelete watches /Applications and pops up when a bundle there is deleted.
    static func applicationsDeletes(in script: String) -> [String] {
        script.components(separatedBy: .newlines).filter {
            $0.range(of: #"\brm\b[^\n]*\s/Applications/"#, options: .regularExpression) != nil
        }
    }

    func testInstallScanCatchesBadAndPassesGood() {
        XCTAssertEqual(Self.applicationsDeletes(in: "\trm -rf /Applications/MacPowerToys.app").count, 1)
        XCTAssertEqual(Self.applicationsDeletes(in: "\tmv /Applications/MacPowerToys.app \"$$old\"\n\trm -rf \"$$old\"").count, 0)
    }

    func testInstallNeverDeletesInsideApplications() throws {
        let files = [Self.root.appendingPathComponent("Makefile")]
            + ((try? FileManager.default.contentsOfDirectory(at: Self.root.appendingPathComponent("scripts"), includingPropertiesForKeys: nil)) ?? [])
        var hits: [String] = []
        for file in files {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            hits += Self.applicationsDeletes(in: source).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(hits, [], "Move the old bundle out of /Applications first (scripts/swap-installed-app.sh), then delete it there.")
    }
}
