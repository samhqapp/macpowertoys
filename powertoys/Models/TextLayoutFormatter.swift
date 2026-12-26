import CoreGraphics
import Foundation

nonisolated enum TextLineBreaks: String, CaseIterable, Codable, Identifiable, Sendable {
    case keep, join, table
    var id: String { rawValue }
    var title: String {
        switch self {
        case .keep: "Keep lines"
        case .join: "Join lines"
        case .table: "Table"
        }
    }
    /// For a segmented control beside a "Line breaks" label.
    var shortTitle: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .keep: "text.alignleft"
        case .join: "text.justify"
        case .table: "tablecells"
        }
    }
    var next: Self { self == .keep ? .join : self == .join ? .table : .keep }
}

/// One recognized piece of text and its place in the image, in pixels with the origin at the bottom left.
nonisolated struct TextFragment: Equatable, Sendable {
    let text: String
    let bounds: CGRect
}

/// What one recognition found, kept so the same capture can be formatted again in another way.
nonisolated struct RecognizedText: Equatable, Sendable {
    var fragments: [TextFragment]
    var codePayload: String?

    func formatted(_ lineBreaks: TextLineBreaks) -> String {
        let text = TextLayoutFormatter.format(fragments, as: lineBreaks)
        guard let codePayload, !codePayload.isEmpty, !text.contains(codePayload) else { return text }
        return text.isEmpty ? codePayload : text + "\n" + codePayload
    }
}

nonisolated enum TextLayoutFormatter {
    static func format(_ fragments: [TextFragment], as lineBreaks: TextLineBreaks) -> String {
        let page = Page(fragments.filter { !$0.text.isEmpty })
        guard !page.rows.isEmpty else { return "" }
        return switch lineBreaks {
        case .keep: keepLines(page)
        case .join: joinLines(page)
        case .table: table(page)
        }
    }

    /// Rows from top to bottom, each from left to right. Each row is anchored to its highest fragment, because a
    /// pairwise vertical tolerance is not transitive.
    static func rows<Fragment>(_ fragments: [Fragment], bounds: (Fragment) -> CGRect) -> [[Fragment]] {
        var rows: [[Fragment]] = []
        var anchor = CGRect.null
        for fragment in fragments.sorted(by: { bounds($0).midY > bounds($1).midY }) {
            let next = bounds(fragment)
            if !rows.isEmpty, anchor.midY - next.midY < min(anchor.height, next.height) / 2 {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
                anchor = next
            }
        }
        return rows.map { $0.sorted { bounds($0).minX < bounds($1).minX } }
    }

    private struct Row {
        let fragments: [TextFragment]
        let bounds: CGRect
        var startsParagraph = false
    }

    private struct Page {
        var rows: [Row]
        let characterWidth: CGFloat
        let left: CGFloat

        init(_ fragments: [TextFragment]) {
            rows = TextLayoutFormatter.rows(fragments, bounds: \.bounds).map { row in
                Row(fragments: row, bounds: row.reduce(CGRect.null) { $0.union($1.bounds) })
            }
            characterWidth = max(Self.median(fragments.map { $0.bounds.width / CGFloat($0.text.count) }), .ulpOfOne)
            left = rows.map(\.bounds.minX).min() ?? 0
            let steps = zip(rows, rows.dropFirst()).map { $0.bounds.midY - $1.bounds.midY }
            // Two lines have only one step between them, so the text height limits how large a normal step can be.
            let lineHeight = min(Self.median(steps), 1.8 * Self.median(rows.map(\.bounds.height)))
            for (index, step) in steps.enumerated() where step > 1.4 * lineHeight { rows[index + 1].startsParagraph = true }
        }

        private static func median(_ values: [CGFloat]) -> CGFloat {
            values.isEmpty ? 0 : values.sorted()[(values.count - 1) / 2]
        }

        func indentation(of row: Row) -> String {
            let columns = Int(((row.bounds.minX - left) / characterWidth).rounded())
            // One character is the noise of a proportional font.
            return columns < 2 ? "" : String(repeating: " ", count: columns)
        }
    }

    private static func keepLines(_ page: Page) -> String {
        page.rows.enumerated().map { index, row in
            var line = page.indentation(of: row)
            var end = row.bounds.minX
            for (position, fragment) in row.fragments.enumerated() {
                if position > 0 {
                    let gap = Int(((fragment.bounds.minX - end) / page.characterWidth).rounded())
                    line += String(repeating: " ", count: max(1, gap))
                }
                line += fragment.text
                end = fragment.bounds.maxX
            }
            return (index == 0 ? "" : row.startsParagraph ? "\n\n" : "\n") + line
        }.joined()
    }

    private static func joinLines(_ page: Page) -> String {
        var result = ""
        var previous: Row?
        // Each paragraph wraps at its own widest line.
        var paragraphRight: [CGFloat] = []
        for row in page.rows {
            if row.startsParagraph || paragraphRight.isEmpty { paragraphRight.append(row.bounds.maxX) }
            else { paragraphRight[paragraphRight.count - 1] = max(paragraphRight[paragraphRight.count - 1], row.bounds.maxX) }
        }
        var paragraph = 0
        for row in page.rows {
            let text = row.fragments.map(\.text).joined(separator: " ")
            let isBullet = text.firstMatch(of: /^\s*(?:[•◦▪‣●○·*–-]|\d{1,3}[.)]|[A-Za-z][.)])\s+\S/) != nil
            defer { previous = row }
            guard let previous else { result = (isBullet ? page.indentation(of: row) : "") + text; continue }
            if row.startsParagraph {
                paragraph += 1
                result += "\n\n" + (isBullet ? page.indentation(of: row) : "") + text
            } else if isBullet {
                result += "\n" + page.indentation(of: row) + text
            } else if endsEarly(previous, before: text, right: paragraphRight[paragraph], page: page) {
                result += "\n" + text
            } else {
                result += separator(between: result, and: text) + text
            }
        }
        return result
    }

    /// A line much shorter than its paragraph, with room for the next word, was ended on purpose.
    private static func endsEarly(_ row: Row, before next: String, right: CGFloat, page: Page) -> Bool {
        let free = right - row.bounds.maxX
        let word = CGFloat(next.prefix { !$0.isWhitespace }.count + 1) * page.characterWidth
        return free > word && free > 0.35 * (right - page.left)
    }

    private static func separator(between first: String, and second: String) -> String {
        guard let end = first.last, let start = second.first else { return "" }
        // A word that wrapped at its hyphen, and scripts written without spaces.
        if end == "-", first.dropLast().last?.isLetter == true, start.isLetter { return "" }
        return isIdeographic(end) && isIdeographic(start) ? "" : " "
    }

    private static func isIdeographic(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x3000...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
            || (0xFF00...0xFFEF).contains($0.value) } ?? false
    }

    private struct Column {
        var left: CGFloat
        var right: CGFloat
        var cells: [Int: String]
    }

    private static func table(_ page: Page) -> String {
        var columns: [Column] = []
        func place(_ fragment: TextFragment, row: Int) {
            let bounds = fragment.bounds
            let free = columns.indices.filter { columns[$0].cells[row] == nil }
            let nearest = free.min { abs(columns[$0].left - bounds.minX) < abs(columns[$1].left - bounds.minX) }
            // Left edges line up in most columns. Numbers line up on the right, so there the cells overlap instead.
            let aligned = nearest.flatMap { abs(columns[$0].left - bounds.minX) <= 1.5 * page.characterWidth ? $0 : nil }
            let match = aligned ?? free.first {
                let overlap = min(columns[$0].right, bounds.maxX) - max(columns[$0].left, bounds.minX)
                return overlap >= 0.5 * min(columns[$0].right - columns[$0].left, bounds.width)
            }
            let text = fragment.text.replacing("\t", with: " ")
            if let match {
                columns[match].cells[row] = text
                columns[match].left = min(columns[match].left, bounds.minX)
                columns[match].right = max(columns[match].right, bounds.maxX)
            } else {
                columns.append(Column(left: bounds.minX, right: bounds.maxX, cells: [row: text]))
            }
        }
        // A heading or a note above the table spans several columns, so rows with more cells set the columns first.
        let rows = page.rows.indices.sorted { a, b in
            let first = page.rows[a].fragments.count, second = page.rows[b].fragments.count
            return first == second ? a < b : first > second
        }
        for row in rows { page.rows[row].fragments.forEach { place($0, row: row) } }
        columns.sort { $0.left < $1.left }
        return page.rows.indices.map { row in
            var cells = columns.map { $0.cells[row] ?? "" }
            while cells.last?.isEmpty == true { cells.removeLast() }
            return cells.joined(separator: "\t")
        }.joined(separator: "\n")
    }
}
