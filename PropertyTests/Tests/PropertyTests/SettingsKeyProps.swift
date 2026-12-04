import Foundation
import XCTest

final class SettingsKeyProps: XCTestCase {
    enum Kind: String { case number, string, array, data, dictionary }

    /// The type a settings read or @AppStorage declaration on one line gives its key, or nil when the scan cannot tell.
    static func uses(in line: String) throws -> [(key: String, kind: Kind)] {
        var found: [(String, Kind)] = []
        let reads: [String: Kind] = ["bool": .number, "integer": .number, "double": .number, "float": .number,
                                     "string": .string, "stringArray": .array, "array": .array, "data": .data,
                                     "dictionary": .dictionary]
        for match in line.matches(of: try Regex(#"\.(bool|integer|double|float|string|stringArray|array|data|dictionary)\(forKey: "([^"]+)"\)"#)) {
            if let method = match.output[1].substring, let key = match.output[2].substring, let kind = reads[String(method)] {
                found.append((String(key), kind))
            }
        }
        let storage = try Regex(#"@AppStorage\("([^"]+)"[^)]*\)\s*(?:private\s+|static\s+)*var\s+\w+\s*(?::\s*(\w+))?\s*(?:=\s*(\S+))?"#)
        for match in line.matches(of: storage) {
            guard let key = match.output[1].substring else { continue }
            let type = match.output[2].substring.map(String.init)
            let value = match.output[3].substring.map(String.init) ?? ""
            let kind: Kind? = switch type {
            case "Bool", "Int", "Double", "CGFloat": .number
            case "String": .string
            case "Data": .data
            case nil where value == "true" || value == "false" || Double(value) != nil: .number
            case nil where value.hasPrefix("\""): .string
            default: nil
            }
            if let kind { found.append((String(key), kind)) }
        }
        return found
    }

    /// Hidden rule from the settings entries in main-shell.md: a settings key is read and declared with one type only.
    /// A Bool read of a key that @AppStorage keeps as a String silently gives false and loses the setting.
    func testEverySettingsKeyHasOneType() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../powertoys")
            .standardizedFileURL
        var kinds: [String: [Kind: String]] = [:]
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var scanned = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains("forKey: \"") || line.contains("@AppStorage(\"") {
                for use in try Self.uses(in: String(line)) {
                    scanned += 1
                    kinds[use.key, default: [:]][use.kind] = kinds[use.key]?[use.kind] ?? "\(file.lastPathComponent):\(number + 1)"
                }
            }
        }
        XCTAssertGreaterThan(scanned, 60, "the scan found too few settings; the patterns no longer match the code")
        for (key, uses) in kinds where uses.count > 1 {
            XCTFail("Settings key \(key) is used as \(uses.map { "\($0.key) at \($0.value)" }.sorted()). Use one type for it.")
        }
    }

    /// The scan itself: one failing case (Bool read of a String key) and one passing case.
    func testScanCatchesATypeClash() throws {
        let clash = try Self.uses(in: #"@AppStorage("a.key") private var x = "on""#) + Self.uses(in: #"d.bool(forKey: "a.key")"#)
        XCTAssertEqual(Set(clash.map(\.kind)), [.string, .number])
        let same = try Self.uses(in: #"@AppStorage("b.key") var y: Bool = false"#) + Self.uses(in: #"d.bool(forKey: "b.key")"#)
        XCTAssertEqual(Set(same.map(\.kind)), [.number])
    }
}
