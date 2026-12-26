import SamUI
import SwiftUI

private enum TextExtractorPageMetrics {
    static let gap = SamLinearSpace.row
    static let padding = SamLinearSpace.group
    static let controlTile: CGFloat = 78
    static let switchTile: CGFloat = 72
    static let hero = 3 * controlTile + 2 * gap
    static let heroLines = 9
    static let controls: CGFloat = 270
    /// Half a row shows that the list goes on, and Advanced still shows below it in the default window.
    static let visibleRows: CGFloat = 5.5
    static let footer: CGFloat = 32
    static let search: CGFloat = 220
}

/// The large button at the top of the page: it starts a capture, and shows the shortcut that does the same.
struct TextExtractorLaunchTile: View {
    @State private var service = TextExtractorService.shared
    @State private var shortcuts = GlobalShortcutManager.shared
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SamLinearEditorialMetrics.launchTileRadius)
        let shortcut = MainLaunchTile.activeShortcut(for: "text-extractor", in: shortcuts)
        Button { service.begin() } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Extract Text").linearText(weight: .semibold, color: SamLinearColor.softKeyInk)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.system(size: SamLinearMetrics.caption, weight: .bold))
                        .foregroundStyle(SamLinearColor.softKeyInk).accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                if let shortcut { SamLinearKeyCombo(shortcut) }
                else { Text("Drag a box on the screen").linearText(SamLinearMetrics.caption, color: SamLinearColor.muted) }
            }
            .padding(SamLinearEditorialMetrics.launchTilePadding)
            .frame(width: SamLinearEditorialMetrics.launchTile.width, height: SamLinearEditorialMetrics.launchTile.height)
            .background { SamRaisedKey(shape: shape).overlay { shape.fill(isHovered && isEnabled ? SamLinearColor.hover : .clear) } }
            .opacity(isEnabled ? 1 : SamMetrics.disabledOpacity)
            .contentShape(shape)
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .samHover($isHovered)
        .help("Select text anywhere on screen")
        .accessibilityLabel("Extract Text")
        .accessibilityHint(shortcut.map { "Shortcut \($0)" } ?? "")
        .accessibilityIdentifier("text-extractor.extract")
    }
}

struct TextExtractorSettingsView: View {
    private typealias M = TextExtractorPageMetrics
    @Environment(\.undoManager) private var undoManager
    @State private var service = TextExtractorService.shared
    @State private var shortcuts = GlobalShortcutManager.shared
    @State private var items: [TextExtractionItem]?
    @State private var query = ""
    @State private var filter = TextExtractionFilter.all
    @State private var isPickingLanguage = false
    @State private var isConfirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
            statusBanner
            VStack(spacing: M.gap) {
                HStack(alignment: .top, spacing: M.gap) {
                    hero
                    VStack(spacing: M.gap) {
                        languageTile
                        lineBreaksTile
                        qualityTile
                    }
                    .frame(width: M.controls)
                }
                switches
            }
            ShortcutPermissionNotice(action: .textExtractor).padding(.horizontal, M.padding)
            history
            advanced
        }
        // A group gives way to a smaller proposal, and the page proposes the window height, so the tiles would clip.
        .fixedSize(horizontal: false, vertical: true)
        .loadsTextExtractions($items, filter: filter, query: query)
        .sheet(item: $service.openedText) { TextExtractionSheet(extraction: $0) }
        .confirmationDialog("Clear text extraction history?", isPresented: $isConfirmingClear) {
            Button("Clear History", role: .destructive) { service.clearHistory(undoManager: undoManager) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every saved text extraction.")
        }
        .onDisappear { service.dismissFailure() }
    }

    @ViewBuilder private var statusBanner: some View {
        switch service.state {
        case .permissionDenied(let message): TextExtractorBlockedBanner(message: message)
        case .failed(let message): SamLinearBanner(.error, title: message)
        default: EmptyView()
        }
    }

    // MARK: Tiles

    private var hero: some View {
        let text = service.lastText
        return SamLinearAppletGroup {
            VStack(alignment: .leading, spacing: M.gap) {
                HStack(spacing: SamLinearSpace.row) {
                    caption("Last text", systemImage: "text.alignleft")
                    Spacer(minLength: 0)
                    Text(service.state == .recognizing ? "Reading text…" : text?.relativeTimestamp() ?? "")
                        .linearText(SamLinearMetrics.control, color: SamLinearColor.muted)
                }
                Group {
                    if let text { TextPreview(text: text.text, lines: M.heroLines, size: SamLinearMetrics.body).textSelection(.enabled) }
                    else { Text("Text that you extract shows here.").linearText(color: SamLinearColor.muted) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                HStack(spacing: SamLinearSpace.row) {
                    Button { if let text { service.copy(text) } } label: {
                        HStack(spacing: SamLinearSpace.small) {
                            Image(systemName: "doc.on.doc").imageScale(.small)
                            Text("Copy")
                        }
                        .fixedSize()
                    }
                        .buttonStyle(SamLinearButtonStyle(.filled)).disabled(text == nil)
                        .accessibilityIdentifier("text-extractor.copy-last")
                    Button { service.extractFromClipboard() } label: { Label("From Clipboard", systemImage: "doc.on.clipboard") }
                        .buttonStyle(SamLinearButtonStyle(.raised)).disabled(isExtracting)
                        .help("Read the image or PDF on the clipboard")
                        .accessibilityIdentifier("text-extractor.from-clipboard")
                    Spacer(minLength: 0)
                    if let text {
                        HStack(spacing: 0) {
                            if let link = text.openableURL {
                                SamLinearIconButton(systemImage: "arrow.up.right.square", help: "Open link") { NSWorkspace.shared.open(link) }
                            }
                            SamLinearIconButton(systemImage: text.isPinned ? "pin.fill" : "pin", help: text.isPinned ? "Unpin" : "Pin") { service.togglePin(text.id) }
                            SamLinearIconButton(systemImage: "square.and.pencil", help: "Edit") { service.openedText = text }
                        }
                    }
                }
            }
            .padding(M.padding)
            .frame(height: M.hero)
        }
        .frame(maxWidth: .infinity)
    }

    private var languageTile: some View {
        controlTile("Language", systemImage: "globe") {
            Button { isPickingLanguage = true } label: {
                HStack(spacing: SamLinearSpace.small) {
                    Text(TextLanguageChoice.title(service.settings.preferredLanguages)).linearText().lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: SamLinearMetrics.caption, weight: .medium)).foregroundStyle(SamLinearColor.muted)
                }
                .frame(maxWidth: .infinity).frame(height: SamLinearControlLook.raisedKeys.height)
                .background { SamRaisedKey(shape: RoundedRectangle(cornerRadius: SamLinearControlLook.raisedKeys.radius), button: true) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .accessibilityLabel("Language").accessibilityValue(TextLanguageChoice.title(service.settings.preferredLanguages))
            .accessibilityIdentifier("text-extractor.language")
            .samPopover(isPresented: $isPickingLanguage) {
                TextLanguageList(focusTrigger: 1, height: 220).frame(width: 260).environment(\.samLinearControlLook, .raisedKeys)
            }
        }
    }

    private var lineBreaksTile: some View {
        controlTile("Line breaks", systemImage: "return") {
            SamLinearSegmented(choices: TextLineBreaks.allCases.map { ($0, $0.shortTitle) }, selection: $service.settings.lineBreaks,
                               accessibilityLabel: "Line breaks", width: M.controls - 2 * M.padding)
                .help("Keep the lines as they are, join wrapped lines, or keep table columns apart with tabs")
        }
    }

    private var qualityTile: some View {
        controlTile("Recognition quality", systemImage: "gauge.with.dots.needle.33percent") {
            SamLinearSegmented(choices: TextRecognitionSpeed.allCases.map { ($0, $0.title) }, selection: $service.settings.speed,
                               accessibilityLabel: "Recognition quality", width: M.controls - 2 * M.padding)
                .help("Fast needs a chosen language. With Automatic, Accurate runs.")
        }
    }

    private var switches: some View {
        HStack(spacing: M.gap) {
            switchTile("Correction", label: "Use language correction", systemImage: "textformat.abc", isOn: $service.settings.languageCorrection)
            switchTile("QR codes", label: "Read QR codes and barcodes", systemImage: "qrcode", isOn: $service.settings.detectCodes)
            switchTile("Shortcut", label: "Enable Extract Text shortcut", systemImage: "keyboard", isOn: Binding(
                get: { shortcuts.isEnabled(.textExtractor) }, set: { shortcuts.setEnabled($0, for: .textExtractor) }))
            switchTile("History", label: "Keep history", systemImage: "clock", isOn: $service.settings.keepHistory)
        }
    }

    private func caption(_ title: String, systemImage: String) -> some View {
        HStack(spacing: SamLinearSpace.row) {
            Image(systemName: systemImage).font(.system(size: SamLinearMetrics.control)).foregroundStyle(SamLinearColor.muted).accessibilityHidden(true)
            Text(title).linearText(color: SamLinearColor.secondary)
        }
    }

    private func controlTile(_ title: String, systemImage: String, @ViewBuilder control: () -> some View) -> some View {
        let control = control()
        return SamLinearAppletGroup {
            VStack(alignment: .leading, spacing: 0) {
                caption(title, systemImage: systemImage)
                Spacer(minLength: 0)
                control.frame(maxWidth: .infinity)
            }
            .padding(M.padding)
            .frame(height: M.controlTile)
        }
        .frame(maxWidth: .infinity)
    }

    private func switchTile(_ title: String, label: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        SamLinearAppletGroup {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: systemImage).font(.system(size: SamLinearMetrics.control)).foregroundStyle(SamLinearColor.muted).accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Toggle(label, isOn: isOn).toggleStyle(SamLinearSwitchStyle()).labelsHidden()
                }
                Spacer(minLength: 0)
                Text(title).linearText().accessibilityHidden(true)
            }
            .padding(M.padding)
            .frame(height: M.switchTile)
        }
        .help(label)
    }

    // MARK: History

    private var history: some View {
        VStack(alignment: .leading, spacing: SamLinearSpace.row) {
            HStack(spacing: SamLinearSpace.group) {
                Text("History").linearText(SamLinearMetrics.control, weight: .semibold, color: SamLinearColor.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                SamLinearSegmented(choices: TextExtractionFilter.allCases.map { ($0, $0.title) }, selection: $filter,
                                   accessibilityLabel: "Show", sizing: .fitted)
                SamLinearSearchField("Search", text: $query, accessibilityIdentifier: "text-extractor.search", style: .applet).frame(width: M.search)
            }
            .padding(.leading, M.padding)
            SamLinearAppletGroup {
                VStack(spacing: 0) {
                    historyRows.frame(height: rowsHeight)
                    SamLinearColor.lineSoft.frame(height: 1)
                    HStack {
                        if service.removed != nil { TextExtractionUndo() }
                        else {
                            Text(service.history.count == 1 ? "1 text" : "\(service.history.count) texts")
                                .linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted)
                        }
                        Spacer(minLength: 0)
                        TextHistoryMeter()
                    }
                    .padding(.horizontal, M.padding).frame(height: M.footer)
                }
            }
        }
    }

    /// Follows the saved texts and never the search, so typing moves nothing.
    private var rowsHeight: CGFloat {
        let rows = min(max(CGFloat(service.history.count), 4), M.visibleRows)
        return rows * SamLinearMetrics.appletRow + 2 * SamLinearSpace.tight
    }

    @ViewBuilder private var historyRows: some View {
        if let items, !items.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in TextExtractionRow(item: item, opensOnClick: true) { service.openedText = item.extraction } }
                }
                .padding(.vertical, SamLinearSpace.tight)
            }
            .samScrollIndicators()
        } else if service.history.isEmpty {
            SamLinearEmptyState("No texts", systemImage: "text.viewfinder", message: "Click Extract Text, then drag a box around text on the screen.")
        } else if items != nil {
            SamLinearEmptyState("No matches", systemImage: "magnifyingglass", message: "Try another word or filter.")
        }
    }

    // MARK: Advanced

    private var advanced: some View {
        AdvancedSettings {
            SamLinearAppletGroup {
                SamLinearAppletRow("Keyboard shortcut", detail: "Works in every app.", systemImage: "keyboard") {
                    ShortcutRecorderField(action: .textExtractor).disabled(!shortcuts.isEnabled(.textExtractor))
                }
                if !Companion.isActive { MainMenuBarPlacement(tool: .textExtractor) }
                SamLinearAppletRow("Keep texts for", detail: "Older texts are deleted, except pinned ones. At 100 MB the oldest go first.",
                                   systemImage: "clock.arrow.circlepath") {
                    SamLinearSegmented(choices: TextHistoryRetention.dayChoices.map { ($0, "\($0) days") }, selection: $service.settings.retentionDays,
                                       accessibilityLabel: "Keep texts for", sizing: .fitted)
                }
            }
            Button("Clear History", role: .destructive) { isConfirmingClear = true }
                .buttonStyle(SamLinearButtonStyle(.resetBlock))
                .disabled(service.history.isEmpty).help("Removes saved extracted text.")
                .accessibilityIdentifier("text-extractor.clear-history")
        }
    }

    private var isExtracting: Bool { service.state == .selecting || service.state == .recognizing }
}
