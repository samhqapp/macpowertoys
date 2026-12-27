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
    private let selectionScreens: () -> [NSScreen]
    private var selector: TextRegionSelector?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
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
        self.historyURL = historyURL
        if let historyURL { historyLoad = Task { [weak self] in await self?.loadHistory(from: historyURL) } }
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
        card.hide()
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
            // Shown only after the capture, so it can never appear in the image, and only when the text takes a moment.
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

final class TextRegionSelectionView: NSView {
    private static let cornerRadius: CGFloat = 6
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
        let radius = min(Self.cornerRadius, selection.width / 2, selection.height / 2)
        let outline = NSBezierPath(roundedRect: selection, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .copy
        NSColor.clear.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.controlAccentColor.setStroke()
        outline.lineWidth = 2
        outline.stroke()
        drawSize()
    }

    /// The selection's size in points, under its bottom right corner, or above that corner at the screen's edge.
    private func drawSize() {
        let size = NSAttributedString(string: "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: SamLinearMetrics.caption, weight: .medium),
            .foregroundColor: NSColor(SamLinearColor.ink),
        ])
        let text = size.size()
        let gap = SamLinearSpace.small
        var pill = CGRect(x: 0, y: 0, width: (text.width + 2 * SamLinearSpace.row).rounded(.up), height: (text.height + gap).rounded(.up))
        pill.origin = CGPoint(x: max(selection.maxX - pill.width, bounds.minX + gap), y: selection.minY - gap - pill.height)
        if pill.minY < bounds.minY + gap { pill.origin.y = selection.minY + gap }
        let shape = NSBezierPath(roundedRect: pill, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        NSColor(SamLinearColor.fillGroup).setFill()
        shape.fill()
        size.draw(at: CGPoint(x: pill.midX - text.width / 2, y: pill.midY - text.height / 2))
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
            let move = CGVector(dx: point.x - lastPoint.x, dy: point.y - lastPoint.y)
            selection = selection.offsetBy(dx: move.dx, dy: move.dy)
            // The fixed corner moves too, so letting go of Shift goes on resizing from the new place.
            self.start = CGPoint(x: start.x + move.dx, y: start.y + move.dy)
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
        if let screen = NSScreen.main {
            card.show(history[0], recognized: RecognizedText(fragments: [TextFragment(text: text, bounds: CGRect(x: 0, y: 0, width: 400, height: 16))]),
                      lineBreaks: .keep, service: self, on: screen)
        }
    }

    func demoDeny() { state = .permissionDenied(Self.deniedMessage(.notAllowed)) }
}
#endif
