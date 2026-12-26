import SamUI
import SwiftUI

/// What a history row shows, worked out off the main thread.
nonisolated struct TextExtractionItem: Identifiable, Sendable {
    let extraction: TextExtraction
    let preview: String
    let symbol: String
    let timestamp: String
    let link: URL?
    var id: UUID { extraction.id }

    init(_ extraction: TextExtraction, now: Date) {
        self.extraction = extraction
        preview = extraction.text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        link = extraction.openableURL
        symbol = switch extraction.kind {
        case .link: "link"
        case .table: "tablecells"
        case .text: "text.alignleft"
        }
        timestamp = extraction.relativeTimestamp(at: now)
    }

    static func list(_ history: [TextExtraction], filter: TextExtractionFilter = .all, query: String = "", now: Date = Date()) -> [Self] {
        filter.matches(history, query: query).map { Self($0, now: now) }
    }
}

/// Keeps `items` equal to the history, the filter and the search. The old rows stay until the new ones are ready.
private struct TextExtractionLoader: ViewModifier {
    @Binding var items: [TextExtractionItem]?
    let filter: TextExtractionFilter
    let query: String
    @State private var service = TextExtractorService.shared

    private struct Request: Equatable {
        let history: [TextExtraction]
        let filter: TextExtractionFilter
        let query: String
    }

    func body(content: Content) -> some View {
        content
            // The first frame has rows, so a panel never opens empty and then fills.
            .onAppear {
                service.removeExpired()
                if items == nil { items = TextExtractionItem.list(Array(service.history.prefix(40)), filter: filter, query: query) }
            }
            .task(id: Request(history: service.history, filter: filter, query: query)) {
                let history = service.history, filter = filter, query = query
                let work = Task.detached(priority: .userInitiated) { TextExtractionItem.list(history, filter: filter, query: query) }
                let found = await work.value
                if !Task.isCancelled { items = found }
            }
    }
}

extension View {
    func loadsTextExtractions(_ items: Binding<[TextExtractionItem]?>, filter: TextExtractionFilter = .all, query: String) -> some View {
        modifier(TextExtractionLoader(items: items, filter: filter, query: query))
    }
}

/// One line of the history. Its buttons lie over the time and the end of the text, so nothing moves on hover.
struct TextExtractionRow: View {
    let item: TextExtractionItem
    var height = SamLinearMetrics.appletRow
    var opensOnClick = false
    let open: () -> Void
    @State private var service = TextExtractorService.shared
    @State private var isHovered = false
    @State private var isCopied = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let isPinned = item.extraction.isPinned
        Button(action: opensOnClick ? open : copy) {
            HStack(spacing: SamLinearSpace.row) {
                Image(systemName: item.symbol).font(.system(size: SamLinearMetrics.control)).foregroundStyle(SamLinearColor.muted)
                    .frame(width: SamLinearMetrics.navIcon).accessibilityHidden(true)
                Text(item.preview).linearText().lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                if isPinned {
                    Image(systemName: "pin.fill").font(.system(size: SamLinearMetrics.caption)).foregroundStyle(SamLinearColor.muted)
                        .accessibilityLabel("Pinned")
                }
                Text(isCopied ? "Copied" : item.timestamp).linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted).lineLimit(1)
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .padding(.horizontal, SamLinearSpace.group)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .linearGroupRowHover()
        .overlay(alignment: .trailing) { if isHovered, !isCopied { actions(isPinned: isPinned) } }
        .onHover { isHovered = $0 }
        .help(opensOnClick ? "Open full text" : "Copy text")
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Copy text", copy)
        .accessibilityAction(named: isPinned ? "Unpin" : "Pin") { service.togglePin(item.id) }
        .accessibilityAction(named: "Delete", delete)
        .contextMenu {
            Button("Open Full Text", action: open)
            Button("Copy Text", action: copy)
            if let link = item.link { Button("Open Link") { NSWorkspace.shared.open(link) } }
            Button(isPinned ? "Unpin" : "Pin") { service.togglePin(item.id) }
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
        .task(id: isCopied) {
            guard isCopied else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private func actions(isPinned: Bool) -> some View {
        HStack(spacing: 0) {
            if opensOnClick { button("doc.on.doc", "Copy text", action: copy) }
            if let link = item.link { button("arrow.up.right.square", "Open link") { NSWorkspace.shared.open(link) } }
            button(isPinned ? "pin.slash" : "pin", isPinned ? "Unpin" : "Pin") { service.togglePin(item.id) }
            button("trash", "Delete", action: delete)
        }
        .padding(.leading, SamLinearSpace.page)
        .background {
            // The text fades out under the buttons.
            LinearGradient(stops: [.init(color: SamLinearColor.fillRowHover.opacity(0), location: 0), .init(color: SamLinearColor.fillRowHover, location: 0.25)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .padding(.trailing, SamLinearSpace.row)
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        SamLinearIconButton(systemImage: symbol, help: help, size: SamLinearMetrics.appletRowAction, action: action)
    }

    private func copy() {
        service.copy(item.extraction)
        isCopied = true
    }

    private func delete() { service.remove(item.id, undoManager: undoManager) }
}

/// "Deleted · Undo" for the few seconds after a delete. It takes the place of a caption, so no row moves.
struct TextExtractionUndo: View {
    @State private var service = TextExtractorService.shared

    var body: some View {
        HStack(spacing: SamLinearSpace.small) {
            Text("Deleted").linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted)
            Button("Undo") { service.undoRemove() }.buttonStyle(SamLinearButtonStyle(.inline)).focusEffectDisabled()
                .accessibilityIdentifier("text-extractor.undo-delete")
        }
    }
}

/// How much of the time and size limits the history uses.
struct TextHistoryMeter: View {
    var width: CGFloat = 72
    @State private var service = TextExtractorService.shared

    var body: some View {
        HStack(spacing: SamLinearSpace.group) {
            SamLinearUsageBar(Double(service.historyBytes) / Double(TextHistoryRetention.maximumBytes), color: SamLinearColor.secondary)
                .frame(width: width)
            Text(TextHistoryRetention.usage(days: service.settings.retentionDays, bytes: service.historyBytes))
                .linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted).fixedSize()
        }
        .help("Texts older than \(service.settings.retentionDays) days are deleted, except pinned ones. At 100 MB the oldest go first.")
        .accessibilityElement(children: .combine)
    }
}

/// The first lines of a text. A table keeps its columns.
struct TextPreview: View {
    let text: String
    var lines = 5
    var size = SamLinearMetrics.control

    var body: some View {
        if text.contains("\t") {
            let rows = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(lines).map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
            Grid(alignment: .leading, horizontalSpacing: SamLinearSpace.page, verticalSpacing: SamLinearSpace.hair) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { Text(rows[row][$0]).linearText(size).lineLimit(1) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(text.prefix(1500)).linearText(size).lineLimit(lines).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TextExtractorBlockedBanner: View {
    let message: String
    var body: some View {
        SamLinearBanner(.warning, title: "Screen capture is blocked", message: message) {
            Button("Fix") { PermissionCenter.shared.fixScreenRecording() }.buttonStyle(SamLinearButtonStyle(.pushProminent))
        }
    }
}

enum TextLanguageChoice {
    /// "Automatic", one language's name, or "English + 1".
    static func title(_ codes: [String], automatic: String = "Automatic") -> String {
        guard let first = codes.first else { return automatic }
        let name = Locale.current.localizedString(forIdentifier: first) ?? first
        return codes.count == 1 ? name : "\(name) + \(codes.count - 1)"
    }
}

/// The searchable list of languages. Several can be on; Automatic turns the others off.
struct TextLanguageList: View {
    var focusTrigger = 0
    var height: CGFloat = 144
    @State private var service = TextExtractorService.shared
    @State private var languages: [TextLanguage] = []
    @State private var query = ""

    var body: some View {
        let word = query.trimmingCharacters(in: .whitespaces)
        let found = word.isEmpty ? languages : languages.filter { $0.name.localizedStandardContains(word) || $0.code.localizedStandardContains(word) }
        let showsAutomatic = word.isEmpty || "Automatic".localizedStandardContains(word)
        let isFast = service.settings.speed == .fast
        VStack(spacing: SamLinearSpace.tight) {
            SamLinearSearchField("Search languages", text: $query, accessibilityIdentifier: "text-extractor.language-search",
                                 focusTrigger: focusTrigger, style: .applet)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if showsAutomatic {
                        row("Automatic", note: isFast ? "Always uses Accurate" : nil, isOn: service.settings.preferredLanguages.isEmpty) {
                            service.settings.preferredLanguages = []
                        }
                    }
                    ForEach(found) { language in
                        let isReadable = !isFast || language.worksInFast
                        row(language.name, note: isReadable ? nil : "Only with Accurate", isOn: service.settings.preferredLanguages.contains(language.code)) {
                            toggle(language.code)
                        }
                        .disabled(!isReadable)
                    }
                    if found.isEmpty, !showsAutomatic {
                        Text("No language found.").linearText(SamLinearMetrics.control, color: SamLinearColor.muted)
                            .padding(.vertical, SamLinearSpace.page)
                    }
                }
            }
            .samScrollIndicators()
            .frame(height: height)
        }
        .padding(SamLinearSpace.tight)
        .task { languages = await Task.detached(priority: .userInitiated) { TextExtractorService.languages }.value }
    }

    private func row(_ name: String, note: String?, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: SamLinearSpace.row) {
                Text(name).linearText()
                Spacer(minLength: 0)
                if let note { Text(note).linearText(SamLinearMetrics.caption, color: SamLinearColor.muted) }
                Image(systemName: "checkmark").font(.system(size: SamLinearMetrics.caption, weight: .semibold))
                    .foregroundStyle(SamLinearColor.ink).opacity(isOn ? 1 : 0).accessibilityHidden(true)
            }
            .lineLimit(1)
            .padding(.horizontal, SamLinearSpace.row).frame(height: SamLinearMetrics.navRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(SamLinearButtonStyle()).focusEffectDisabled()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ code: String) {
        // Older versions took any typed code, so ones that no list entry can turn off are dropped here.
        var codes = service.settings.preferredLanguages.filter { saved in languages.contains { $0.code == saved } }
        if let index = codes.firstIndex(of: code) { codes.remove(at: index) } else { codes.append(code) }
        service.settings.preferredLanguages = codes
    }
}

/// The whole text of one extraction, ready to change and copy.
struct TextExtractionSheet: View {
    let extraction: TextExtraction
    @State private var text: String
    @State private var service = TextExtractorService.shared
    @Environment(\.dismiss) private var dismiss

    init(extraction: TextExtraction) {
        self.extraction = extraction
        _text = State(initialValue: extraction.text)
    }

    var body: some View {
        let isChanged = text != extraction.text
        SamSheet("Extracted Text", close: { dismiss() }) {
            TextEditor(text: $text).font(.system(size: SamLinearMetrics.body)).scrollContentBackground(.hidden).focusEffectDisabled()
                .frame(height: SamWindowCanvas.textExtractor.size.height)
                .accessibilityLabel("Extracted text")
        } footer: {
            Button(isChanged ? "Save and Copy" : "Copy") {
                if isChanged { service.edit(extraction.id, text: text) } else { service.copy(extraction) }
                dismiss()
            }
            .buttonStyle(SamLinearButtonStyle(.pushProminent))
        }
        .onExitCommand { dismiss() }
    }
}
