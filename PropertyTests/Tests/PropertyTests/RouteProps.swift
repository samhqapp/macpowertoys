import Foundation
import XCTest
@testable import MPTLogic

@MainActor
final class RouteProps: XCTestCase {
    private static let idBytes = Array("abcdefghijklmnopqrstuvwxyz0123456789-")
    private static let pageBytes = Array("abcXYZ019-_. ~!$&'()*+,;=:@%?#éü日本🙂\\/\t\n")
    /// Encodes everything a path segment cannot carry raw, `%` and `/` included.
    private static let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%;"))

    private func toolID(_ g: inout Gen) -> String {
        String((0..<g.int(1...80)).map { _ in g.pick(Self.idBytes) })
    }

    private func encoded(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: Self.segmentAllowed)!
    }

    /// A page segment the parser must keep: non-empty, not `.` or `..`, no slash, backslash, or control character.
    private func pageSegment(_ g: inout Gen) -> String {
        while true {
            let text = String((0..<g.int(1...24)).map { _ in g.pick(Self.pageBytes) })
            let bad = text == "." || text == ".." || text.contains("/") || text.contains("\\")
                || text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            if !bad { return text }
        }
    }

    /// c73fb6d1, 8d20d45d: macpowertoys://open/<tool>/<page...> round-trips for any tool id and any nested,
    /// mixed-case, percent-encoded page.
    func testOpenRouteRoundTrips() {
        forAll("OpenToolRoute round-trips") { g in
            let tool = toolID(&g)
            let segments = (0..<g.int(0...4)).map { _ in pageSegment(&g) }
            let scheme = g.pick(["macpowertoys", "powertoys"])
            let path = ([tool] + segments).map(encoded).joined(separator: "/")
            guard let url = URL(string: "\(scheme)://open/\(path)") else { return "no URL for \(path)" }
            let expected = OpenToolRoute(tool: tool, page: segments.isEmpty ? nil : segments.joined(separator: "/"))
            let parsed = OpenToolRoute.parse(url)
            return parsed == expected ? nil : "\(url): \(String(describing: parsed))"
        }
    }

    /// The deep-link entries in main-shell.md: junk URLs never crash, and a parsed route always names a tool made
    /// only of a-z, 0-9, and dashes, so no link can reach a path, a file, or another tool's window.
    func testJunkNeverOpensAWrongTool() {
        let junk = Array("abcABC09-_./\\%?#@:=&+ 日\n") + ["%2F", "%2E%2E", "%00", "%0A", "%5C", "..", "//"].flatMap { Array($0) }
        forAll("junk open links stay safe") { g in
            let tail = String((0..<g.int(0...40)).map { _ in g.pick(junk) })
            let prefix = g.pick(["macpowertoys://open/", "powertoys://open/", "macpowertoys://open", "macpowertoys://run/",
                                 "macpowertoys://user@open/", "macpowertoys://open:80/", "http://open/", "MACPOWERTOYS://open/"])
            guard let url = URL(string: prefix + tail), let route = OpenToolRoute.parse(url) else { return nil }
            let safe = !route.tool.isEmpty && route.tool.utf8.count <= 80
                && route.tool.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
                && url.host == "open" && url.user == nil && url.port == nil && url.fragment == nil
                && !(route.page?.split(separator: "/", omittingEmptySubsequences: false) ?? [])
                    .contains { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\\") }
                && !(route.page ?? "").unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            return safe ? nil : "\(url): \(route)"
        }
    }

    /// 5ae9f63d, 413789e8: macpowertoys://run/<action>?... round-trips every action and its parameters, and only
    /// activate=1 brings the app forward.
    func testRunActionRoundTrips() {
        let values = Array("abcXYZ09 -_.~&=+?/%#é")
        forAll("run action round-trips") { g in
            let action = g.pick(ToolActionID.allCases)
            var parameters: [String: String] = [:]
            for index in 0..<g.int(0...4) {
                parameters["p\(index)\(g.pick(["", "x", "seconds", "date"]))"] = String((0..<g.int(0...12)).map { _ in g.pick(values) })
            }
            let activate = g.pick([nil, "1", "0", "yes", ""])
            var components = URLComponents()
            components.scheme = g.pick(["macpowertoys", "powertoys"])
            components.host = "run"
            components.path = "/\(action.rawValue)"
            var items = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
            if let activate { items.insert(URLQueryItem(name: "activate", value: activate), at: g.int(0...items.count)) }
            components.queryItems = items.isEmpty ? nil : items
            guard let url = components.url else { return "no URL for \(components)" }
            let expected = ToolActionRequest(action: action, parameters: parameters, activateApp: activate == "1")
            let parsed = ToolActionRouter.request(from: url)
            return parsed == expected ? nil : "\(url): \(String(describing: parsed))"
        }
    }

    /// bb85defb, 413789e8: a run link with a wrong host, an unknown action, or extra path parts runs nothing.
    func testRunJunkRunsNothing() {
        forAll("junk run links run nothing") { g in
            let action = g.pick(ToolActionID.allCases).rawValue
            let url = g.pick([
                "macpowertoys://open/\(action)", "macpowertoys://run/\(action)/x", "macpowertoys://run/x/\(action)",
                "macpowertoys://run/\(action.uppercased())", "http://run/\(action)", "macpowertoys://run/",
                "macpowertoys://run/\(action)x", "macpowertoys://run/\(action.dropLast())",
            ])
            return ToolActionRouter.request(from: URL(string: url)!) == nil ? nil : url
        }
    }

    /// The resource-counts diagnostics route matches only its exact URL; any added part turns it off.
    func testResourceCountsURLIsExact() {
        XCTAssertTrue(DeepLinkHandler.isResourceCountsDiagnosticsURL(URL(string: "macpowertoys://diagnostics/resource-counts")!))
        for variant in ["powertoys://diagnostics/resource-counts", "macpowertoys://diagnostics/resource-counts?x=1",
                        "macpowertoys://diagnostics/resource-counts#a", "macpowertoys://u@diagnostics/resource-counts",
                        "macpowertoys://diagnostics:1/resource-counts", "macpowertoys://diagnostics/resource-counts/x",
                        "macpowertoys://diagnostics/Resource-counts", "macpowertoys://open/resource-counts"] {
            XCTAssertFalse(DeepLinkHandler.isResourceCountsDiagnosticsURL(URL(string: variant)!), variant)
        }
    }

    /// Every built-in tool id in the registry (Tool.swift) and every action's tool opens by link, and no tool's window
    /// id can be mistaken for another's ("<id>-..." window suffixes, bb85defb).
    func testEveryToolHasARouteAndOwnWindows() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("../../../powertoys/Models/Tool.swift"), encoding: .utf8)
        let registry = try source.matches(of: Regex(#"let id = "([^"]+)""#)).compactMap { $0.output[1].substring.map(String.init) }
        XCTAssertGreaterThanOrEqual(registry.count, 9, "Tool.swift ids moved; update this scan")
        let ids = Set(registry + ToolActionID.allCases.map(\.toolID) + ["main"])
        for id in ids {
            XCTAssertEqual(OpenToolRoute.parse(URL(string: "macpowertoys://open/\(id)")!), OpenToolRoute(tool: id, page: nil), id)
            XCTAssertEqual(ToolActionRouter.resolvedWindowID(id), id, "\(id) is shadowed by an alias")
            for other in ids where other != id {
                XCTAssertFalse(ToolActionRouter.windowIdentifier(other, matches: id), "\(other) window counts as \(id)")
                XCTAssertFalse(ToolActionRouter.windowIdentifier("\(other)-1", matches: id), "\(other)-1 window counts as \(id)")
            }
        }
        for alias in ["cloud-sync", "cloudsync", "rsync", "settings", "home"] {
            let target = ToolActionRouter.resolvedWindowID(alias)
            XCTAssertTrue(ids.contains(target) && ToolActionRouter.resolvedWindowID(target) == target, alias)
        }
    }
}
