import Foundation

enum TextRecognitionSpeed: String, CaseIterable, Codable, Identifiable, Sendable {
    case accurate
    case fast
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String { self == .accurate ? "gauge.with.dots.needle.67percent" : "bolt" }
}

struct TextExtractorSettings: Codable, Equatable, Sendable {
    var speed: TextRecognitionSpeed = .accurate
    var languageCorrection = true
    var preferredLanguages: [String] = []
    var detectCodes = true
    var keepHistory = true
    var lineBreaks: TextLineBreaks = .keep
    var retentionDays = TextHistoryRetention.defaultDays

    init(
        speed: TextRecognitionSpeed = .accurate,
        languageCorrection: Bool = true,
        preferredLanguages: [String] = [],
        detectCodes: Bool = true
    ) {
        self.speed = speed
        self.languageCorrection = languageCorrection
        self.preferredLanguages = preferredLanguages
        self.detectCodes = detectCodes
    }

    private enum CodingKeys: String, CodingKey {
        case speed, languageCorrection, preferredLanguages, detectCodes, keepHistory, lineBreaks, retentionDays
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        speed = try values.decodeIfPresent(TextRecognitionSpeed.self, forKey: .speed) ?? .accurate
        languageCorrection = try values.decodeIfPresent(Bool.self, forKey: .languageCorrection) ?? true
        preferredLanguages = try values.decodeIfPresent([String].self, forKey: .preferredLanguages) ?? []
        detectCodes = try values.decodeIfPresent(Bool.self, forKey: .detectCodes) ?? true
        keepHistory = try values.decodeIfPresent(Bool.self, forKey: .keepHistory) ?? true
        lineBreaks = try values.decodeIfPresent(TextLineBreaks.self, forKey: .lineBreaks) ?? .keep
        retentionDays = try values.decodeIfPresent(Int.self, forKey: .retentionDays) ?? TextHistoryRetention.defaultDays
    }
}

nonisolated enum TextExtractionKind: Sendable { case text, link, table }

nonisolated struct TextExtraction: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var text: String { didSet { storedBytes = Self.storedBytes(text) } }
    let createdAt: Date
    var isPinned: Bool
    /// The most room this record takes in the saved file.
    private(set) var storedBytes: Int

    init(id: UUID = UUID(), text: String, createdAt: Date = Date(), isPinned: Bool = false) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.isPinned = isPinned
        storedBytes = Self.storedBytes(text)
    }

    private enum CodingKeys: String, CodingKey { case id, text, createdAt, isPinned }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id), text: try values.decode(String.self, forKey: .text),
                  createdAt: try values.decode(Date.self, forKey: .createdAt),
                  isPinned: try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false)
    }

    /// JSON escapes control characters, quotes and slashes, so those count for more than one byte.
    private static func storedBytes(_ text: String) -> Int {
        text.utf8.reduce(128) { $0 + ($1 < 0x20 ? 6 : $1 == 0x22 || $1 == 0x5C || $1 == 0x2F ? 2 : 1) }
    }

    var kind: TextExtractionKind { openableURL != nil ? .link : text.contains("\t") ? .table : .text }

    var openableURL: URL? {
        // Every row asks, and only a short text without spaces can be a link.
        guard text.utf8.count < 4096,
              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil
        else { return nil }
        return url
    }

    func relativeTimestamp(at now: Date = Date()) -> String {
        guard abs(createdAt.timeIntervalSince(now)) >= 60 else { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .numeric
        return formatter.localizedString(for: createdAt, relativeTo: now)
    }
}

nonisolated enum TextHistoryRetention {
    static let defaultDays = 30
    static let dayChoices = [7, 30, 90]
    static let maximumBytes = 100_000_000

    static func bytes(_ history: [TextExtraction]) -> Int { history.reduce(2) { $0 + $1.storedBytes } }

    /// Texts older than `days` go, except pinned ones. If the rest still reaches `maximumBytes`, the oldest text
    /// that is not pinned goes first, and pinned texts go, oldest first, only when no other text is left.
    static func kept(_ history: [TextExtraction], days: Int, now: Date = Date(), maximumBytes: Int = maximumBytes) -> [TextExtraction] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let recent = history.filter { $0.isPinned || $0.createdAt >= cutoff }
        var total = bytes(recent)
        guard total >= maximumBytes else { return recent }
        // The history is newest first, so equal dates break the tie by position.
        let evictionOrder = recent.indices.sorted {
            let a = recent[$0], b = recent[$1]
            if a.isPinned != b.isPinned { return !a.isPinned }
            return a.createdAt == b.createdAt ? $0 > $1 : a.createdAt < b.createdAt
        }
        var evicted = Set<Int>()
        for index in evictionOrder where total >= maximumBytes {
            evicted.insert(index)
            total -= recent[index].storedBytes
        }
        return recent.indices.filter { !evicted.contains($0) }.map { recent[$0] }
    }

    static func usage(days: Int, bytes: Int) -> String {
        let used = (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1)))
        return "\(days) days · \(used) / \(maximumBytes / 1_000_000) MB"
    }
}

nonisolated enum TextExtractionFilter: String, CaseIterable, Identifiable, Sendable {
    case all, pinned, links, tables
    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// The texts with every word of `query`, pinned ones first.
    func matches(_ history: [TextExtraction], query: String) -> [TextExtraction] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let found = history.filter { extraction in
            let isListed = switch self {
            case .all: true
            case .pinned: extraction.isPinned
            case .links: extraction.kind == .link
            case .tables: extraction.kind == .table
            }
            return isListed && words.allSatisfy { extraction.text.localizedStandardContains($0) }
        }
        return found.filter(\.isPinned) + found.filter { !$0.isPinned }
    }
}

enum TextExtractorState: Equatable {
    case idle
    case selecting
    case recognizing
    case copied(String)
    case permissionDenied(String)
    case failed(String)
}
