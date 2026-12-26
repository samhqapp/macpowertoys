import AppKit
import CoreImage
import CoreGraphics
import CoreText
import Observation
import SamPermissions
import SamUI
import ScreenCaptureKit
import SwiftUI
import Vision

typealias ScreenCapturePermissionDecision = Answer

@Observable
@MainActor
final class TextExtractorService {
    private(set) static var current: TextExtractorService?
    /// An open page keeps the service after the tool goes off. A second one would run beside it, so it is used again.
    private static weak var last: TextExtractorService?
    static var shared: TextExtractorService {
        if let current { return current }
        let service = last ?? TextExtractorService()
        current = service
        last = service
        return service
    }

    static func disable() {
        current?.stop()
        current = nil
    }

    private(set) var state: TextExtractorState = .idle
    private(set) var history: [TextExtraction]
    var settings: TextExtractorSettings { didSet { saveSettings() } }

    private let settingsKey = "text-extractor.settings.v1"
    private let historyKey = "text-extractor.history.v1"
    private let maximumHistoryCount = 50
    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    private let screenCapturePermission: () -> ScreenCapturePermissionDecision
    private let openTextExtractor: () -> Void
    private let selectionScreens: () -> [NSScreen]
    private var selector: TextRegionSelector?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    private var fastWarmupTask: Task<Void, Never>?
    private var accurateWarmupTask: Task<Void, Never>?
    private var didPrewarm = false
    private let toast = TextExtractorToast()

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    init(
        defaults: UserDefaults = .standard,
        pasteboard: NSPasteboard = .general,
        screenCapturePermission: (() -> ScreenCapturePermissionDecision)? = nil,
        openTextExtractor: (() -> Void)? = nil,
        selectionScreens: @escaping () -> [NSScreen] = { NSScreen.screens }
    ) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.selectionScreens = selectionScreens
        self.screenCapturePermission = screenCapturePermission ?? Self.requestScreenCapturePermission
        self.openTextExtractor = openTextExtractor ?? {
            ToolActionRouter.shared.execute(ToolActionRequest(action: .textExtractorOpen))
        }
        settings = defaults.data(forKey: settingsKey)
            .flatMap { try? JSONDecoder().decode(TextExtractorSettings.self, from: $0) }
            ?? TextExtractorSettings()
        let decodedHistory = defaults.data(forKey: historyKey)
            .flatMap { try? JSONDecoder().decode([TextExtraction].self, from: $0) }
            ?? []
        history = decodedHistory
        observers.append(NotificationCenter.default.addObserver(forName: .toolActionRequested, object: nil, queue: .main) { [weak self] note in
            guard let self, let action = note.object as? ToolActionID, action == .textExtractorCapture else { return }
            Task { @MainActor [self] in self.begin() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .permissionsChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.clearPermissionDeniedIfGranted() }
        })
    }

    static func deniedMessage(_ reason: Reason?) -> String {
        switch reason {
        case .staleGrant: "macOS kept an old approval."
        case .needsRelaunch: "Restart MacPowerToys to finish allowing screen recording."
        case .notAllowed, nil: "MacPowerToys isn't allowed to record the screen yet."
        }
    }

    private func clearPermissionDeniedIfGranted() {
        guard case .permissionDenied = state, PermissionCenter.shared.isGranted(.screenRecording) else { return }
        state = .idle
    }

    func begin() {
        if DemoMode.blocks("text-extractor.capture") { return }
        // A second hotkey press is the keyboard exit when the overlay could not take key focus for Escape.
        if state == .selecting {
            selector?.cancel()
            return
        }
        guard state != .recognizing else { return }
        switch screenCapturePermission() {
        case .granted:
            prewarm()
        case .cancelled:
            state = .idle
            return
        case .denied:
            state = .permissionDenied(Self.deniedMessage(SamPermissions.shared.reason(.screenRecording)))
            openTextExtractor()
            return
        }
        toast.hide()
        state = .selecting
        let displays = Task {
            try Task.checkCancellation()
            return try await Self.captureDisplays()
        }
        let selector = TextRegionSelector()
        self.selector = selector
        selector.begin(screens: selectionScreens()) { [weak self] selection, screen, previousApp in
            guard let self else { return }
            self.selector = nil
            self.state = .recognizing
            self.captureTask = Task(priority: .userInitiated) {
                defer { if !Task.isCancelled { self.captureTask = nil } }
                await self.captureAndRecognize(selection: selection, screen: screen, previousApp: previousApp,
                                               prepared: (try? await displays.value) ?? [])
            }
        } cancellation: { [weak self] in
            self?.selector = nil
            displays.cancel()
            self?.state = .idle
        }
    }

    func prewarm() {
        if DemoMode.blocks("text-extractor.prewarm") { return }
        guard !didPrewarm else { return }
        didPrewarm = true
        let settings = settings
        // One task per level, so a Fast capture never waits for the much slower Accurate warmup.
        let fast: Task<Void, Never>? = settings.speed == .fast
            ? Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled, Self.recognitionLevel(settings) == .fast else { return }
                Self.prewarmRecognition(level: .fast, settings: settings)
            }
            : nil
        fastWarmupTask = fast
        accurateWarmupTask = Task.detached(priority: .userInitiated) {
            await fast?.value
            guard !Task.isCancelled else { return }
            Self.prewarmRecognition(level: .accurate, settings: settings)
        }
    }

    /// The tool was turned off: an open selection closes, and the next turn on warms up again.
    func stop() {
        selector?.cancel()
        captureTask?.cancel()
        captureTask = nil
        if state == .recognizing { state = .idle }
        toast.hide()
        fastWarmupTask?.cancel()
        accurateWarmupTask?.cancel()
        fastWarmupTask = nil
        accurateWarmupTask = nil
        didPrewarm = false
    }

    func dismissFailure() {
        if case .failed = state { state = .idle }
    }

    func record(_ text: String, createdAt: Date = Date()) {
        guard settings.keepHistory else { return }
        let extraction = TextExtraction(text: text, createdAt: createdAt)
        history.insert(extraction, at: 0)
        history = Array(history.prefix(maximumHistoryCount))
        saveHistory()
    }

    func copy(_ extraction: TextExtraction) {
        if !DemoMode.blocks("text-extractor.clipboard") {
            pasteboard.clearContents()
            pasteboard.setString(extraction.text, forType: .string)
        }
        state = .copied(extraction.text)
    }

    func finishRecognition(_ text: String) {
        if !DemoMode.blocks("text-extractor.clipboard") {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        record(text)
        state = .copied(text)
    }

    func remove(_ id: UUID, undoManager: UndoManager? = nil) {
        removeExtractions([id], undoManager: undoManager, actionName: "Delete Extraction")
    }

    func clearHistory(undoManager: UndoManager? = nil) {
        removeExtractions(Set(history.map(\.id)), undoManager: undoManager, actionName: "Clear Extractions")
    }

    private func removeExtractions(_ ids: Set<UUID>, undoManager: UndoManager?, actionName: String) {
        let entries = history.enumerated().filter { ids.contains($0.element.id) }
        guard !entries.isEmpty else { return }
        let remainingCount = history.count - entries.count
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.restoreExtractions(entries, remainingCount: remainingCount, undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        history.removeAll { ids.contains($0.id) }
        saveHistory()
    }

    private func restoreExtractions(_ entries: [(offset: Int, element: TextExtraction)], remainingCount: Int, undoManager: UndoManager?, actionName: String) {
        let existing = Set(history.map(\.id))
        let missing = entries.filter { !existing.contains($0.element.id) }
        guard !missing.isEmpty else { return }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.removeExtractions(Set(missing.map { $0.element.id }), undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        let newerCount = max(0, history.count - remainingCount)
        for entry in missing { history.insert(entry.element, at: min(entry.offset + newerCount, history.count)) }
        saveHistory()
    }

    private static func requestScreenCapturePermission() -> ScreenCapturePermissionDecision {
        let firstAsk = SamPermissions.shared.access(.screenRecording) == .notAsked
        // The macOS prompt is the only ask; no app dialog before it.
        let answer = SamPermissions.shared.request(.screenRecording) { true }
        // The first macOS prompt answers no while it is still on screen; the blocked banner waits for a later press.
        return firstAsk && answer == .denied ? .cancelled : answer
    }

    private static func captureDisplays() async throws -> [SCDisplay] {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
    }

    static func selectedDisplay<Display>(
        in prepared: [Display], matching matches: (Display) -> Bool, refresh: () async throws -> [Display]
    ) async rethrows -> Display? {
        if let display = prepared.first(where: matches) { return display }
        return try await refresh().first(where: matches)
    }

    private func captureAndRecognize(selection: CGRect, screen: NSScreen, previousApp: NSRunningApplication?,
                                     prepared: [SCDisplay]) async {
        do {
            try Task.checkCancellation()
            guard let displayID = screen.displayID,
                  let display = try await Self.selectedDisplay(
                    in: prepared, matching: { $0.displayID == displayID }, refresh: Self.captureDisplays
                  )
            else { throw ExtractorError.displayUnavailable }

            try Task.checkCancellation()
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let localRect = Self.captureRect(selection: selection, screenFrame: screen.frame)
            guard localRect.width >= 3, localRect.height >= 3 else {
                throw ExtractorError.invalidSelection
            }
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = localRect
            configuration.width = max(1, Int((localRect.width * screen.backingScaleFactor).rounded()))
            configuration.height = max(1, Int((localRect.height * screen.backingScaleFactor).rounded()))
            configuration.scalesToFit = false
            configuration.showsCursor = false
            configuration.colorSpaceName = CGColorSpace.sRGB
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            try Task.checkCancellation()
            // Handed back only now: reactivating the app earlier can reshow its panels inside the image.
            TextRegionSelector.returnActivation(to: previousApp)
            // Shown only after the capture, so it can never appear in the image.
            toast.show(copied: false, below: selection, on: screen)
            let text = try await recognize(image, sourceScale: screen.backingScaleFactor)
            try Task.checkCancellation()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fail("No text was found. The clipboard was not changed.")
                return
            }
            finishRecognition(text)
            toast.show(copied: true, below: selection, on: screen)
        } catch {
            guard !Task.isCancelled else { return }
            fail(error.localizedDescription)
        }
    }

    func recognize(_ image: CGImage, sourceScale: CGFloat = 2) async throws -> String {
        let settings = settings
        let fastWarmup = fastWarmupTask
        let accurateWarmup = accurateWarmupTask
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) {
            let level = Self.recognitionLevel(settings)
            await (level == .accurate ? accurateWarmup : fastWarmup)?.value
            try Task.checkCancellation()
            let lowDensity = sourceScale < 2
            let recognitionImage = lowDensity
                ? Self.enhancedImageForRecognition(image, sourceScale: sourceScale) ?? image
                : image

            func recognize(level: VNRequestTextRecognitionLevel) throws -> String {
                try Task.checkCancellation()
                let textRequest = Self.textRecognitionRequest(level: level, settings: settings, lowDensity: lowDensity)
                let barcodeRequest = settings.detectCodes ? VNDetectBarcodesRequest() : nil
                let requests: [VNRequest] = [textRequest] + (barcodeRequest.map { [$0] } ?? [])
                let handler = VNImageRequestHandler(cgImage: recognitionImage, options: [:])
                try handler.perform(requests)
                try Task.checkCancellation()
                let codes = (barcodeRequest?.results ?? []).filter { $0.payloadStringValue?.isEmpty == false }
                // OCR reads noise inside a code's modules; only text outside every code counts.
                let observations = (textRequest.results ?? [])
                    .filter { line in !codes.contains { $0.boundingBox.contains(CGPoint(x: line.boundingBox.midX, y: line.boundingBox.midY)) } }
                let text = Self.readingOrder(observations, bounds: \.boundingBox)
                    .compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                return Self.extractedText(text, codePayload: codes.first?.payloadStringValue)
            }

            // Drain Vision's temporary objects before a possible second pass.
            let result = try autoreleasepool { try recognize(level: level) }
            guard result.isEmpty, level == .fast else { return result }
            await accurateWarmup?.value
            return try autoreleasepool { try recognize(level: .accurate) }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    // Anchor each row to its highest fragment. Pairwise vertical tolerance isn't transitive.
    nonisolated static func readingOrder<Line>(_ lines: [Line], bounds: (Line) -> CGRect) -> [Line] {
        var ordered = lines.sorted { bounds($0).midY > bounds($1).midY }
        var start = 0
        while start < ordered.count {
            let anchor = bounds(ordered[start])
            var end = start + 1
            while end < ordered.count {
                let next = bounds(ordered[end])
                guard anchor.midY - next.midY < min(anchor.height, next.height) / 2 else { break }
                end += 1
            }
            ordered[start..<end].sort { bounds($0).minX < bounds($1).minX }
            start = end
        }
        return ordered
    }

    nonisolated static func extractedText(_ text: String, codePayload: String?) -> String {
        guard let codePayload, !codePayload.isEmpty, !text.contains(codePayload) else { return text }
        return text.isEmpty ? codePayload : text + "\n" + codePayload
    }

    nonisolated static func captureRect(selection: CGRect, screenFrame: CGRect) -> CGRect {
        let local = CGRect(
            x: selection.minX - screenFrame.minX,
            y: screenFrame.maxY - selection.maxY,
            width: selection.width,
            height: selection.height
        )
        return local.intersection(CGRect(origin: .zero, size: screenFrame.size)).integral
    }

    private nonisolated static let fastRecognitionLanguages: [String] = loadSupportedRecognitionLanguages(level: .fast)
    private nonisolated static let accurateRecognitionLanguages: [String] = loadSupportedRecognitionLanguages(level: .accurate)
    // Each selection has different pixels. Keep the context, but discard the intermediate upscale buffers.
    private nonisolated static let recognitionContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    private nonisolated static func loadSupportedRecognitionLanguages(level: VNRequestTextRecognitionLevel) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        return (try? request.supportedRecognitionLanguages()) ?? []
    }

    private nonisolated static func supportedRecognitionLanguages(level: VNRequestTextRecognitionLevel) -> [String] {
        level == .fast ? fastRecognitionLanguages : accurateRecognitionLanguages
    }

    /// Preferred languages that recognition skips at the chosen quality. The first call asks Vision, so keep it off main.
    nonisolated static func unsupportedLanguages(_ settings: TextExtractorSettings, supported: [String]? = nil) -> [String] {
        let supported = supported ?? supportedRecognitionLanguages(level: settings.speed == .accurate ? .accurate : .fast)
        return settings.preferredLanguages.filter { !supported.contains($0) }
    }

    /// Fast cannot detect the language and drops accents without one it can read, so only Accurate runs then.
    /// The first call with languages asks Vision, so keep it off main.
    nonisolated static func recognitionLevel(
        _ settings: TextExtractorSettings, fastLanguages: [String]? = nil
    ) -> VNRequestTextRecognitionLevel {
        guard settings.speed == .fast, !settings.preferredLanguages.isEmpty else { return .accurate }
        let supported = fastLanguages ?? supportedRecognitionLanguages(level: .fast)
        return settings.preferredLanguages.contains(where: supported.contains) ? .fast : .accurate
    }

    nonisolated static func textRecognitionRequest(
        level: VNRequestTextRecognitionLevel,
        settings: TextExtractorSettings,
        lowDensity: Bool
    ) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = settings.languageCorrection
        if lowDensity {
            request.minimumTextHeight = 0
            if let newest = VNRecognizeTextRequest.supportedRevisions.max() {
                request.revision = newest
            }
        }
        let supported = supportedRecognitionLanguages(level: level)
        let languages = settings.preferredLanguages.filter(supported.contains)
        request.automaticallyDetectsLanguage = languages.isEmpty
        if !languages.isEmpty { request.recognitionLanguages = languages }
        return request
    }

    private nonisolated static func prewarmRecognition(level: VNRequestTextRecognitionLevel, settings: TextExtractorSettings) {
        _ = supportedRecognitionLanguages(level: level)
        guard let image = prewarmImage() else { return }
        let text = textRecognitionRequest(level: level, settings: settings, lowDensity: false)
        let barcode = settings.detectCodes && level == recognitionLevel(settings) ? VNDetectBarcodesRequest() : nil
        let requests: [VNRequest] = [text] + (barcode.map { [$0] } ?? [])
        try? VNImageRequestHandler(cgImage: image).perform(requests)
    }

    nonisolated static func prewarmImage() -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: 512,
            height: 128,
            bitsPerComponent: 8,
            bytesPerRow: 512,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 128))
        let attributes = [
            kCTFontAttributeName: CTFontCreateWithName("Helvetica-Bold" as CFString, 42, nil),
            kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1),
        ] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, "MacPowerToys warmup 123" as CFString, attributes) else { return nil }
        context.textPosition = CGPoint(x: 18, y: 42)
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
        return context.makeImage()
    }

    nonisolated static func enhancedImageForRecognition(_ image: CGImage, sourceScale: CGFloat) -> CGImage? {
        guard sourceScale > 0, sourceScale < 2 else { return nil }
        let scale = max(1, 3 / sourceScale)
        let input = CIImage(cgImage: image)
        guard let lanczos = CIFilter(name: "CILanczosScaleTransform") else { return nil }
        lanczos.setValue(input, forKey: kCIInputImageKey)
        lanczos.setValue(scale, forKey: kCIInputScaleKey)
        lanczos.setValue(1, forKey: kCIInputAspectRatioKey)
        guard var output = lanczos.outputImage else { return nil }
        if let contrast = CIFilter(name: "CIColorControls") {
            contrast.setValue(output, forKey: kCIInputImageKey)
            contrast.setValue(1.1, forKey: kCIInputContrastKey)
            output = contrast.outputImage ?? output
        }
        if let unsharp = CIFilter(name: "CIUnsharpMask") {
            unsharp.setValue(output, forKey: kCIInputImageKey)
            unsharp.setValue(1.6, forKey: kCIInputRadiusKey)
            unsharp.setValue(0.7, forKey: kCIInputIntensityKey)
            output = unsharp.outputImage ?? output
        }
        return recognitionContext.createCGImage(output, from: output.extent)
    }

    private func fail(_ message: String) {
        toast.hide()
        state = .failed(message)
        openTextExtractor()
    }

    private func saveSettings() {
        defaults.set(try? JSONEncoder().encode(settings), forKey: settingsKey)
    }

    private func saveHistory() {
        defaults.set(try? JSONEncoder().encode(history), forKey: historyKey)
    }
}

extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

private enum ExtractorError: LocalizedError {
    case displayUnavailable
    case invalidSelection

    var errorDescription: String? {
        switch self {
        case .displayUnavailable: "The selected display is no longer available."
        case .invalidSelection: "Select a larger region and try again."
        }
    }
}

@MainActor
private final class TextRegionSelector {
    private var panels: [NSPanel] = []
    private var completion: ((CGRect, NSScreen, NSRunningApplication?) -> Void)?
    private var cancellation: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var previousApp: NSRunningApplication?

    func begin(screens: [NSScreen], completion: @escaping (CGRect, NSScreen, NSRunningApplication?) -> Void, cancellation: @escaping () -> Void) {
        self.completion = completion
        self.cancellation = cancellation
        // AppKit hides these panels on deactivation without ending the session, and a display change leaves stale frames.
        observers = [NSApplication.didResignActiveNotification, NSApplication.didChangeScreenParametersNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }
        }
        panels = screens.map { screen in
            let panel = TextRegionSelectionPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.sharingType = .none
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = TextRegionSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size)) { [weak self] rect in
                let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
                self?.finish(global, screen: screen)
            } cancellation: { [weak self] in self?.cancel() }
            panel.orderFront(nil)
            panel.makeFirstResponder(panel.contentView)
            return panel
        }
        guard !panels.isEmpty else { return }
        let pointer = NSEvent.mouseLocation
        let activeIndex = screens.firstIndex { $0.frame.contains(pointer) } ?? 0
        if panels.indices.contains(activeIndex) { panels[activeIndex].makeKey() }
        previousApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func finish(_ rect: CGRect, screen: NSScreen) {
        let app = previousApp
        previousApp = nil
        close()
        completion?(rect, screen, app)
        completion = nil
        cancellation = nil
    }

    func cancel() {
        close()
        cancellation?()
        completion = nil
        cancellation = nil
    }

    private func close() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        panels.forEach { $0.close() }
        panels.removeAll()
        Self.returnActivation(to: previousApp)
        previousApp = nil
    }

    // The overlay took the keys only for Escape; the next paste or keystroke belongs to the user's app.
    static func returnActivation(to app: NSRunningApplication?) {
        guard NSApp.isActive, let app, !app.isTerminated else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }
}

@MainActor
private final class TextExtractorToast {
    private static let copiedDuration: Duration = .seconds(1)
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(copied: Bool, below selection: CGRect, on screen: NSScreen) {
        hideTask?.cancel()
        let host = NSHostingView(rootView: copied ? SamToast("Copied") : SamToast("Recognizing text…", systemImage: "text.viewfinder"))
        let size = host.fittingSize
        let visible = screen.visibleFrame
        let origin = CGPoint(x: min(max(selection.midX - size.width / 2, visible.minX), visible.maxX - size.width),
                             y: max(selection.minY - size.height, visible.minY))
        let panel = panel ?? Self.makePanel()
        self.panel = panel
        panel.contentView = host
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        guard copied else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.copiedDuration)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }
}

private final class TextRegionSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum TextSelectionCursor {
    static let cursor: NSCursor = {
        let size = NSSize(width: 36, height: 36)
        let image = NSImage(size: size)
        image.lockFocus()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: 18))
        path.line(to: NSPoint(x: 13, y: 18))
        path.move(to: NSPoint(x: 23, y: 18))
        path.line(to: NSPoint(x: 36, y: 18))
        path.move(to: NSPoint(x: 18, y: 0))
        path.line(to: NSPoint(x: 18, y: 13))
        path.move(to: NSPoint(x: 18, y: 23))
        path.line(to: NSPoint(x: 18, y: 36))
        path.lineCapStyle = .round
        NSColor.black.withAlphaComponent(0.78).setStroke()
        path.lineWidth = 4
        path.stroke()
        NSColor.white.setStroke()
        path.lineWidth = 2
        path.stroke()
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 18, y: 18))
    }()
}

private final class TextRegionSelectionView: NSView {
    private let completion: (CGRect) -> Void
    private let cancellation: () -> Void
    private var start: CGPoint?
    private var lastPoint: CGPoint?
    private var shiftWasDownAtMouseDown = false
    private var selection = CGRect.zero

    init(frame: CGRect, completion: @escaping (CGRect) -> Void, cancellation: @escaping () -> Void) {
        self.completion = completion
        self.cancellation = cancellation
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: TextSelectionCursor.cursor)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.2).setFill()
        bounds.fill()
        guard !selection.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        NSColor.clear.setFill()
        selection.fill(using: .copy)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(rect: selection)
        outline.lineWidth = 2
        outline.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        lastPoint = start
        shiftWasDownAtMouseDown = event.modifierFlags.contains(.shift)
        selection = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !shiftWasDownAtMouseDown, event.modifierFlags.contains(.shift), !selection.isEmpty, let lastPoint {
            selection = selection.offsetBy(dx: point.x - lastPoint.x, dy: point.y - lastPoint.y)
        } else {
            selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
        }
        lastPoint = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        selection.width >= 3 && selection.height >= 3 ? completion(selection) : cancellation()
    }

    override func keyDown(with event: NSEvent) {
        event.keyCode == 53 ? cancellation() : super.keyDown(with: event)
    }
}

#if MPT_DEMO
extension TextExtractorService {
    func demoSeed(_ extractions: [TextExtraction]) {
        history = extractions
        state = .idle
    }

    func demoCapture(_ text: String) {
        history.insert(TextExtraction(text: text), at: 0)
        state = .copied(text)
    }

    func demoDeny() { state = .permissionDenied(Self.deniedMessage(.notAllowed)) }
}
#endif
