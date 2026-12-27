import SamUI
import SwiftUI

private enum TextPanelMetrics {
    static let style = SamLinearPanelStyle.fillSteps
    /// The whole panel. A fixed height keeps the list, the search and a delete from resizing it.
    static let height: CGFloat = 514
    static let body = height - style.bar - style.bodyTopUnderBar - SamLinearMetrics.panelBodyBottom
    static let row: CGFloat = 32
    static let keyBar: CGFloat = 32
    static let keyInset: CGFloat = 3
    static let wellRadius: CGFloat = 8
    static let qualityKey: CGFloat = 80
    static let lineBreaksKey: CGFloat = 100
    static let toast: CGFloat = 26
    static let sheet: CGFloat = 438
    static let listDim = 0.7
}

/// The parts of the panel that lie over its content: the short message, and the settings sheet.
@Observable
@MainActor
final class TextExtractorPanelModel {
    static let shared = TextExtractorPanelModel()

    struct Toast: Equatable {
        let text: String
        let symbol: String
    }

    private(set) var isSheetOpen = false
    var isDropTarget = false
    /// Not zero when the sheet opens for the language search.
    private(set) var languageFocus = 0
    private(set) var toast: Toast?
    @ObservationIgnored private var toastExpiry: Task<Void, Never>?
    @ObservationIgnored private var escapeMonitor: Any?

    func openSheet(focusesLanguage: Bool = false) {
        languageFocus = focusesLanguage ? 1 : 0
        isSheetOpen = true
        guard escapeMonitor == nil else { return }
        // The newest monitor gets Escape first, so it closes the sheet and not the panel.
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return event }
            self.closeSheet()
            return nil
        }
    }

    func closeSheet() {
        isSheetOpen = false
        escapeMonitor.map(NSEvent.removeMonitor)
        escapeMonitor = nil
    }

    func show(_ text: String, symbol: String, hold: Duration = .milliseconds(1100)) {
        toast = Toast(text: text, symbol: symbol)
        AccessibilityNotification.Announcement(text).post()
        toastExpiry?.cancel()
        toastExpiry = Task { [weak self] in
            try? await Task.sleep(for: hold)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    /// The panel closed: the next open starts from the list.
    func reset() {
        closeSheet()
        toastExpiry?.cancel()
        toast = nil
    }
}

struct TextExtractorPanel: View {
    private typealias M = TextPanelMetrics
    @State private var service = TextExtractorService.shared
    @State private var model = TextExtractorPanelModel.shared
    @State private var items: [TextExtractionItem]?
    @State private var query = ""
    @State private var openedText: TextExtraction?
    @Environment(\.samIsVisible) private var isVisible

    var body: some View {
        VStack(spacing: M.style.blockGap) {
            SamLinearSearchField("Search texts", text: $query, accessibilityIdentifier: "tray.text-extractor.search", style: .applet)
            if case .permissionDenied(let message) = service.state { TextExtractorBlockedBanner(message: message) }
            list
            VStack(spacing: M.style.blockGap) {
                SamLinearActionBar([
                    SamLinearAction("Extract Text", systemImage: ToolGlyph.textExtractor.symbol, id: "tray.text-extractor.extract") {
                        DiagnosticsMenuPanels.shared.closeMenuPanels()
                        ToolActionRouter.shared.execute(ToolActionRequest(action: .textExtractorCapture))
                    },
                    SamLinearAction("From Clipboard", systemImage: "doc.on.clipboard", id: "tray.text-extractor.from-clipboard") {
                        service.extractFromClipboard()
                    },
                ])
                TextExtractorKeyBar()
            }
        }
        .frame(height: M.body)
        .accessibilityHidden(model.isSheetOpen)
        .loadsTextExtractions($items, query: query)
        .sheet(item: $openedText) { TextExtractionSheet(extraction: $0) }
        .onChange(of: isVisible) { _, isVisible in
            if !isVisible { model.reset(); query = "" }
        }
        // A dropped file can fail before the panel receives its first visibility update.
        .onChange(of: isVisible ? service.state : nil, initial: true) { old, state in
            guard let state else { return }
            switch state {
            // A copied row says so itself.
            case .copied where old == .recognizing: model.show("Copied", symbol: "checkmark")
            case .failed(let message):
                model.show(message, symbol: "exclamationmark.triangle", hold: .seconds(3))
                service.dismissFailure()
            default: break
            }
        }
    }

    @ViewBuilder private var list: some View {
        if let items, !items.isEmpty {
            // Pinned texts come first, so one search splits the list.
            let pinned = items.prefix { $0.extraction.isPinned }
            ScrollView {
                VStack(spacing: 0) {
                    if !pinned.isEmpty { section("Pinned", items: pinned, isFirst: true) }
                    if pinned.count < items.count { section("Recent", items: items[pinned.count...], isFirst: pinned.isEmpty) }
                }
            }
            .samScrollIndicators(axes: .vertical, gutter: M.style.bodyInset)
        } else if service.history.isEmpty {
            empty("No texts", symbol: ToolGlyph.textExtractor.symbol, message: "Extract text from the screen,\nor drop an image on the menu bar icon.")
        } else if items != nil {
            empty("No matches", symbol: "magnifyingglass", message: "Try another word.")
        } else {
            Spacer(minLength: 0)
        }
    }

    private func empty(_ title: String, symbol: String, message: String) -> some View {
        SamLinearEmptyState(title, systemImage: symbol, message: message) {
            if service.removed != nil { TextExtractionUndo() }
        }
        .frame(maxHeight: .infinity)
    }

    private func section(_ title: String, items: ArraySlice<TextExtractionItem>, isFirst: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SamLinearPanelHeader(title)
                if isFirst, service.removed != nil { TextExtractionUndo().padding(.trailing, SamLinearMetrics.panelRowInset) }
            }
            LazyVStack(spacing: 0) {
                ForEach(items) { item in TextExtractionRow(item: item, height: M.row) { openedText = item.extraction } }
            }
            .padding(.vertical, SamLinearSpace.tight)
            .background(SamLinearColor.fillGroup, in: RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius))
        }
        .padding(.bottom, SamLinearSpace.tight)
    }
}

// MARK: Key bar

/// Three keys in one well and a settings key in another. A click between the keys opens the sheet too.
struct TextExtractorKeyBar: View {
    private typealias M = TextPanelMetrics
    @State private var service = TextExtractorService.shared
    @State private var model = TextExtractorPanelModel.shared

    var body: some View {
        let speed = service.settings.speed
        let lineBreaks = service.settings.lineBreaks
        let well = RoundedRectangle(cornerRadius: M.wellRadius)
        HStack(spacing: SamLinearSpace.small) {
            HStack(spacing: M.keyInset) {
                key(TextLanguageChoice.title(service.settings.preferredLanguages, automatic: "Auto"), symbol: "globe",
                    label: "Language", id: "language") { model.openSheet(focusesLanguage: true) }
                key(speed.title, symbol: speed.symbol, label: "Recognition quality", id: "quality") {
                    let next: TextRecognitionSpeed = speed == .accurate ? .fast : .accurate
                    service.settings.speed = next
                    model.show("\(next.title) mode", symbol: next.symbol)
                }
                .frame(width: M.qualityKey)
                key(lineBreaks.title, symbol: lineBreaks.symbol, label: "Line breaks", id: "line-breaks") {
                    service.settings.lineBreaks = lineBreaks.next
                    model.show(lineBreaks.next == .table ? "Table columns" : lineBreaks.next.title, symbol: lineBreaks.next.symbol)
                }
                .frame(width: M.lineBreaksKey)
            }
            .padding(M.keyInset)
            .background { SamKeyWell(shape: well) }
            Button { model.openSheet() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: SamLinearMetrics.control)).foregroundStyle(SamLinearColor.softKeyInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(TextExtractorKeyStyle())
            .padding(M.keyInset)
            .frame(width: M.keyBar)
            .background { SamKeyWell(shape: well) }
            .help("Quick settings").accessibilityLabel("Quick settings")
            .accessibilityIdentifier("tray.text-extractor.settings")
        }
        .frame(height: M.keyBar)
        .contentShape(Rectangle())
        .onTapGesture { model.openSheet() }
    }

    private func key(_ title: String, symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: SamLinearSpace.tight) {
                Image(systemName: symbol).font(.system(size: SamLinearMetrics.caption)).foregroundStyle(SamLinearColor.softKeyTrackInk)
                    .accessibilityHidden(true)
                Text(title).linearText(SamLinearMetrics.control, weight: .medium, color: SamLinearColor.softKeyInk).lineLimit(1)
            }
            .padding(.horizontal, SamLinearSpace.tight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(TextExtractorKeyStyle())
        .help(label)
        .accessibilityLabel(label).accessibilityValue(title)
        .accessibilityIdentifier("tray.text-extractor.\(id)")
    }
}

/// A key that goes 1 pt down into its well while it is pressed.
private struct TextExtractorKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Key(configuration: configuration) }

    private struct Key: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: TextPanelMetrics.wellRadius - TextPanelMetrics.keyInset)
            let isPressed = configuration.isPressed
            configuration.label
                .offset(y: isPressed ? 1 : 0)
                .background {
                    if isPressed {
                        let shade = colorScheme == .dark ? SamLinearColor.softKeyTrackShadeGeometry.dark : SamLinearColor.softKeyTrackShadeGeometry.light
                        shape.fill(SamLinearColor.pressed.shadow(.inner(color: SamLinearColor.softKeyTrackShade, radius: shade.radius / 2, y: shade.y / 2)))
                    } else {
                        SamRaisedKey(shape: shape).overlay { shape.fill(isHovered ? SamLinearColor.hover : .clear) }
                    }
                }
                .contentShape(Rectangle())
                .samHover($isHovered)
                .focusEffectDisabled()
        }
    }
}

// MARK: Over the panel

/// The message, the sheet and the drop area lie outside the panel body, which draws every change at once.
struct TextExtractorPanelOverlay: ViewModifier {
    private typealias M = TextPanelMetrics
    @State private var service = TextExtractorService.shared
    @State private var model = TextExtractorPanelModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack(alignment: .bottom) {
                    if model.isSheetOpen {
                        SamLinearColor.fillShell.opacity(M.listDim).padding(.top, M.style.bar)
                            .contentShape(Rectangle()).onTapGesture { model.closeSheet() }
                            .accessibilityHidden(true).transition(.opacity)
                        TextExtractorQuickSettings(languageFocus: model.languageFocus) { model.closeSheet() }
                            .frame(height: M.sheet)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .overlay { if model.isDropTarget && service.canExtract { dropArea.transition(.opacity) } }
                .overlay(alignment: .top) {
                    if let toast { toastView(toast).padding(.top, M.style.bar + M.keyInset).transition(toastTransition) }
                }
                .clipShape(RoundedRectangle(cornerRadius: M.style.radius))
                .animation(SamMotion.animation(model.isSheetOpen ? SamMotion.popupOpen : SamMotion.panelClose), value: model.isSheetOpen)
                .animation(SamMotion.animation(SamMotion.popupClose), value: model.isDropTarget)
                .animation(toast == nil ? SamMotion.animation(SamMotion.panelClose)
                    : reduceMotion ? SamMotion.animation(SamMotion.panelOpen) : .spring(duration: SamMotion.panelOpen, bounce: 0.25), value: toast == nil)
                .environment(\.samLinearPanelStyle, .fillSteps)
                .samDensity(.compact).samNeutralControls().samFocusPolicy().samAppAppearance()
            }
            .onDrop(of: service.canExtract ? TextImageSource.dropTypes : [], isTargeted: $model.isDropTarget) { providers in
                service.extractDrop { await TextImageSource(providers: providers) }
            }
    }

    private var toast: TextExtractorPanelModel.Toast? {
        service.state == .recognizing ? .init(text: "Reading text…", symbol: ToolGlyph.textExtractor.symbol) : model.toast
    }

    private var toastTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -SamLinearSpace.small))
    }

    private func toastView(_ toast: TextExtractorPanelModel.Toast) -> some View {
        HStack(spacing: SamLinearSpace.small) {
            Image(systemName: toast.symbol).font(.system(size: SamLinearMetrics.control)).foregroundStyle(SamLinearColor.softKeyInk)
            Text(toast.text).linearText(SamLinearMetrics.control, weight: .medium).lineLimit(1)
        }
        .padding(.horizontal, SamLinearSpace.group)
        .frame(height: M.toast)
        .background {
            if colorScheme == .dark {
                SamRaisedKey(shape: Capsule(), lift: SamLinearSpace.tight)
            } else {
                // A light key has no shadow, and its stroke leaves a stray line at each end of a pill.
                Capsule().fill(SamLinearColor.flatThumb)
                    .overlay { Capsule().fill(SamLinearColor.flatLine) }
                    .overlay { Capsule().inset(by: 1).fill(SamLinearColor.flatThumb) }
                    .compositingGroup()
                    .shadow(color: SamLinearColor.softKeyShadow, radius: SamLinearSpace.tight, y: SamLinearSpace.hair)
            }
        }
        .padding(.horizontal, M.style.bodyInset)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var dropArea: some View {
        let shape = RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius)
        return VStack(spacing: SamLinearSpace.small) {
            Image(systemName: "arrow.down.doc").font(.system(size: 22)).foregroundStyle(SamLinearColor.accent)
            Text("Drop to extract text").linearText(weight: .medium)
            Text("Images, screenshots and PDF files").linearText(SamLinearMetrics.control, color: SamLinearColor.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SamLinearColor.fillGroup, in: shape)
        .overlay { shape.strokeBorder(SamLinearColor.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
        .padding([.horizontal, .bottom], M.style.bodyInset)
        .padding(.top, M.style.bar)
        .background(SamLinearColor.fillShell.padding(.top, M.style.bar))
        .allowsHitTesting(false)
    }
}

/// The sheet over the panel list: every setting that changes how the next text is read.
struct TextExtractorQuickSettings: View {
    private typealias M = TextPanelMetrics
    let languageFocus: Int
    let close: () -> Void
    @State private var service = TextExtractorService.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: M.style.radius)
        VStack(spacing: M.style.blockGap) {
            HStack {
                Text("Quick settings").linearText(weight: .semibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                SamLinearIconButton(systemImage: "xmark", help: "Close", size: SamLinearMetrics.panelKey, action: close)
                    .accessibilityIdentifier("tray.text-extractor.settings.close")
            }
            .padding(.leading, SamLinearSpace.tight)
            group { TextLanguageList(focusTrigger: languageFocus, height: 140) }
            group {
                VStack(spacing: 0) {
                    row("Quality", symbol: "gauge.with.dots.needle.33percent") {
                        SamLinearSegmented(choices: TextRecognitionSpeed.allCases.map { ($0, $0.title) }, selection: $service.settings.speed,
                                           accessibilityLabel: "Recognition quality", sizing: .fitted)
                    }
                    row("Line breaks", symbol: "return") {
                        SamLinearSegmented(choices: TextLineBreaks.allCases.map { ($0, $0.shortTitle) }, selection: $service.settings.lineBreaks,
                                           accessibilityLabel: "Line breaks", sizing: .fitted)
                    }
                    row("Language correction", symbol: "textformat.abc") {
                        Toggle("Language correction", isOn: $service.settings.languageCorrection).toggleStyle(SamLinearSwitchStyle()).labelsHidden()
                    }
                    row("QR codes and barcodes", symbol: "qrcode", isLast: true) {
                        Toggle("QR codes and barcodes", isOn: $service.settings.detectCodes).toggleStyle(SamLinearSwitchStyle()).labelsHidden()
                    }
                }
            }
            group { row("History", symbol: "clock", isLast: true) { TextHistoryMeter() } }
        }
        .padding(M.style.bodyInset)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(SamLinearColor.fillShell, in: shape)
        .overlay { shape.strokeBorder(SamLinearColor.panelLine) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick settings")
        .accessibilityAddTraits(.isModal)
    }

    private func group(@ViewBuilder _ content: () -> some View) -> some View {
        content().frame(maxWidth: .infinity)
            .background(SamLinearColor.fillGroup, in: RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius))
    }

    private func row(_ title: String, symbol: String, isLast: Bool = false, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: SamLinearSpace.row) {
            Image(systemName: symbol).font(.system(size: SamLinearMetrics.control)).foregroundStyle(SamLinearColor.muted)
                .frame(width: SamLinearSpace.block).accessibilityHidden(true)
            Text(title).linearText()
            Spacer(minLength: 0)
            control()
        }
        .padding(.horizontal, SamLinearSpace.group).frame(height: SamLinearMetrics.appletRow)
        .overlay(alignment: .bottom) {
            if !isLast { SamLinearColor.lineSoft.frame(height: 1).padding(.horizontal, SamLinearSpace.group) }
        }
    }
}
