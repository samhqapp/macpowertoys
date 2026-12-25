import SwiftUI
import SamUI

enum TextExtractorLayout {
    static let historyBaseHeight = SamWindowCanvas.textExtractor.size.height - SamMetrics.appletTitlebar
    static let historyRowHeight = SamLinearMetrics.appletRow
    /// Title area and the History caption above the rows; the bottom gutter below them.
    static let historyChrome = SamLinearMetrics.appletTitlebar + SamLinearMetrics.appletCaptionHeight
        + SamLinearMetrics.appletCaptionBelow + SamLinearMetrics.appletBottom

    static func clamped(_ height: CGFloat) -> CGFloat {
        let range = SamWindowCanvas.textExtractor.heightRange!
        return min(range.upperBound, max(range.lowerBound, height))
    }

    static func historyHeight(count: Int) -> CGFloat {
        clamped(historyChrome + CGFloat(max(0, count)) * historyRowHeight)
    }
}

nonisolated struct TextExtractionPresentation: Identifiable, Sendable {
    let extraction: TextExtraction
    let timestamp: String
    let openableURL: URL?
    var id: UUID { extraction.id }
}

nonisolated func textExtractionPresentations(
    _ history: [TextExtraction], now: Date = Date()
) -> [TextExtractionPresentation] {
    history.map {
        TextExtractionPresentation(
            extraction: $0,
            timestamp: $0.relativeTimestamp(at: now),
            openableURL: $0.openableURL
        )
    }
}

struct TextExtractorView: View {
    @Environment(\.undoManager) private var undoManager
    @State private var service = TextExtractorService.shared
    @State private var shortcuts = GlobalShortcutManager.shared
    @State private var selectedExtraction: TextExtraction?
    @State private var historyRows: [TextExtractionPresentation] = []

    var body: some View {
        SamLinearApplet("Text Extractor", canvas: .textExtractor) {
            SamLinearAppletSettingsButton(isActive: false) {
                ToolActionRouter.shared.openMainPage(toolID: "text-extractor")
            }
            .accessibilityIdentifier("text-extractor.settings")
            Button { service.begin() } label: { Label("Extract Text", systemImage: "text.viewfinder") }
                .buttonStyle(SamLinearButtonStyle(.soft))
                .disabled(isExtracting)
                .help("Select text anywhere on screen (\(shortcuts.shortcut(for: .textExtractor).display))")
                .accessibilityIdentifier("text-extractor.extract")
        } content: {
            history
        }
        .samLinearMotion(.quiet)
        .samNeutralControls()
        .frame(height: TextExtractorLayout.historyHeight(count: service.history.count))
        .sheet(item: $selectedExtraction) { TextExtractionDetailView(extraction: $0) }
        .onOpenToolPage("text-extractor") { _ in }
        .onReceive(NotificationCenter.default.publisher(for: .commandOpenSettings)) { _ in
            guard NSApp.keyWindow?.identifier?.rawValue.hasPrefix("text-extractor") == true else { return }
            ToolActionRouter.shared.openMainPage(toolID: "text-extractor")
        }
        .task(id: service.history.map(\.id)) {
            let history = service.history
            let task = Task.detached(priority: .userInitiated) {
                textExtractionPresentations(history)
            }
            let rows = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, service.history.map(\.id) == history.map(\.id) else { return }
            historyRows = rows
        }
        .onDisappear { service.dismissFailure() }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusBanner
            if service.history.isEmpty {
                SamLinearEmptyState("No text yet", systemImage: "viewfinder",
                                        message: "Click Extract Text, then drag a box around text on the screen. The text is copied.")
                    .frame(maxHeight: .infinity)
            } else {
                SamLinearAppletForm {
                    SamLinearAppletSection("History") {
                        ForEach(historyRows) { row in
                            TextExtractionRow(
                                row: row,
                                onOpen: { selectedExtraction = row.extraction },
                                onCopy: { service.copy(row.extraction) },
                                onDelete: { service.remove(row.id, undoManager: undoManager) }
                            )
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var statusBanner: some View {
        switch service.state {
        case .selecting:
            SamLinearBanner(.info, title: "Drag to select text. Press Escape to cancel.").modifier(AppletBannerInset())
        case .recognizing:
            SamLinearBanner(.info, title: "Recognizing text on this Mac…") {
                ProgressView().controlSize(.small).accessibilityLabel("Recognizing text")
            }.modifier(AppletBannerInset())
        case .permissionDenied(let message):
            SamLinearBanner(.warning, title: "Screen capture is blocked", message: message) {
                Button("Fix") { PermissionCenter.shared.fixScreenRecording() }.buttonStyle(SamLinearButtonStyle(.pushProminent))
            }.modifier(AppletBannerInset())
        case .failed(let message): SamLinearBanner(.error, title: message).modifier(AppletBannerInset())
        default: EmptyView()
        }
    }

    private var isExtracting: Bool {
        switch service.state {
        case .selecting, .recognizing: true
        default: false
        }
    }
}

struct TextExtractorSettingsView: View {
    @Environment(\.undoManager) private var undoManager
    @State private var service = TextExtractorService.shared
    @State private var shortcuts = GlobalShortcutManager.shared
    @State private var languages = ""
    @State private var ignoredLanguages: [String] = []
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) {
                shortcutSettings
                recognitionSettings
                SamLinearAppletSection("History") {
                    SamLinearAppletRow("Keep history", detail: "Saves the last 50 texts on this Mac.", systemImage: "clock") {
                        Toggle("Keep history", isOn: $service.settings.keepHistory)
                            .toggleStyle(SamLinearSwitchStyle())
                    }
                }
            }
            Button("Clear History", role: .destructive) { confirmingClear = true }
                .buttonStyle(SamLinearButtonStyle(.resetBlock))
                .disabled(service.history.isEmpty).help("Removes saved extracted text.")
                .accessibilityIdentifier("text-extractor.clear-history")
                .padding(.top, SamLinearMetrics.appletFooterGap)
        }
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
        .confirmationDialog("Clear text extraction history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { service.clearHistory(undoManager: undoManager) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every saved text extraction.")
        }
        .task {
            let preferredLanguages = service.settings.preferredLanguages
            languages = await Task.detached(priority: .userInitiated) {
                preferredLanguages.joined(separator: ", ")
            }.value
        }
        .task(id: service.settings) {
            // Waits for a pause in typing, so a half-typed code is not called unsupported.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let settings = service.settings
            let ignored = await Task.detached { TextExtractorService.unsupportedLanguages(settings) }.value
            guard !Task.isCancelled else { return }
            ignoredLanguages = ignored
        }
    }

    private var languagesDetail: String {
        guard !ignoredLanguages.isEmpty else {
            return service.settings.speed == .fast && service.settings.preferredLanguages.isEmpty
                ? "Fast needs a code, like en-US. Blank uses Accurate."
                : "Leave blank to detect the language."
        }
        let codes = ignoredLanguages.joined(separator: ", ")
        return service.settings.speed == .fast
            ? "Not supported in Fast: \(codes). Try Accurate, or a code like en-US."
            : "Not supported: \(codes). Use codes like en-US."
    }

    @ViewBuilder private var shortcutSettings: some View {
        SamLinearAppletSection("Global shortcut") {
            SamLinearAppletRow("Enable shortcut", systemImage: "power") {
                Toggle("Enable Extract Text shortcut", isOn: Binding(
                    get: { shortcuts.isEnabled(.textExtractor) }, set: { shortcuts.setEnabled($0, for: .textExtractor) }
                )).toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("Keyboard shortcut", detail: "Works in every app.", systemImage: "keyboard") {
                ShortcutRecorderField(action: .textExtractor)
                    .disabled(!shortcuts.isEnabled(.textExtractor))
            }
        }
        ShortcutPermissionNotice(action: .textExtractor)
            .padding(.horizontal, SamLinearMetrics.appletRowPadding)
    }

    private var recognitionSettings: some View {
        SamLinearAppletSection("Recognition") {
            SamLinearAppletRow("Recognition quality", systemImage: "gauge.with.dots.needle.50percent") {
                SamLinearSegmented(choices: TextRecognitionSpeed.allCases.map { ($0, $0.title) },
                                       selection: $service.settings.speed, accessibilityLabel: "Recognition quality",
                                       sizing: .fitted)
            }
            SamLinearAppletRow("Language correction", systemImage: "textformat.abc") {
                Toggle("Use language correction", isOn: $service.settings.languageCorrection)
                    .toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("QR codes and barcodes", systemImage: "qrcode") {
                Toggle("Detect QR codes and barcodes", isOn: $service.settings.detectCodes)
                    .toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("Preferred languages", detail: languagesDetail, systemImage: "globe") {
                SamLinearTextField("en-US, fr-FR", text: $languages, onSubmit: applyLanguages)
                    .frame(width: SamMetrics.controlColumn)
                    .accessibilityLabel("Preferred languages")
                    .onChange(of: languages) { applyLanguages() }
            }
        }
    }

    private func applyLanguages() {
        service.settings.preferredLanguages = languages.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}


/// A banner above an applet body sits on the 16 pt gutter, one section gap above the first group.
struct AppletBannerInset: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, SamLinearMetrics.appletGutter).padding(.bottom, SamLinearMetrics.appletSectionGap)
    }
}

private struct TextExtractionRow: View {
    let row: TextExtractionPresentation
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    @State private var confirmingDelete = false

    var body: some View {
        let extraction = row.extraction
        var actions = [SamLinearAction("Copy text", systemImage: "doc.on.doc", id: "copy", action: onCopy)]
        if let url = row.openableURL {
            actions.append(SamLinearAction("Open link", systemImage: "arrow.up.right.square", id: "link") {
                NSWorkspace.shared.open(url)
            })
        }
        actions.append(SamLinearAction("Delete extraction", systemImage: "trash", id: "delete") { confirmingDelete = true })
        return SamLinearAppletListRow(extraction.text, metadata: row.timestamp, actions: actions) {
            Image(systemName: "text.alignleft")
                .font(.system(size: SamLinearMetrics.body))
                .foregroundStyle(SamLinearColor.appletSecondary)
                .frame(width: SamLinearMetrics.appletSwatch)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .accessibilityAction(named: "Open full text", onOpen)
        .contextMenu {
            Button("Open full text", action: onOpen)
            Button("Copy text", action: onCopy)
            if let url = row.openableURL { Button("Open link") { NSWorkspace.shared.open(url) } }
            Button("Delete", role: .destructive) { confirmingDelete = true }
        }
        .confirmationDialog("Delete this extraction?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}

private struct TextExtractionDetailView: View {
    let extraction: TextExtraction
    @State private var service = TextExtractorService.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SamSheet("Extracted Text", close: { dismiss() }) {
            ScrollView {
                Text(extraction.text).samText(.row).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.samScrollIndicators().frame(height: SamWindowCanvas.textExtractor.size.height)
        } footer: {
            Button("Copy") { service.copy(extraction) }.buttonStyle(SamLinearButtonStyle(.pushProminent))
        }
        .onExitCommand { dismiss() }
    }
}
