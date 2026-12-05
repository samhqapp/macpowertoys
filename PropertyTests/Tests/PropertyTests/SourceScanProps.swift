import Foundation
import XCTest

/// Source scans for bugs a compiler cannot see. Each scan has one known-bad and one known-good sample.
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

    // MARK: The shared color panel is made only when someone opens it

    /// Making `NSColorPanel.shared` loads every color picker: about 190 MB (130 MB graphics) for two seconds and
    /// 45 MB after. Ruler made it on every first open (345 MB). Touch it only in a function that opens, shows, or
    /// presents the panel, or after a `sharedColorPanelExists` check in the same function.
    static func eagerColorPanelUses(in source: String) -> [String] {
        var function = ""
        var checked = false
        var hits: [String] = []
        for line in source.components(separatedBy: .newlines) {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//") else { continue }
            if let name = code.range(of: #"\bfunc\s+\w+"#, options: .regularExpression) {
                function = String(code[name]).lowercased()
                checked = false
            }
            if code.contains("sharedColorPanelExists") { checked = true }
            guard code.range(of: #"NSColorPanel\.shared\b"#, options: .regularExpression) != nil else { continue }
            let opens = ["open", "show", "present"].contains { function.contains($0) }
            if !opens && !checked { hits.append(code) }
        }
        return hits
    }

    func testColorPanelScanCatchesBadAndPassesGood() {
        let bad = "func configure() {\n    let panel = NSColorPanel.shared\n}\nfunc subscribe() {\n    center.addObserver(forName: n, object: NSColorPanel.shared, queue: .main) { _ in }\n}"
        XCTAssertEqual(Self.eagerColorPanelUses(in: bad).count, 2)
        let good = "func configure() {\n    guard NSColorPanel.sharedColorPanelExists else { return }\n    let panel = NSColorPanel.shared\n}\nfunc openColorPanel() {\n    let panel = NSColorPanel.shared\n}"
        XCTAssertEqual(Self.eagerColorPanelUses(in: good).count, 0)
    }

    func testColorPanelIsMadeOnlyWhenOpened() {
        let folders = [Self.root.appendingPathComponent("powertoys"),
                       Self.root.deletingLastPathComponent().appendingPathComponent("sam-ui/Sources/SamUI"),
                       Self.root.deletingLastPathComponent().appendingPathComponent("macpowertoys-pro/Sources")]
        var hits: [String] = []
        for file in folders.flatMap(Self.swiftFiles(under:)) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            hits += Self.eagerColorPanelUses(in: source).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(hits, [], "Guard with NSColorPanel.sharedColorPanelExists, or observe with object: nil; make the panel only when opening it.")
    }

    // MARK: The system log is read only in a child process

    /// Every in-process `OSLogStore` read keeps about 15 MB for good; Event Viewer grew 63 to 230 MB over ten
    /// opens. Only `SystemLogReader.readEntries`, which runs in the `--read-system-log` child, may make a store.
    static func inProcessLogStores(in source: String, file: String) -> [String] {
        source.components(separatedBy: .newlines).filter { line in
            let code = line.trimmingCharacters(in: .whitespaces)
            return !code.hasPrefix("//") && code.contains("OSLogStore(")
                && !(file == "LogsWindowView.swift" && code == "let store = try OSLogStore(scope: .system)")
        }
    }

    func testLogStoreScanCatchesBadAndPassesGood() {
        XCTAssertEqual(Self.inProcessLogStores(in: "let store = try OSLogStore(scope: .system)", file: "Other.swift").count, 1)
        XCTAssertEqual(Self.inProcessLogStores(in: "    let store = try OSLogStore(scope: .system)", file: "LogsWindowView.swift").count, 0)
    }

    func testSystemLogIsReadOnlyInTheChild() throws {
        var hits: [String] = []
        for file in Self.swiftFiles(under: Self.root.appendingPathComponent("powertoys")) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            hits += Self.inProcessLogStores(in: source, file: file.lastPathComponent).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(hits, [], "Read the system log through SystemLogReader.readEntriesInChild, never OSLogStore in the app process.")
        let logs = try String(contentsOf: Self.root.appendingPathComponent("powertoys/Views/Logs/LogsWindowView.swift"), encoding: .utf8)
        XCTAssertTrue(logs.contains("= { try SystemLogReader.readEntriesInChild(range: $0) }"),
                      "SystemLogReader's default read must be readEntriesInChild.")
    }

    // MARK: Live numbers never use the numericText transition

    /// `.numericText` draws each digit again at every frame's scale and blur on CoreGraphics layers, and
    /// CoreGraphics caches each copy: the menu panel's live numbers took MacPowerToys from 74 to 411 MB in 40 s.
    static func numericTextUses(in source: String) -> [String] {
        source.components(separatedBy: .newlines).filter { line in
            let code = line.trimmingCharacters(in: .whitespaces)
            return !code.hasPrefix("//") && code.contains(".numericText")
        }
    }

    func testNumericTextScanCatchesBadAndPassesGood() {
        XCTAssertEqual(Self.numericTextUses(in: "Text(cpu).contentTransition(.numericText(value: load))").count, 1)
        XCTAssertEqual(Self.numericTextUses(in: "SamLinearNumberText(cpu, pace: .cpu)\n// Never `.numericText`: it caches glyphs").count, 0)
    }

    func testLiveNumbersNeverUseNumericText() {
        let folders = [Self.root.appendingPathComponent("powertoys"),
                       Self.root.deletingLastPathComponent().appendingPathComponent("sam-ui/Sources/SamUI"),
                       Self.root.deletingLastPathComponent().appendingPathComponent("macpowertoys-pro/Sources")]
        var hits: [String] = []
        for file in folders.flatMap(Self.swiftFiles(under:)) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            hits += Self.numericTextUses(in: source).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(hits, [], "Show a changing number with SamLinearNumberText (it rolls in whole pixels), never .numericText.")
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

    // MARK: Queues that talk to the fan helper name their QoS

    /// The helper runs throttled at priority 20 and handles each XPC message at the sender's QoS. A queue with no QoS
    /// sent every fan write at 20, and under a heavy build the reply missed the 8 s wait (Max and Curve fell to Auto).
    static func queuesWithoutQoS(in source: String) -> [String] {
        source.components(separatedBy: .newlines).filter { line in
            let code = line.trimmingCharacters(in: .whitespaces)
            return !code.hasPrefix("//") && code.contains("DispatchQueue(label:") && !code.contains("qos:")
        }
    }

    func testQueueQoSScanCatchesBadAndPassesGood() {
        XCTAssertEqual(Self.queuesWithoutQoS(in: #"static let controlQueue = DispatchQueue(label: "fan-control")"#).count, 1)
        XCTAssertEqual(Self.queuesWithoutQoS(in: #"static let controlQueue = DispatchQueue(label: "fan-control", qos: .userInitiated)"#).count, 0)
    }

    func testFanHelperQueuesNameTheirQoS() {
        let core = Self.root.appendingPathComponent("powertoys/Core")
        let files = ["FanControlService.swift", "FanDriver.swift", "FanHelperService.swift", "NativeFanReader.swift"]
        var hits: [String] = []
        for name in files {
            guard let source = try? String(contentsOf: core.appendingPathComponent(name), encoding: .utf8) else { continue }
            hits += Self.queuesWithoutQoS(in: source).map { "\(name): \($0)" }
        }
        XCTAssertEqual(hits, [], "Give the queue a QoS (qos: .userInitiated) so its helper writes are not handled at priority 20.")
    }
}
