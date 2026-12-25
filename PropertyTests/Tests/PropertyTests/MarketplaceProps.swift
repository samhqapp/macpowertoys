import Foundation
import XCTest
@testable import MPTLogic

final class MarketplaceProps: XCTestCase {
    private static let hex = Array("0123456789abcdef")
    private static let team = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    private static let idChars = Array("abcdefghijklmnopqrstuvwxyz0123456789-")

    private func text(_ g: inout Gen, _ alphabet: [Character], _ count: Int) -> String {
        String((0..<count).map { _ in g.pick(alphabet) })
    }

    private func version(_ g: inout Gen) -> String {
        (0..<g.int(1...4)).map { _ in String(g.int(0...30)) }.joined(separator: ".")
    }

    private func validTool(_ g: inout Gen, id: String? = nil) -> [String: Any] {
        [
            "id": id ?? (text(&g, Array("abc123"), 1) + text(&g, Self.idChars, g.int(0...63))),
            "name": "Tool", "summary": "Does one thing.", "category": g.pick(MarketplaceToolCategory.allCases).rawValue,
            "manual": [["title": "Use", "points": ["Open it."]]], "iconURL": "https://x.dev/i.png",
            "version": version(&g), "build": g.int(1...9999), "minHostVersion": version(&g), "minHostBuild": g.int(0...99),
            "minMacOSVersion": version(&g),
            "artifact": ["url": "https://x.dev/a.zip", "sha256": text(&g, Self.hex, 64), "bundleID": "dev.x.tool",
                         "teamID": text(&g, Self.team, 10), "architectures": g.bool() ? ["arm64"] : ["arm64", "x86_64"]],
            "settingsSync": ["keys": ["a.b", "c_d"]],
        ]
    }

    private func catalog(_ tools: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "formatVersion": 1, "source": ["id": "samhq", "name": "Sam", "updated": "2026-12-01T00:00:00Z"], "tools": tools,
        ])
    }

    /// One bad field in an entry (checksum, team id, version, build, URL, arch, settings key) and the reason it is bad.
    private static let breakers: [(String, (inout [String: Any]) -> Void)] = [
        ("sha256 63 chars", { t in var a = t["artifact"] as! [String: Any]; a["sha256"] = String(repeating: "a", count: 63); t["artifact"] = a }),
        ("sha256 uppercase", { t in var a = t["artifact"] as! [String: Any]; a["sha256"] = String(repeating: "A", count: 64); t["artifact"] = a }),
        ("sha256 not hex", { t in var a = t["artifact"] as! [String: Any]; a["sha256"] = String(repeating: "g", count: 64); t["artifact"] = a }),
        ("team id lowercase", { t in var a = t["artifact"] as! [String: Any]; a["teamID"] = "gf57jxjf5a"; t["artifact"] = a }),
        ("team id 11 chars", { t in var a = t["artifact"] as! [String: Any]; a["teamID"] = "GF57JXJF5AA"; t["artifact"] = a }),
        ("bundle id one part", { t in var a = t["artifact"] as! [String: Any]; a["bundleID"] = "tool"; t["artifact"] = a }),
        ("artifact http", { t in var a = t["artifact"] as! [String: Any]; a["url"] = "http://x.dev/a.zip"; t["artifact"] = a }),
        ("no architectures", { t in var a = t["artifact"] as! [String: Any]; a["architectures"] = [String](); t["artifact"] = a }),
        ("repeated arch", { t in var a = t["artifact"] as! [String: Any]; a["architectures"] = ["arm64", "arm64"]; t["artifact"] = a }),
        ("version empty part", { t in t["version"] = "1..2" }),
        ("version five parts", { t in t["version"] = "1.2.3.4.5" }),
        ("version letters", { t in t["version"] = "1.2b" }),
        ("version sign", { t in t["version"] = "+1.2" }),
        ("version overflow", { t in t["version"] = "99999999999999999999" }),
        ("version non-ascii digit", { t in t["version"] = "1.٣" }),
        ("min host version bad", { t in t["minHostVersion"] = "" }),
        ("min macOS bad", { t in t["minMacOSVersion"] = "26.x" }),
        ("build 0", { t in t["build"] = 0 }),
        ("min host build -1", { t in t["minHostBuild"] = -1 }),
        ("icon http", { t in t["iconURL"] = "http://x.dev/i.png" }),
        ("id uppercase", { t in t["id"] = "Tool" }),
        ("id starts with dash", { t in t["id"] = "-tool" }),
        ("id 65 chars", { t in t["id"] = String(repeating: "a", count: 65) }),
        ("empty name", { t in t["name"] = "" }),
        ("name 101 chars", { t in t["name"] = String(repeating: "n", count: 101) }),
        ("summary 71 chars", { t in t["summary"] = String(repeating: "s", count: 71) }),
        ("empty manual point", { t in t["manual"] = [["title": "Use", "points": [""]]] }),
        ("no settings keys", { t in t["settingsSync"] = ["keys": [String]()] }),
        ("settings key with space", { t in t["settingsSync"] = ["keys": ["a b"]] }),
        ("repeated settings key", { t in t["settingsSync"] = ["keys": ["a", "a"]] }),
    ]

    /// 11c723fa (validation part): a valid catalog loads, and any entry with one bad checksum, team id, version, or
    /// other field makes the whole catalog fail with a catalog error, so no bad update ever reaches the installer.
    func testValidationRefusesEveryBadEntry() {
        forAll("marketplace validation") { g in
            var tools = (0..<g.int(1...4)).enumerated().map { validTool(&g, id: "tool-\($0.offset)") }
            guard let good = try? catalog(tools) else { return "no JSON" }
            do { _ = try MarketplaceCatalog.decode(good, reservedToolIDs: ["ruler"]) } catch { return "valid catalog refused: \(error)" }
            let (name, breakIt) = g.pick(Self.breakers)
            let index = g.int(0...tools.count - 1)
            breakIt(&tools[index])
            guard let bad = try? catalog(tools) else { return "no JSON" }
            do {
                _ = try MarketplaceCatalog.decode(bad, reservedToolIDs: [])
                return "\(name) accepted"
            } catch is MarketplaceCatalogError {
                return nil
            } catch {
                return "\(name) threw \(error)"
            }
        }
    }

    /// Duplicate ids and ids of built-in tools are refused, so a catalog cannot replace Ruler or another installed tool.
    func testDuplicateAndReservedIDsRefused() throws {
        var g = Gen(seed: Gen.seed)
        let one = validTool(&g, id: "ruler")
        XCTAssertThrowsError(try MarketplaceCatalog.decode(catalog([one]), reservedToolIDs: ["ruler"])) {
            XCTAssertEqual($0 as? MarketplaceCatalogError, .reservedToolID("ruler"))
        }
        XCTAssertThrowsError(try MarketplaceCatalog.decode(catalog([one, validTool(&g, id: "ruler")]), reservedToolIDs: [])) {
            XCTAssertEqual($0 as? MarketplaceCatalogError, .duplicateToolID("ruler"))
        }
    }

    /// Hidden rule: junk bytes or a damaged catalog never crash the decoder; it only throws a catalog error.
    func testDecoderNeverCrashesOnJunk() throws {
        var g0 = Gen(seed: Gen.seed)
        let good = try Array(catalog([validTool(&g0)]))
        let junk = Array("{}[]\":,0-9.eEtrufalsn \\u".utf8)
        forAll("marketplace junk JSON") { g in
            var bytes = good
            for _ in 0..<g.int(1...6) {
                switch g.int(0...2) {
                case 0: bytes[g.int(0...bytes.count - 1)] = g.pick(junk)
                case 1: bytes.remove(at: g.int(0...bytes.count - 1))
                default: bytes.insert(g.pick(junk), at: g.int(0...bytes.count))
                }
            }
            if g.int(0...9) == 0 { bytes = (0..<g.int(0...64)).map { _ in UInt8(g.int(0...255)) } }
            do { _ = try MarketplaceCatalog.decode(Data(bytes), reservedToolIDs: []) } catch is MarketplaceCatalogError {
            } catch { return "non-catalog error \(error)" }
            _ = try? MarketplaceReceipt.decode(Data(bytes))
            return nil
        }
    }

    /// Hidden rule: version compare is a total order (trailing zeros equal, "1.10" above "1.9"), so update and
    /// compatibility checks never flip-flop.
    func testVersionCompareIsTotalOrder() {
        forAll("AppVersion total order") { g in
            let a = AppVersion(version(&g))!, b = AppVersion(version(&g))!, c = AppVersion(version(&g))!
            let exactlyOne = [a < b, a == b, b < a].filter { $0 }.count == 1
            let transitive = !(a < b && b < c) || a < c
            let padded = AppVersion(a.description + ".0") == a || a.components.count == 4
            return exactlyOne && transitive && padded && (a < b) == (b > a) ? nil : "\(a) \(b) \(c)"
        }
        XCTAssertLessThan(AppVersion("1.9")!, AppVersion("1.10")!)
        XCTAssertEqual(AppVersion("2")!, AppVersion("2.0.0.0")!)
    }

    /// Every valid marketplace tool id also opens by deep link (macpowertoys://open/<id>).
    func testEveryMarketplaceIDHasARoute() {
        forAll("marketplace id opens by link") { g in
            let id = text(&g, Array("abc019"), 1) + text(&g, Self.idChars, g.int(0...63))
            guard MarketplaceCatalog.isIdentifier(id) else { return "generator made a bad id \(id)" }
            return OpenToolRoute.parse(URL(string: "macpowertoys://open/\(id)")!)?.tool == id ? nil : id
        }
    }

    /// An installed receipt round-trips through its saved JSON, and an update is offered only for a higher build.
    func testReceiptRoundTripAndUpdate() throws {
        forAll("receipt round trip", runs: 300) { g in
            guard let data = try? catalog([validTool(&g)]),
                  let manifest = try? MarketplaceCatalog.decode(data, reservedToolIDs: []).tools[0] else { return "no manifest" }
            let receipt = MarketplaceReceipt(manifest: manifest, sourceID: "samhq", sourceURL: URL(string: "https://x.dev/c.json")!,
                                             installedAt: Date(timeIntervalSince1970: Double(g.int(0...2_000_000_000))))
            guard let back = try? MarketplaceReceipt.decode(receipt.encoded()), back == receipt else { return "lost \(receipt)" }
            return receipt.updateAvailable(in: manifest) ? "same build offered as update" : nil
        }
    }
}
