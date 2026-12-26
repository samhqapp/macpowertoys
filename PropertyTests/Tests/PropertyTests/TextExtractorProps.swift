import Foundation
import XCTest
@testable import MPTLogic

/// Text on a grid: 10 pixels for each character, 20 for a line with 16 pixels of text, the first line at the top.
private func fragment(_ text: String, column: CGFloat = 0, line: CGFloat, width: CGFloat? = nil) -> TextFragment {
    TextFragment(text: text, bounds: CGRect(x: 40 + column * 10, y: 1000 - line * 20, width: width ?? CGFloat(text.count) * 10, height: 16))
}

final class TextLayoutFormatterTests: XCTestCase {
    private func format(_ fragments: [TextFragment], _ lineBreaks: TextLineBreaks) -> String {
        let text = TextLayoutFormatter.format(fragments, as: lineBreaks)
        XCTAssertEqual(TextLayoutFormatter.format(fragments.reversed(), as: lineBreaks), text, "The order Vision reports must not matter")
        return text
    }

    // MARK: Keep lines

    func testKeepLinesPutsPiecesOfOneLineTogetherAndKeepsTheirGap() {
        let lines = [fragment("Total", line: 0), fragment("42", column: 12, line: 0.15), fragment("Tax", line: 1), fragment("7", column: 12, line: 1)]
        XCTAssertEqual(format(lines, .keep), "Total       42\nTax         7")
    }

    func testKeepLinesAlwaysSeparatesPieces() {
        XCTAssertEqual(format([fragment("a", line: 0), fragment("b", column: 1, line: 0)], .keep), "a b")
    }

    func testKeepLinesKeepsIndentation() {
        let code = [fragment("func run() {", line: 0), fragment("if ready {", column: 4, line: 1), fragment("go()", column: 8, line: 2),
                    fragment("}", column: 4, line: 3), fragment("}", line: 4)]
        XCTAssertEqual(format(code, .keep), "func run() {\n    if ready {\n        go()\n    }\n}")
    }

    func testKeepLinesIgnoresTheSmallOffsetOfAProportionalFont() {
        XCTAssertEqual(format([fragment("Tall", line: 0), fragment("jet", column: 0.6, line: 1)], .keep), "Tall\njet")
    }

    func testKeepLinesKeepsAnEmptyLineBetweenParagraphs() {
        let text = [fragment("one", line: 0), fragment("two", line: 1), fragment("three", line: 2.5), fragment("four", line: 3.5)]
        XCTAssertEqual(format(text, .keep), "one\ntwo\n\nthree\nfour")
    }

    func testAParagraphStartsOnlyAboveOnePointFourLines() {
        XCTAssertEqual(format([fragment("a", line: 0), fragment("b", line: 1), fragment("c", line: 2.35)], .keep), "a\nb\nc")
        XCTAssertEqual(format([fragment("a", line: 0), fragment("b", line: 1), fragment("c", line: 2.45)], .keep), "a\nb\n\nc")
    }

    func testTwoDistantLinesAreTwoParagraphs() {
        XCTAssertEqual(format([fragment("Title", line: 0), fragment("Body", line: 4)], .keep), "Title\n\nBody")
    }

    // MARK: Join lines

    func testJoinLinesJoinsWrappedLinesAndKeepsParagraphs() {
        let text = [fragment("The quick brown fox jumps", line: 0), fragment("over the lazy dog and runs", line: 1), fragment("away.", line: 2),
                    fragment("A second paragraph follows", line: 3.8), fragment("here.", line: 4.8)]
        XCTAssertEqual(format(text, .join), "The quick brown fox jumps over the lazy dog and runs away.\n\nA second paragraph follows here.")
    }

    func testJoinLinesKeepsBulletsAndJoinsTheirWrappedLines() {
        let list = [fragment("• Milk from the shop on the", line: 0), fragment("corner", column: 2, line: 1), fragment("• Bread", line: 2),
                    fragment("1. First thing on the long", line: 3), fragment("list", column: 3, line: 4), fragment("- Last", line: 5)]
        XCTAssertEqual(format(list, .join), "• Milk from the shop on the corner\n• Bread\n1. First thing on the long list\n- Last")
    }

    func testJoinLinesKeepsALineThatEndedEarly() {
        let address = [fragment("Jane Doe", line: 0), fragment("1 Main Street, Springfield, Illinois", line: 1)]
        XCTAssertEqual(format(address, .join), "Jane Doe\n1 Main Street, Springfield, Illinois")
    }

    func testJoinLinesClosesAWordSplitAtAHyphenAndAddsNoSpaceInChinese() {
        XCTAssertEqual(format([fragment("a well-", line: 0), fragment("known", line: 1)], .join), "a well-known")
        XCTAssertEqual(format([fragment("今天天气", line: 0), fragment("很好", line: 1)], .join), "今天天气很好")
    }

    // MARK: Table

    func testTableSeparatesColumnsWithTabs() {
        let table = [fragment("Name", line: 0), fragment("City", column: 12, line: 0), fragment("Age", column: 24, line: 0),
                     fragment("Ana", line: 1), fragment("Rome", column: 12.4, line: 1), fragment("31", column: 24, line: 1),
                     fragment("Bo", line: 2), fragment("Oslo", column: 11.7, line: 2), fragment("8", column: 24, line: 2)]
        XCTAssertEqual(format(table, .table), "Name\tCity\tAge\nAna\tRome\t31\nBo\tOslo\t8")
    }

    func testTableKeepsAnEmptyCell() {
        let table = [fragment("a", line: 0), fragment("b", column: 10, line: 0), fragment("c", column: 20, line: 0),
                     fragment("d", line: 1), fragment("f", column: 20, line: 1)]
        XCTAssertEqual(format(table, .table), "a\tb\tc\nd\t\tf")
    }

    func testTableLinesUpNumbersOnTheRight() {
        let table = [fragment("Item", line: 0), fragment("Amount", column: 14, line: 0),
                     fragment("Rent", line: 1), fragment("1,250", column: 15, line: 1),
                     fragment("Tea", line: 2), fragment("4", column: 19, line: 2)]
        XCTAssertEqual(format(table, .table), "Item\tAmount\nRent\t1,250\nTea\t4")
    }

    func testTableHeadingStaysInTheFirstColumn() {
        let table = [fragment("Sales for the first quarter", line: 0), fragment("Q1", line: 1), fragment("10", column: 12, line: 1),
                     fragment("Q2", line: 2), fragment("20", column: 12, line: 2)]
        XCTAssertEqual(format(table, .table), "Sales for the first quarter\nQ1\t10\nQ2\t20")
    }

    // MARK: Every layout

    func testNoTextGivesNoText() {
        for lineBreaks in TextLineBreaks.allCases {
            XCTAssertEqual(format([], lineBreaks), "")
            XCTAssertEqual(format([fragment("", line: 0)], lineBreaks), "")
        }
    }

    func testEveryLayoutKeepsEveryWord() {
        var g = Gen(seed: Gen.seed)
        for run in 0..<300 {
            let fragments = (0..<g.int(1...14)).map { index in
                TextFragment(text: "w\(index)", bounds: CGRect(x: g.double(0...900), y: g.double(0...400), width: g.double(0...200), height: g.double(0...30)))
            }
            for lineBreaks in TextLineBreaks.allCases {
                let words = TextLayoutFormatter.format(fragments, as: lineBreaks).split(whereSeparator: \.isWhitespace).map(String.init)
                XCTAssertEqual(words.sorted(), fragments.map(\.text).sorted(), "run \(run) \(lineBreaks)")
            }
        }
    }

    func testACodeFollowsTheTextOnce() {
        let url = "https://example.com/powertoys"
        func formatted(_ text: String, _ code: String?) -> String {
            RecognizedText(fragments: text.isEmpty ? [] : [fragment(text, line: 0)], codePayload: code).formatted(.keep)
        }
        XCTAssertEqual(formatted("Scan to join", url), "Scan to join\n" + url)
        XCTAssertEqual(formatted("", url), url)
        XCTAssertEqual(formatted("Visit " + url, url), "Visit " + url)
        XCTAssertEqual(formatted("Scan to join", nil), "Scan to join")
    }

    func testRowToleranceDoesNotChainAcrossLines() {
        let top = CGRect(x: 20, y: 8, width: 5, height: 10), middle = CGRect(x: 10, y: 4, width: 5, height: 10), bottom = CGRect(x: 0, y: 0, width: 5, height: 10)
        for lines in [[top, bottom, middle], [middle, top, bottom], [bottom, middle, top]] {
            XCTAssertEqual(TextLayoutFormatter.rows(lines, bounds: { $0 }), [[middle, top], [bottom]])
        }
    }
}

final class TextHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func text(_ text: String, daysAgo: Double = 0, isPinned: Bool = false) -> TextExtraction {
        TextExtraction(text: text, createdAt: now.addingTimeInterval(-daysAgo * 86_400), isPinned: isPinned)
    }

    private func kept(_ history: [TextExtraction], days: Int = 30, maximumBytes: Int = TextHistoryRetention.maximumBytes) -> [String] {
        TextHistoryRetention.kept(history, days: days, now: now, maximumBytes: maximumBytes).map(\.text)
    }

    func testTextsOlderThanThirtyDaysGoExceptPinnedOnes() {
        let history = [text("new"), text("day 29.9", daysAgo: 29.9), text("day 30.1", daysAgo: 30.1), text("pinned", daysAgo: 400, isPinned: true)]
        XCTAssertEqual(kept(history), ["new", "day 29.9", "pinned"])
        XCTAssertEqual(kept(history, days: 7), ["new", "pinned"])
        XCTAssertEqual(kept(history, days: 90), history.map(\.text))
        XCTAssertEqual(TextHistoryRetention.defaultDays, 30)
        XCTAssertEqual(TextExtractorSettings().retentionDays, 30)
    }

    func testOverTheSizeLimitTheOldestUnpinnedTextGoesFirst() {
        let history = [text("a", daysAgo: 1), text("b", daysAgo: 2, isPinned: true), text("c", daysAgo: 3), text("d", daysAgo: 4, isPinned: true)]
        // Every record here takes 129 bytes, and the list itself 2.
        XCTAssertEqual(TextHistoryRetention.bytes(history), 2 + 4 * 129)
        XCTAssertEqual(kept(history, maximumBytes: 519), ["a", "b", "c", "d"])
        XCTAssertEqual(kept(history, maximumBytes: 518), ["a", "b", "d"], "The total must stay under the limit, not on it")
        XCTAssertEqual(kept(history, maximumBytes: 300), ["b", "d"])
        XCTAssertEqual(kept(history, maximumBytes: 200), ["b"], "With only pinned texts left, the oldest of them goes")
        XCTAssertEqual(kept(history, maximumBytes: 10), [])
    }

    func testTheSizeLimitIsOneHundredMegabytes() {
        let megabyte = String(repeating: "x", count: 1_000_000)
        let history = (0..<120).map { text(megabyte, daysAgo: Double($0) / 10) }
        let left = TextHistoryRetention.kept(history, days: 30, now: now)
        XCTAssertEqual(left.count, 99)
        XCTAssertEqual(left.map(\.id), history.prefix(99).map(\.id))
        XCTAssertLessThan(TextHistoryRetention.bytes(left), 100_000_000)
    }

    /// The limit counts `storedBytes`, so the saved file can never be larger than that count.
    func testTheCountIsNeverBelowTheSavedFile() throws {
        var g = Gen(seed: Gen.seed)
        let pieces = ["a", "\"", "\\", "/", "\n", "\t", "\u{1}", "é", "漢", "👍", " "]
        for _ in 0..<100 {
            let history = (0..<g.int(0...6)).map { _ in
                text((0..<g.int(0...40)).map { _ in g.pick(pieces) }.joined(), daysAgo: g.double(0...30), isPinned: g.bool())
            }
            let data = try JSONEncoder().encode(history)
            XCTAssertLessThanOrEqual(data.count, TextHistoryRetention.bytes(history))
            XCTAssertEqual(try JSONDecoder().decode([TextExtraction].self, from: data), history)
        }
    }

    func testUsageNamesBothLimits() {
        XCTAssertEqual(TextHistoryRetention.usage(days: 30, bytes: 1_200_000), "30 days · \((1.2).formatted()) / 100 MB")
    }

    func testAnEditUpdatesTheSize() {
        var extraction = text("a")
        extraction.text = "abc"
        XCTAssertEqual(extraction.storedBytes, 131)
    }

    func testATextSavedByAnOlderVersionIsNotPinned() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","text":"old","createdAt":700000000}]"#
        let history = try JSONDecoder().decode([TextExtraction].self, from: Data(json.utf8))
        XCTAssertEqual(history.map(\.text), ["old"])
        XCTAssertFalse(history[0].isPinned)
    }

    func testSearchNeedsEveryWordAndPutsPinnedTextsFirst() {
        let history = [text("Invoice for May"), text("Lunch"), text("invoice for Café", isPinned: true), text("Invoice, June")]
        func found(_ query: String) -> [String] { TextExtractionFilter.all.matches(history, query: query).map(\.text) }
        XCTAssertEqual(found(""), ["invoice for Café", "Invoice for May", "Lunch", "Invoice, June"])
        XCTAssertEqual(found("invoice"), ["invoice for Café", "Invoice for May", "Invoice, June"])
        XCTAssertEqual(found("may INVOICE"), ["Invoice for May"])
        XCTAssertEqual(found("cafe"), ["invoice for Café"])
        XCTAssertEqual(found("nothing"), [])
    }

    func testFilters() {
        let history = [text("plain"), text("https://example.com/a"), text("a\tb\nc\td"), text("kept", isPinned: true)]
        func found(_ filter: TextExtractionFilter) -> [String] { filter.matches(history, query: "").map(\.text) }
        XCTAssertEqual(found(.links), ["https://example.com/a"])
        XCTAssertEqual(found(.tables), ["a\tb\nc\td"])
        XCTAssertEqual(found(.pinned), ["kept"])
    }

    func testOnlyAWebAddressAloneIsALink() {
        XCTAssertEqual(text(" https://example.com \n").kind, .link)
        for other in ["See https://example.com", "file:///etc/hosts", "example.com", "javascript:alert(1)", "https://"] {
            XCTAssertNil(text(other).openableURL, other)
        }
    }
}
