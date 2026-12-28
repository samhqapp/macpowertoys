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
        let service = last ?? TextExtractorService(
            historyURL: AppDataLocation.directory.appendingPathComponent("text-extractor-history.json"))
        current = service
        last = service
        return service
    }

    static func disable() {
        current?.stop()
        current = nil
    }

    private(set) var state: TextExtractorState = .idle
    /// Newest first.
    private(set) var history: [TextExtraction] = [] { didSet { historyBytes = TextHistoryRetention.bytes(history) } }
    private(set) var historyBytes = 0
    /// The newest text while Keep history is off. It is never saved.
    private var unsaved: TextExtraction?
    var lastText: TextExtraction? { unsaved ?? history.first }
    /// The text whose full view the tool page shows.
    var openedText: TextExtraction?
    /// The text that was just deleted, for the few seconds that Undo is offered.
    private(set) var removed: Removal?
    var settings: TextExtractorSettings {
        didSet {
            saveSettings()
            if settings.retentionDays != oldValue.retentionDays { saveHistory() }
        }
    }

    typealias Removal = (entries: [(offset: Int, element: TextExtraction)], remainingCount: Int)

    private let settingsKey = "text-extractor.settings.v1"
    /// Older versions kept the history in the preferences.
    private let legacyHistoryKey = "text-extractor.history.v1"
    private let historyURL: URL?
    private let historyWriter = OrderedAtomicFileWriter()
    private var historyRevision = 0
    private var isHistoryLoaded = false
    @ObservationIgnored private var historyLoad: Task<Void, Never>?
    @ObservationIgnored private var historySave: Task<Void, any Error>?
    @ObservationIgnored private var removedExpiry: Task<Void, Never>?
    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    private let screenCapturePermission: () -> ScreenCapturePermissionDecision
    private let openTextExtractor: () -> Void
    private let freezeScreens: ([NSScreen], CGPoint) async throws -> [FrozenScreen]
    private var selector: TextRegionSelector?
    @ObservationIgnored private(set) var captureTask: Task<Void, Never>?
    private var fastWarmupTask: Task<Void, Never>?
    private var accurateWarmupTask: Task<Void, Never>?
    private var didPrewarm = false
    private let card = TextResultCard()

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Without a `historyURL` the history stays in memory.
    init(
        defaults: UserDefaults = .standard,
        historyURL: URL? = nil,
        pasteboard: NSPasteboard = .general,
        screenCapturePermission: (() -> ScreenCapturePermissionDecision)? = nil,
        openTextExtractor: (() -> Void)? = nil,
        freezeScreens: @escaping ([NSScreen], CGPoint) async throws -> [FrozenScreen] = { try await TextExtractorService.freeze($0, pointer: $1) }
    ) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.freezeScreens = freezeScreens
        self.screenCapturePermission = screenCapturePermission ?? Self.requestScreenCapturePermission
        self.openTextExtractor = openTextExtractor ?? {
            ToolActionRouter.shared.execute(ToolActionRequest(action: .textExtractorOpen))
        }
        settings = defaults.data(forKey: settingsKey)
            .flatMap { try? JSONDecoder().decode(TextExtractorSettings.self, from: $0) }
            ?? TextExtractorSettings()
        self.historyURL = historyURL
        if let historyURL { historyLoad = Task { [weak self] in await self?.loadHistory(from: historyURL) } }
        observers.append(NotificationCenter.default.addObserver(forName: .toolActionRequested, object: nil, queue: .main) { [weak self] note in
            guard let self, let action = note.object as? ToolActionID, action == .textExtractorCapture else { return }
            MainActor.assumeIsolated { self.begin() }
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
        if state == .selecting { return cancelSelection() }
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
        card.hide(animated: false)
        state = .selecting
        let selector = TextRegionSelector()
        self.selector = selector
        let screens = NSScreen.screens
        let pointer = NSEvent.mouseLocation
        let layout = screens.map { ($0.displayID, $0.frame, $0.backingScaleFactor) }
        let menus = DiagnosticsMenuPanels.shared
        captureTask = selector.capture { [freezeScreens] in
            try await menus.dismissForTextCapture()
            try Task.checkCancellation()
            return try await freezeScreens(screens, pointer)
        } ready: { [weak self, weak selector] result in
            guard let self, let selector else { return }
            captureTask = nil
            guard !menus.hasVisibleMenuPanel,
                  layout.elementsEqual(NSScreen.screens.map { ($0.displayID, $0.frame, $0.backingScaleFactor) }, by: ==)
            else { return selector.cancel() }
            switch result {
            case .success(let displays): select(on: displays, with: selector)
            case .failure(is CancellationError): selector.cancel()
            case .failure(let error):
                selector.cancel()
                fail(error.localizedDescription)
            }
        } cancellation: { [weak self] in
            self?.captureTask = nil
            self?.selector = nil
            self?.state = .idle
        }
    }

    private func select(on displays: [FrozenScreen], with selector: TextRegionSelector) {
        selector.begin(displays) { [weak self] image, screen in
            guard let self else { return }
            self.selector = nil
            guard let image else { return fail("Select a larger region and try again.") }
            state = .recognizing
            captureTask = Task(priority: .userInitiated) {
                defer { if !Task.isCancelled { self.captureTask = nil } }
                await self.recognize(image, on: screen)
            }
        }
    }

    private func cancelSelection() {
        guard state == .selecting else { return }
        selector?.cancel()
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
        cancelSelection()
        captureTask?.cancel()
        captureTask = nil
        if state == .recognizing { state = .idle }
        card.hide()
        fastWarmupTask?.cancel()
        accurateWarmupTask?.cancel()
        fastWarmupTask = nil
        accurateWarmupTask = nil
        didPrewarm = false
    }

    func dismissFailure() {
        if case .failed = state { state = .idle }
    }

    /// Reads the image or PDF on the clipboard, copies its text and adds it to the history.
    func extractFromClipboard() {
        extract(TextImageSource(pasteboard: pasteboard), missing: "There is no image on the clipboard.")
    }

    var canExtract: Bool { state != .selecting && state != .recognizing }

    @discardableResult
    func extract(_ source: TextImageSource?, missing: String = "Only images and PDF files can be read.") -> Bool {
        guard canExtract else { return false }
        guard let source else {
            if !DemoMode.blocks("text-extractor.capture") { state = .failed(missing) }
            return false
        }
        return extractDrop(missing: missing) { source }
    }

    /// Reserve the extraction before returning to the drag source, even if loading the file takes time.
    func extractDrop(missing: String = "Only images and PDF files can be read.",
                     load: @escaping @MainActor () async -> TextImageSource?) -> Bool {
        guard canExtract, !DemoMode.blocks("text-extractor.capture") else { return false }
        card.hide()
        state = .recognizing
        captureTask = Task(priority: .userInitiated) {
            defer { if !Task.isCancelled { captureTask = nil } }
            do {
                try Task.checkCancellation()
                let loaded = await load()
                try Task.checkCancellation()
                guard let source = loaded else { state = .failed(missing); return }
                var texts: [String] = []
                for page in await source.pages() {
                    guard let image = await page.image() else { continue }
                    try Task.checkCancellation()
                    // A small picture gets the same help as a capture from a 1x display.
                    let recognized = try await recognizeText(image, sourceScale: image.width * image.height < 2_000_000 ? 1 : 2)
                    texts.append(recognized.formatted(settings.lineBreaks))
                }
                try Task.checkCancellation()
                let text = texts.filter { !$0.isEmpty }.joined(separator: "\n\n")
                if texts.isEmpty { state = .failed(missing) }
                else if text.isEmpty { state = .failed(Self.nothingFound) }
                else { finishRecognition(text) }
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error.localizedDescription)
            }
        }
        return true
    }

    @discardableResult
    func record(_ text: String, createdAt: Date = Date()) -> TextExtraction {
        let extraction = TextExtraction(text: text, createdAt: createdAt)
        guard settings.keepHistory else {
            unsaved = extraction
            return extraction
        }
        unsaved = nil
        history.insert(extraction, at: 0)
        saveHistory()
        return extraction
    }

    func copy(_ extraction: TextExtraction) { copy(extraction.text) }

    /// `finishes` marks the capture's own result. Any other copy leaves a running capture's state alone: that state
    /// is all that keeps a second capture from starting beside it, and turning the tool off cancels only one.
    private func copy(_ text: String, finishes: Bool = false) {
        if !DemoMode.blocks("text-extractor.clipboard") {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        if finishes || (state != .selecting && state != .recognizing) { state = .copied(text) }
    }

    @discardableResult
    func finishRecognition(_ text: String) -> TextExtraction {
        copy(text, finishes: true)
        return record(text)
    }

    func extraction(_ id: UUID) -> TextExtraction? {
        unsaved?.id == id ? unsaved : history.first { $0.id == id }
    }

    /// Changes a text and copies the new version.
    func edit(_ id: UUID, text: String) {
        if unsaved?.id == id { unsaved?.text = text }
        if let index = history.firstIndex(where: { $0.id == id }) {
            history[index].text = text
            saveHistory()
        }
        copy(text)
    }

    /// Pinning is a request to keep the text, so it also saves one that Keep history left out.
    func togglePin(_ id: UUID) {
        if var extraction = unsaved, extraction.id == id {
            extraction.isPinned = true
            unsaved = nil
            history.insert(extraction, at: 0)
        } else if let index = history.firstIndex(where: { $0.id == id }) {
            history[index].isPinned.toggle()
        } else { return }
        saveHistory()
    }

    func remove(_ id: UUID, undoManager: UndoManager? = nil) {
        if unsaved?.id == id { unsaved = nil }
        let entries = history.enumerated().filter { $0.element.id == id }.map { (offset: $0.offset, element: $0.element) }
        guard !entries.isEmpty else { return }
        removeExtractions([id], undoManager: undoManager, actionName: "Delete Extraction")
        removed = (entries, history.count)
        removedExpiry?.cancel()
        removedExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.removed = nil }
        }
    }

    func undoRemove() {
        guard let removed else { return }
        self.removed = nil
        restoreExtractions(removed.entries, remainingCount: removed.remainingCount, undoManager: nil, actionName: "")
    }

    func clearHistory(undoManager: UndoManager? = nil) {
        unsaved = nil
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

    /// A picture of every display, all taken at once. A display that cannot be captured is left out, unless the pointer is on it.
    static func freeze(_ screens: [NSScreen], pointer: CGPoint) async throws -> [FrozenScreen] {
        let frames = screens.map(\.frame)
        let displays = try await captureDisplays()
        try Task.checkCancellation()
        let pictures = try await FrozenScreen.pictures(frames: frames, pointer: pointer) { index in
            try await freeze(screens[index], in: displays)
        } onFailure: { error in
            LogManager.shared.error("A display could not be captured: \(error.localizedDescription)", source: "TextExtractor")
        }
        let currentPointer = NSEvent.mouseLocation
        guard pictures.contains(where: { frames[$0.0].contains(currentPointer) }) else { throw DisplayUnavailable() }
        return pictures.map { FrozenScreen(screen: screens[$0.0], image: $0.1) }
    }

    private static func freeze(_ screen: NSScreen, in displays: [SCDisplay]) async throws -> CGImage {
        guard let displayID = screen.displayID,
              let display = try await selectedDisplay(in: displays, matching: { $0.displayID == displayID }, refresh: captureDisplays)
        else { throw DisplayUnavailable() }
        try Task.checkCancellation()
        let configuration = SCStreamConfiguration()
        configuration.width = Int((screen.frame.width * screen.backingScaleFactor).rounded())
        configuration.height = Int((screen.frame.height * screen.backingScaleFactor).rounded())
        configuration.showsCursor = false
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private func recognize(_ image: CGImage, on screen: NSScreen) async {
        do {
            // Shown only when the text takes a moment.
            let waiting = card.showRecognizing(on: screen)
            defer { waiting.cancel() }
            let recognized = try await recognizeText(image, sourceScale: screen.backingScaleFactor)
            try Task.checkCancellation()
            let text = recognized.formatted(settings.lineBreaks)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fail(Self.nothingFound)
                return
            }
            card.show(finishRecognition(text), recognized: recognized, lineBreaks: settings.lineBreaks, service: self, on: screen)
        } catch {
            guard !Task.isCancelled else { return }
            fail(error.localizedDescription)
        }
    }

    private static let nothingFound = "No text was found. The clipboard was not changed."

    func recognizeText(_ image: CGImage, sourceScale: CGFloat = 2) async throws -> RecognizedText {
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

            let size = CGSize(width: recognitionImage.width, height: recognitionImage.height)

            func recognize(level: VNRequestTextRecognitionLevel) throws -> RecognizedText {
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
                return RecognizedText(fragments: observations.flatMap { Self.fragments(of: $0, imageSize: size) },
                                      codePayload: codes.first?.payloadStringValue)
            }

            // Drain Vision's temporary objects before a possible second pass.
            let result = try autoreleasepool { try recognize(level: level) }
            guard result.fragments.isEmpty, result.codePayload == nil, level == .fast else { return result }
            await accurateWarmup?.value
            return try autoreleasepool { try recognize(level: .accurate) }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Vision joins neighbor columns into one line when they are close, so a line is split where a gap between two
    /// words is wider than two characters.
    private nonisolated static func fragments(of line: VNRecognizedTextObservation, imageSize: CGSize) -> [TextFragment] {
        guard let candidate = line.topCandidates(1).first else { return [] }
        let text = candidate.string
        func pixels(_ box: CGRect) -> CGRect { VNImageRectForNormalizedRect(box, Int(imageSize.width), Int(imageSize.height)) }
        let whole = pixels(line.boundingBox)
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count > 1 else { return [TextFragment(text: text, bounds: whole)] }
        let widest = 2 * whole.width / CGFloat(text.count)
        var parts: [(range: Range<String.Index>, bounds: CGRect)] = []
        for word in words {
            guard let box = try? candidate.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox else {
                return [TextFragment(text: text, bounds: whole)]
            }
            let bounds = pixels(box)
            if let last = parts.last, bounds.minX - last.bounds.maxX <= widest {
                parts[parts.count - 1] = (last.range.lowerBound..<word.endIndex, last.bounds.union(bounds))
            } else {
                parts.append((word.startIndex..<word.endIndex, bounds))
            }
        }
        return parts.count == 1 ? [TextFragment(text: text, bounds: whole)]
            : parts.map { TextFragment(text: String(text[$0.range]), bounds: $0.bounds) }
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

    /// Every language Accurate can read, the ones this Mac uses first, then by name. The first call asks Vision, so keep it off main.
    nonisolated static let languages: [TextLanguage] = {
        let used = Locale.preferredLanguages.map { Locale(identifier: $0).language.languageCode }
        func rank(_ language: TextLanguage) -> Int { used.firstIndex(of: Locale(identifier: language.code).language.languageCode) ?? .max }
        return accurateRecognitionLanguages.map { code in
            TextLanguage(code: code, name: Locale.current.localizedString(forIdentifier: code) ?? code,
                         worksInFast: fastRecognitionLanguages.contains(code))
        }.sorted {
            let first = rank($0), second = rank($1)
            return first == second ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : first < second
        }
    }()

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
        card.hide()
        state = .failed(message)
        openTextExtractor()
    }

    private func saveSettings() {
        defaults.set(try? JSONEncoder().encode(settings), forKey: settingsKey)
    }

    private func loadHistory(from url: URL) async {
        let legacy = defaults.data(forKey: legacyHistoryKey)
        // Nil when the file is there but cannot be read, so nothing writes over it.
        let loaded: [TextExtraction]? = await Task.detached(priority: .userInitiated) {
            func decode(_ data: Data) -> [TextExtraction]? { try? JSONDecoder().decode([TextExtraction].self, from: data) }
            guard FileManager.default.fileExists(atPath: url.path) else { return legacy.flatMap(decode) ?? [] }
            guard let data = try? Data(contentsOf: url) else { return nil }
            if let history = decode(data) { return history }
            let damaged = url.deletingPathExtension().appendingPathExtension("damaged.json")
            try? FileManager.default.removeItem(at: damaged)
            return (try? FileManager.default.moveItem(at: url, to: damaged)) == nil ? nil : []
        }.value
        guard let loaded else {
            LogManager.shared.error("The saved texts could not be read. New texts are kept until the app quits.", source: "TextExtractor")
            return
        }
        isHistoryLoaded = true
        let kept = TextHistoryRetention.kept(history + loaded, days: settings.retentionDays)
        let isChanged = legacy != nil || kept.map(\.id) != loaded.map(\.id)
        history = kept
        if isChanged { saveHistory() }
    }

    /// Drops texts past the time limit when a page or panel opens, for an app that runs for weeks.
    func removeExpired() {
        if TextHistoryRetention.kept(history, days: settings.retentionDays).count != history.count { saveHistory() }
    }

    // shortcut: every change writes the whole file (usually under 1 MB); move to one file per day if that gets slow.
    private func saveHistory() {
        history = TextHistoryRetention.kept(history, days: settings.retentionDays)
        guard let historyURL, isHistoryLoaded else { return }
        historyRevision += 1
        historySave = Task.detached(priority: .userInitiated) { [history, historyRevision, historyWriter, weak self] in
            do {
                try await historyWriter.write(JSONEncoder().encode(history), revision: historyRevision, to: historyURL)
                await self?.forgetLegacyHistory()
            } catch {
                await LogManager.shared.error("Could not save the texts: \(error.localizedDescription)", source: "TextExtractor")
                throw error
            }
        }
    }

    private func forgetLegacyHistory() {
        if defaults.object(forKey: legacyHistoryKey) != nil { defaults.removeObject(forKey: legacyHistoryKey) }
    }

    /// Waits until the saved history is read and the newest change is on disk.
    func flushHistory() async throws {
        await historyLoad?.value
        try await historySave?.value
    }
}

nonisolated struct TextLanguage: Identifiable, Sendable {
    let code: String
    let name: String
    let worksInFast: Bool
    var id: String { code }
}

extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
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
        if let screen = NSScreen.main {
            card.show(history[0], recognized: RecognizedText(fragments: [TextFragment(text: text, bounds: CGRect(x: 0, y: 0, width: 400, height: 16))]),
                      lineBreaks: .keep, service: self, on: screen)
        }
    }

    func demoDeny() { state = .permissionDenied(Self.deniedMessage(.notAllowed)) }
}
#endif
