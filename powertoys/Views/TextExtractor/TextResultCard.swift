import AppKit
import SamUI
import SwiftUI

/// The card in the bottom right corner of the screen: it waits for the text, then shows it, already copied.
@MainActor
final class TextResultCard {
    let model = TextResultCardModel()
    private var panel: TextResultPanel?
    private var monitors: [Any] = []
    private var dismissal: Task<Void, Never>?
    private var progress: Task<Void, Never>?
    private static let idleTime: Duration = .seconds(6)
    private static let screenInset = SamLinearSpace.section

    init() {
        model.close = { [weak self] in self?.hide() }
        model.activityChanged = { [weak self] in self?.scheduleDismissal() }
        model.editingChanged = { [weak self] in self?.editingChanged() }
    }

    func showRecognizing(on screen: NSScreen) -> Task<Void, Never> {
        scheduleProgress(present: { [weak self] in self?.present(on: screen) })
    }

    func scheduleProgress(wait: @escaping @MainActor () async -> Void = {
        try? await Task.sleep(for: .milliseconds(80))
    }, present: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        progress?.cancel()
        let task = Task { [weak self] in
            await wait()
            // The timer may have fired before cancellation, with its continuation still queued.
            guard let self, !Task.isCancelled else { return }
            model.reset()
            present()
        }
        progress = task
        return task
    }

    func show(_ extraction: TextExtraction, recognized: RecognizedText, lineBreaks: TextLineBreaks, service: TextExtractorService, on screen: NSScreen) {
        model.show(extraction, recognized: recognized, lineBreaks: lineBreaks, service: service)
        present(on: screen)
        scheduleDismissal()
        AccessibilityNotification.Announcement(model.note).post()
    }

    func hide(animated: Bool = true) {
        progress?.cancel()
        progress = nil
        dismissal?.cancel()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        model.isHovered = false
        model.isEditing = false
        guard let panel else { return }
        self.panel = nil
        guard animated, !SamMotion.reducesMotion else { panel.close(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = SamMotion.panelClose
            panel.animator().alphaValue = 0
        } completionHandler: { MainActor.assumeIsolated { panel.close() } }
    }

    private func present(on screen: NSScreen) {
        guard panel == nil else { return }
        let size = TextResultCardView.size
        let area = screen.visibleFrame
        let panel = TextResultPanel(contentRect: CGRect(x: area.maxX - size.width - Self.screenInset, y: area.minY + Self.screenInset,
                                                        width: size.width, height: size.height),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        // The next capture must not read the card.
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.appearance = NSApp.appearance
        panel.contentView = NSHostingView(rootView: TextResultCardView(model: model))
        self.panel = panel
        installMonitors()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = SamMotion.reducesMotion ? 0 : SamMotion.panelOpen
            panel.animator().alphaValue = 1
        }
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        guard panel != nil, !model.isHovered, !model.isEditing, !model.isRecognizing else { return }
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: Self.idleTime)
            if !Task.isCancelled { self?.hide() }
        }
    }

    /// The panel takes the keys only while the text is edited, and never activates the app.
    private func editingChanged() {
        if model.isEditing {
            panel?.makeKey()
        } else if let panel, panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        scheduleDismissal()
    }

    private func installMonitors() {
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, event.keyCode == 53, event.window == nil || event.window === self.panel else { return event }
            self.model.escape()
            return nil
        }) { monitors.append(monitor) }
        // Keys typed in other apps are visible only with Accessibility access. Without it, the Close button and the timer remain.
        guard PermissionCenter.shared.isGranted(.accessibility),
              let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
                  if event.keyCode == 53 { self?.model.escape() }
              }) else { return }
        monitors.append(monitor)
    }
}

private final class TextResultPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@Observable
@MainActor
final class TextResultCardModel {
    private(set) var isRecognizing = true
    private(set) var text = ""
    private(set) var note = ""
    private(set) var lineBreaks = TextLineBreaks.keep
    /// Nil after an edit, because a new layout would drop the edit.
    private(set) var recognized: RecognizedText?
    var draft = ""
    var isHovered = false { didSet { if isHovered != oldValue { activityChanged() } } }
    var isEditing = false { didSet { if isEditing != oldValue { editingChanged() } } }
    var isPinned: Bool { id.flatMap { service?.extraction($0) }?.isPinned == true }

    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var activityChanged: () -> Void = {}
    @ObservationIgnored var editingChanged: () -> Void = {}
    private var id: UUID?
    private weak var service: TextExtractorService?

    func reset() {
        isRecognizing = true
        text = ""
        note = ""
        recognized = nil
        id = nil
    }

    func show(_ extraction: TextExtraction, recognized: RecognizedText, lineBreaks: TextLineBreaks, service: TextExtractorService) {
        self.service = service
        self.recognized = recognized
        self.lineBreaks = lineBreaks
        id = extraction.id
        text = extraction.text
        isRecognizing = false
        noteCopy()
    }

    func copy() {
        guard let id, let extraction = service?.extraction(id) else { return }
        service?.copy(extraction)
        noteCopy()
        activityChanged()
    }

    func togglePin() {
        if let id { service?.togglePin(id) }
        activityChanged()
    }

    /// Shows and copies this text with the next line breaks. The setting for later captures stays as it is.
    func cycleLineBreaks() {
        guard let recognized else { return }
        lineBreaks = lineBreaks.next
        save(recognized.formatted(lineBreaks))
        activityChanged()
    }

    func beginEditing() {
        draft = text
        isEditing = true
    }

    func finishEditing() {
        if draft != text {
            recognized = nil
            save(draft)
        }
        isEditing = false
    }

    func escape() {
        if isEditing { isEditing = false } else { close() }
    }

    private func save(_ text: String) {
        guard let id else { return }
        self.text = text
        service?.edit(id, text: text)
        noteCopy()
    }

    private func noteCopy() {
        let lines = text.split(whereSeparator: \.isNewline).count
        note = lines == 1 ? "Copied 1 line" : "Copied \(lines) lines"
    }
}

struct TextResultCardView: View {
    /// One size in every state, so nothing moves when the text arrives.
    static let size = CGSize(width: 300, height: 136)
    private static let radius: CGFloat = 14
    private static let inset = SamLinearSpace.row
    private static let footer: CGFloat = 24

    @Bindable var model: TextResultCardModel
    @FocusState private var isTextFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius)
        let well = RoundedRectangle(cornerRadius: Self.radius - Self.inset)
        VStack(spacing: SamLinearSpace.small) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(SamLinearColor.fillGroup, in: well)
                .clipShape(well)
            footer.frame(height: Self.footer)
        }
        .padding([.horizontal, .top], Self.inset)
        .padding(.bottom, SamLinearSpace.small)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(SamLinearColor.fillShell, in: shape)
        .overlay { shape.strokeBorder(SamLinearColor.panelLine) }
        .animation(reduceMotion ? nil : SamMotion.animation(SamMotion.itemChange), value: model.isRecognizing)
        .onHover { model.isHovered = $0 }
        .environment(\.samLinearPanelStyle, .fillSteps)
        .samDensity(.compact)
        .samNeutralControls()
        .samFocusPolicy()
        .samAppAppearance()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extracted text")
    }

    @ViewBuilder private var content: some View {
        if model.isRecognizing {
            HStack(spacing: SamLinearSpace.row) {
                ProgressView().controlSize(.small)
                Text("Reading text…").linearText(SamLinearMetrics.control, color: SamLinearColor.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        } else if model.isEditing {
            TextEditor(text: $model.draft).font(.system(size: SamLinearMetrics.control)).scrollContentBackground(.hidden)
                .focusEffectDisabled().focused($isTextFocused)
                // The editor adds its own 5 pt at the sides, so the text keeps its place.
                .padding(.horizontal, SamLinearSpace.row - 5).padding(.vertical, SamLinearSpace.row)
                .onAppear { isTextFocused = true }
                .accessibilityLabel("Extracted text")
        } else {
            TextPreview(text: model.text).padding(SamLinearSpace.row).transition(.opacity)
                .accessibilityIdentifier("text-extractor.card.text")
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if !model.isRecognizing {
                Text(model.isEditing ? "Editing" : model.note).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).lineLimit(1)
                    .padding(.leading, SamLinearSpace.row)
            }
            Spacer(minLength: 0)
            if model.isEditing {
                button("checkmark", "Save and copy") { model.finishEditing() }.keyboardShortcut(.return, modifiers: .command)
            } else if !model.isRecognizing {
                button(model.lineBreaks.symbol, "Line breaks: \(model.lineBreaks.title). Click for \(model.lineBreaks.next.title).") { model.cycleLineBreaks() }
                    .disabled(model.recognized == nil)
                button("doc.on.doc", "Copy") { model.copy() }
                button(model.isPinned ? "pin.fill" : "pin", model.isPinned ? "Unpin" : "Pin") { model.togglePin() }
                button("square.and.pencil", "Edit") { model.beginEditing() }
            }
            button("xmark", model.isEditing ? "Cancel" : "Close") { model.escape() }
        }
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        SamLinearIconButton(systemImage: symbol, help: help, size: Self.footer, action: action)
    }
}
