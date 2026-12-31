import XCTest
import CoreImage
import SamPermissions
import UniformTypeIdentifiers
import Vision
@testable import powertoys

@MainActor
final class CoreModelTests: XCTestCase {
    func testLocalWebFiles() {
        for ending in ["html", "HTM", "xhtml", "xht", "shtml", "svg", "mhtml", "mht"] {
            let file = URL(fileURLWithPath: "/tmp/My page.\(ending)")
            XCTAssertTrue(OpenWithBrowsers.isWebFile(file), ending)
            #if MPT_PRO
            XCTAssertEqual(linkType(of: file), "htmlFile", ending)
            #endif
        }
        for other in ["pdf", "txt", "xml", "png", "webloc", ""] {
            XCTAssertFalse(OpenWithBrowsers.isWebFile(URL(fileURLWithPath: "/tmp/page").appendingPathExtension(other)), other)
        }
        XCTAssertFalse(OpenWithBrowsers.isWebFile(URL(string: "https://example.com/page.html")!))
        XCTAssertFalse(OpenWithBrowsers.isWebFile(URL(string: "macpowertoys://open/page.html")!))
        // Launch Services sends every ending of a type, so each one must be known here.
        for file in OpenWithFileType.all {
            guard let endings = file.type?.tags[.filenameExtension] else { continue }
            XCTAssertEqual(Set(endings), Set(file.endings), file.id)
        }
    }

    func testFileFallbackAfterDowngrade() {
        func candidates(_ current: String?, ruled: Bool = false) -> [String] {
            OpenWithBrowsers.fileCandidates(ruled: ruled, current: current, previous: "editor", fallback: "browser")
                .compactMap { $0 }
        }
        XCTAssertEqual(candidates(nil), ["editor", "browser"])
        XCTAssertEqual(candidates("new").first, "new")
        XCTAssertEqual(candidates("new", ruled: true), ["browser", "new", "editor"])
    }

    func testScreenCaptureDeniedMessageFollowsReason() {
        XCTAssertEqual(TextExtractorService.deniedMessage(.staleGrant), "macOS kept an old approval.")
        XCTAssertEqual(TextExtractorService.deniedMessage(.notAllowed), "MacPowerToys isn't allowed to record the screen yet.")
        XCTAssertEqual(TextExtractorService.deniedMessage(nil), "MacPowerToys isn't allowed to record the screen yet.")
        XCTAssertEqual(TextExtractorService.deniedMessage(.needsRelaunch),
                       "Restart MacPowerToys to finish allowing screen recording.")
    }

    func testBuiltInToolDescriptionsFitTwoHeaderLines() {
        for tool in ToolRegistry.builtInTools {
            XCTAssertLessThanOrEqual(tool.description.count, ToolRegistry.maxDescriptionLength, tool.id)
        }
    }

    func testTextExtractorSettingsAndRecognitionTitles() {
        XCTAssertEqual(TextRecognitionSpeed.allCases.map(\.title), ["Accurate", "Fast"])
        let settings = TextExtractorSettings()
        XCTAssertEqual(settings.speed, .accurate)
        XCTAssertTrue(settings.languageCorrection)
        XCTAssertTrue(settings.preferredLanguages.isEmpty)
        XCTAssertTrue(settings.detectCodes)

        let legacy = Data(#"{"speed":"accurate","languageCorrection":false,"preferredLanguages":["fr-FR"]}"#.utf8)
        let migrated = try? JSONDecoder().decode(TextExtractorSettings.self, from: legacy)
        XCTAssertEqual(migrated?.speed, .accurate)
        XCTAssertEqual(migrated?.preferredLanguages, ["fr-FR"])
        XCTAssertEqual(migrated?.detectCodes, true)
        XCTAssertEqual(migrated?.keepHistory, true)
    }

    func testTextExtractorKeepsNoNewTextWhenHistoryIsOff() {
        let suiteName = "TextExtractorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TextExtractorService(defaults: defaults)
        service.record("Before")
        service.settings.keepHistory = false
        let after = service.record("After")

        XCTAssertFalse(TextExtractorService(defaults: defaults).settings.keepHistory)
        XCTAssertEqual(service.history.map(\.text), ["Before"])
        XCTAssertEqual(service.lastText, after, "The page still shows the newest text")

        service.togglePin(after.id)
        XCTAssertEqual(service.history.map(\.text), ["After", "Before"], "A pin is a request to keep the text")
        XCTAssertTrue(service.history[0].isPinned)
    }

    func testTextExtractorPersistsAndMaintainsHistory() async throws {
        let suiteName = "TextExtractorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).json")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: file)
        }

        let service = TextExtractorService(defaults: defaults, historyURL: file)
        service.settings.detectCodes = false
        // A text that arrives before the file is read must survive the read.
        service.record("Early")
        try await service.flushHistory()
        service.record("Old", createdAt: Date(timeIntervalSinceNow: -31 * 86_400))
        XCTAssertEqual(service.history.map(\.text), ["Early"], "A text past the time limit is dropped on save")
        service.record("Late")
        service.togglePin(service.history[1].id)
        service.edit(service.history[0].id, text: "Late, edited")
        try await service.flushHistory()

        let restored = TextExtractorService(defaults: defaults, historyURL: file)
        try await restored.flushHistory()
        XCTAssertFalse(restored.settings.detectCodes)
        XCTAssertEqual(restored.history, service.history)
        XCTAssertEqual(restored.history.map(\.text), ["Late, edited", "Early"])
        XCTAssertEqual(restored.history.map(\.isPinned), [false, true])

        for index in 0..<60 { restored.record("Item \(index)") }
        XCTAssertEqual(restored.history.count, 62, "Only age and size limit the history")
        restored.remove(restored.history[0].id)
        XCTAssertEqual(restored.history.first?.text, "Item 58")
        restored.record("Newer")
        restored.undoRemove()
        XCTAssertEqual(restored.history.prefix(3).map(\.text), ["Newer", "Item 59", "Item 58"])
        XCTAssertNil(restored.removed)
        restored.clearHistory()
        XCTAssertTrue(restored.history.isEmpty)
        try await restored.flushHistory()
        XCTAssertEqual(try JSONDecoder().decode([TextExtraction].self, from: Data(contentsOf: file)), [])
    }

    func testTextExtractorMovesTheHistoryOutOfThePreferencesOnce() async throws {
        let suiteName = "TextExtractorMigration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).json")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: file)
        }
        let key = "text-extractor.history.v1"
        let old = [TextExtraction(text: "Saved by an older version")]
        defaults.set(try JSONEncoder().encode(old), forKey: key)

        let service = TextExtractorService(defaults: defaults, historyURL: file)
        try await service.flushHistory()

        XCTAssertEqual(service.history, old)
        XCTAssertEqual(try JSONDecoder().decode([TextExtraction].self, from: Data(contentsOf: file)), old)
        XCTAssertNil(defaults.data(forKey: key), "The old copy goes only after the file is on disk")
    }

    func testTextExtractorKeepsADamagedHistoryFile() async throws {
        let suiteName = "TextExtractorDamaged.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).json")
        let damaged = file.deletingPathExtension().appendingPathExtension("damaged.json")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            for url in [file, damaged] { try? FileManager.default.removeItem(at: url) }
        }
        try Data("not json".utf8).write(to: file)

        let service = TextExtractorService(defaults: defaults, historyURL: file)
        try await service.flushHistory()
        service.record("New")
        try await service.flushHistory()

        XCTAssertEqual(try String(contentsOf: damaged, encoding: .utf8), "not json")
        XCTAssertEqual(try JSONDecoder().decode([TextExtraction].self, from: Data(contentsOf: file)).map(\.text), ["New"])
    }

    func testQuickIconDropOpensThePanelBeforeReadingTheFile() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        // An unreadable image can fail immediately, before a hover would open the panel.
        pasteboard.clearContents()
        pasteboard.setData(Data([1]), forType: .png)
        var events: [String] = []
        let target = ImageDropTarget(canAccept: { true }, openPanel: { events.append("open") }, accept: { source in
            XCTAssertNotNil(source)
            events.append("read")
            return true
        })
        XCTAssertTrue(target.performDrop(from: pasteboard))
        XCTAssertEqual(events, ["open", "read"])
    }

    func testIconAndPanelRefuseDropsWhileLoadingOrReading() {
        let service = TextExtractorService()
        defer { service.stop() }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data([1]), forType: .png)
        var opens = 0
        let icon = ImageDropTarget(canAccept: { service.canExtract }, openPanel: { opens += 1 },
                                   accept: { service.extract($0) })

        XCTAssertTrue(service.extractDrop { .data([]) })
        XCTAssertEqual(service.state, .recognizing, "Reserve the drop before loading the provider")
        XCTAssertFalse(icon.performDrop(from: pasteboard))
        XCTAssertEqual(opens, 0)
        XCTAssertFalse(service.extractDrop { .data([]) })
        XCTAssertEqual(service.state, .recognizing)

        service.stop()
        XCTAssertTrue(icon.performDrop(from: pasteboard))
        XCTAssertEqual(opens, 1)
        XCTAssertFalse(service.extractDrop { .data([]) })
        XCTAssertFalse(service.extract(nil))
        XCTAssertEqual(service.state, .recognizing)
    }

    /// GitHub's hosted Macs are virtual machines whose system cannot read any text ("CRImageReaderError error 9") or code.
    /// Only such a machine may skip, and only when plain Vision fails there without our code. A real Mac always runs the test.
    private func skipWhereVisionCannotRead() throws {
        var isVirtual: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.hv_vmm_present", &isVirtual, &size, nil, 0) == 0, isVirtual == 1 else { return }
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([VNRecognizeTextRequest(), VNDetectBarcodesRequest()])
        } catch {
            throw XCTSkip("Vision cannot read pictures on this virtual Mac: \(error)")
        }
    }

    func testTextExtractorReadsImagesAndPDFPages() async throws {
        let suiteName = "TextExtractorImages.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            pasteboard.releaseGlobally()
        }
        let service = TextExtractorService(defaults: defaults, pasteboard: pasteboard)
        func finished() async throws {
            for _ in 0..<400 where service.state == .recognizing { try await Task.sleep(for: .milliseconds(50)) }
        }

        pasteboard.clearContents()
        pasteboard.setString("only text", forType: .string)
        service.extractFromClipboard()
        XCTAssertEqual(service.state, .failed("There is no image on the clipboard."))
        XCTAssertEqual(pasteboard.string(forType: .string), "only text")

        try skipWhereVisionCannotRead()
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        service.extractFromClipboard()
        try await finished()
        XCTAssertTrue(service.history.first?.text.contains("warmup") == true, "\(service.state)")
        XCTAssertEqual(pasteboard.string(forType: .string), service.history.first?.text)

        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 512, height: 128)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: pdf)), mediaBox: &box, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.draw(image, in: box)
            context.endPDFPage()
        }
        context.closePDF()
        let source = TextImageSource.data([pdf as Data])
        let pages = await source.pages()
        XCTAssertEqual(pages.map(\.pdfPage), [1, 2])
        service.extract(source)
        try await finished()
        XCTAssertEqual(service.history.first?.text.components(separatedBy: "warmup").count, 3, "Both pages are read")

        XCTAssertNil(TextImageSource(files: [URL(fileURLWithPath: "/tmp/notes.txt")]))
        XCTAssertNotNil(TextImageSource(files: [URL(fileURLWithPath: "/tmp/a.HEIC")]))
    }

    func testDeniedScreenCapturePermissionOpensRecoveryWithoutStartingSelection() {
        let suiteName = "TextExtractorPermissionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var openCount = 0
        let service = TextExtractorService(
            defaults: defaults,
            screenCapturePermission: { .denied },
            openTextExtractor: { openCount += 1 }
        )

        service.begin()

        guard case .permissionDenied(let message) = service.state else {
            return XCTFail("Expected the Screen Recording recovery state")
        }
        let reasonMessages = [
            TextExtractorService.deniedMessage(.staleGrant),
            TextExtractorService.deniedMessage(.needsRelaunch),
            TextExtractorService.deniedMessage(.notAllowed)
        ]
        XCTAssertTrue(reasonMessages.contains(message), message)
        XCTAssertEqual(openCount, 1)
    }

    func testCancelledScreenCapturePermissionKeepsTextExtractorIdle() {
        let suiteName = "TextExtractorPermissionCancelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var openCount = 0
        let service = TextExtractorService(
            defaults: defaults,
            screenCapturePermission: { .cancelled },
            openTextExtractor: { openCount += 1 }
        )

        service.begin()

        XCTAssertEqual(service.state, .idle)
        XCTAssertEqual(openCount, 0)
    }

    func testDeactivationDuringSelectionReturnsToIdleAndAllowsNewSelection() async {
        let suiteName = "TextExtractorSelectionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let service = TextExtractorService(
            defaults: defaults,
            screenCapturePermission: { .granted },
            openTextExtractor: {},
            freezeScreens: { _, _ in [] }
        )

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertEqual(service.state, .idle)
        XCTAssertNil(service.captureTask)

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        service.begin()
        XCTAssertEqual(service.state, .idle)

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        service.stop()
        XCTAssertEqual(service.state, .idle, "Turning the tool off closes an open selection.")
    }

    func testAScreenThatCannotBeCapturedShowsTheErrorInsteadOfAnEmptySelection() async {
        let suiteName = "TextExtractorFreezeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var openCount = 0
        let service = TextExtractorService(
            defaults: defaults,
            screenCapturePermission: { .granted },
            openTextExtractor: { openCount += 1 },
            freezeScreens: { _, _ in throw CocoaError(.fileReadUnknown) }
        )

        service.begin()
        await service.captureTask?.value

        guard case .failed = service.state else { return XCTFail("Expected a visible error, got \(service.state)") }
        XCTAssertEqual(openCount, 1)
    }

    func testLanguagesHaveNamesAndSayWhichWorkInFast() {
        let languages = TextExtractorService.languages
        XCTAssertGreaterThan(languages.count, 5)
        XCTAssertEqual(Set(languages.map(\.id)).count, languages.count)
        XCTAssertTrue(languages.contains { $0.code == "en-US" && $0.worksInFast })
        XCTAssertTrue(languages.contains { !$0.worksInFast })
        XCTAssertEqual(TextLanguageChoice.title([]), "Automatic")
        XCTAssertEqual(TextLanguageChoice.title(["en-US", "fr-FR"]), TextLanguageChoice.title(["en-US"]) + " + 1")
    }

    func testLateProgressCannotReplaceAResultOrReopenAClosedCard() async {
        let card = TextResultCard()
        let service = TextExtractorService()
        var presentations = 0
        let pending = card.scheduleProgress(wait: {
            // The timer fired, but the result reached the main actor first.
            card.model.show(TextExtraction(text: "Done"), recognized: RecognizedText(fragments: []),
                            lineBreaks: .keep, service: service)
        }, present: { presentations += 1 })
        pending.cancel()
        await pending.value
        XCTAssertEqual(presentations, 0)
        XCTAssertEqual(card.model.text, "Done")

        let closing = card.scheduleProgress(wait: { card.hide() }, present: { presentations += 1 })
        await closing.value
        XCTAssertEqual(presentations, 0)
        let active = card.scheduleProgress(wait: {}, present: { presentations += 1 })
        await active.value
        XCTAssertEqual(presentations, 1)
    }

    func testTheCardReformatsAndEditsOnlyItsOwnText() {
        let suiteName = "TextExtractorCardTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            pasteboard.releaseGlobally()
        }
        let service = TextExtractorService(defaults: defaults, pasteboard: pasteboard)
        let recognized = RecognizedText(fragments: [
            TextFragment(text: "one long line that wraps", bounds: CGRect(x: 0, y: 20, width: 240, height: 16)),
            TextFragment(text: "here", bounds: CGRect(x: 0, y: 0, width: 40, height: 16)),
        ])
        let card = TextResultCardModel()
        XCTAssertTrue(card.isRecognizing)
        card.show(service.finishRecognition(recognized.formatted(.keep)), recognized: recognized, lineBreaks: .keep, service: service)
        XCTAssertFalse(card.isRecognizing)
        XCTAssertEqual(card.note, "Copied 2 lines")

        card.cycleLineBreaks()
        XCTAssertEqual(card.lineBreaks, .join)
        XCTAssertEqual(service.history.map(\.text), ["one long line that wraps here"])
        XCTAssertEqual(pasteboard.string(forType: .string), "one long line that wraps here")
        XCTAssertEqual(service.settings.lineBreaks, .keep, "The setting for later captures stays")
        XCTAssertEqual(card.note, "Copied 1 line")

        card.beginEditing()
        card.draft = "dropped"
        card.escape()
        XCTAssertFalse(card.isEditing)
        XCTAssertEqual(card.text, "one long line that wraps here", "Escape drops the edit")
        card.beginEditing()
        card.draft = "kept"
        card.finishEditing()
        XCTAssertEqual(service.history.map(\.text), ["kept"])
        XCTAssertNil(card.recognized, "A new layout would drop the edit")
        card.togglePin()
        XCTAssertTrue(card.isPinned)
    }

    func testAToolTurnedOffAndOnKeepsTheServiceAnOpenPageShows() {
        let text = TextExtractorService.shared
        TextExtractorService.disable()
        XCTAssertTrue(TextExtractorService.shared === text, "Two services would both answer one capture.")

        let awake = AwakeService.shared
        AwakeService.disable()
        XCTAssertTrue(AwakeService.shared === awake, "A second service could keep the Mac awake with the tool off.")

        let colors = ColorPickerService.shared
        ColorPickerService.disable()
        XCTAssertTrue(ColorPickerService.shared === colors)
    }

    func testFastRunsOnlyWithALanguageItCanRead() {
        func level(_ speed: TextRecognitionSpeed, _ languages: [String]) -> VNRequestTextRecognitionLevel {
            TextExtractorService.recognitionLevel(TextExtractorSettings(speed: speed, preferredLanguages: languages),
                                                  fastLanguages: ["en-US", "fr-FR"])
        }
        XCTAssertEqual(level(.fast, []), .accurate, "Fast cannot detect the language and drops accents.")
        XCTAssertEqual(level(.fast, ["ja-JP"]), .accurate)
        XCTAssertEqual(level(.fast, ["fr-FR"]), .fast)
        XCTAssertEqual(level(.fast, ["ja-JP", "en-US"]), .fast)
        XCTAssertEqual(level(.accurate, []), .accurate)
        XCTAssertEqual(level(.accurate, ["fr-FR"]), .accurate)
    }

    func testRecognitionRequestDetectsTheLanguageOnlyWhenNoneIsUsable() {
        func request(_ languages: [String]) -> VNRecognizeTextRequest {
            TextExtractorService.textRecognitionRequest(
                level: .accurate, settings: TextExtractorSettings(preferredLanguages: languages), lowDensity: false)
        }
        for languages in [[], ["xx-XX"]] {
            XCTAssertEqual(request(languages).recognitionLevel, .accurate)
            XCTAssertTrue(request(languages).automaticallyDetectsLanguage)
        }
        XCTAssertFalse(request(["xx-XX", "fr-FR"]).automaticallyDetectsLanguage)
        XCTAssertEqual(request(["xx-XX", "fr-FR"]).recognitionLanguages, ["fr-FR"])
    }

    func testTextRecognitionKeepsAccentsWithNoLanguageSet() async throws {
        try skipWhereVisionCannotRead()
        let suiteName = "TextExtractorAccentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let service = TextExtractorService(defaults: defaults)
        let samples = [("Le garçon a mangé une crêpe à la fenêtre", ["garçon", "mangé", "crêpe", "fenêtre"]),
                       ("Die Straße führt über schöne Hügel", ["Straße", "führt", "über", "schöne", "Hügel"])]

        for speed in TextRecognitionSpeed.allCases {
            service.settings.speed = speed
            for (sample, words) in samples {
                let size = NSSize(width: 1000, height: 80)
                let image = NSImage(size: size)
                image.lockFocus()
                NSColor.white.setFill()
                NSRect(origin: .zero, size: size).fill()
                (sample as NSString).draw(at: NSPoint(x: 20, y: 20), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black,
                ])
                image.unlockFocus()
                let text = try await service.recognizeText(
                    XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))).formatted(.keep)
                for word in words {
                    XCTAssertTrue(text.precomposedStringWithCanonicalMapping.contains(word), "\(speed): \(word) in \(text)")
                }
            }
        }
    }

    func testRecognitionCopiesOnlyText() {
        let suiteName = "TextExtractorCompletionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            pasteboard.clearContents()
        }
        let service = TextExtractorService(defaults: defaults, pasteboard: pasteboard)

        service.finishRecognition("Recognized text")

        XCTAssertEqual(pasteboard.string(forType: .string), "Recognized text")
        XCTAssertNil(pasteboard.data(forType: .tiff))
        XCTAssertEqual(service.history.map(\.text), ["Recognized text"])
        XCTAssertEqual(service.state, .copied("Recognized text"))
    }

    func testTextRecognitionFallsBackFromUnsupportedLanguages() async throws {
        try skipWhereVisionCannotRead()
        let suiteName = "TextExtractorVisionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let size = NSSize(width: 760, height: 180)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        ("PowerToys 42" as NSString).draw(
            at: NSPoint(x: 28, y: 42),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 72, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
        )
        image.unlockFocus()

        let service = TextExtractorService(defaults: defaults)
        service.settings.preferredLanguages = ["xx-unsupported"]
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))

        let text = try await service.recognizeText(cgImage).formatted(.keep)

        XCTAssertTrue(text.replacingOccurrences(of: " ", with: "").contains("PowerToys42"))
    }

    func testTextRecognitionReadsQRCodePayload() async throws {
        try skipWhereVisionCannotRead()
        let suiteName = "TextExtractorQRCodeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let payload = "https://example.com/powertoys"
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        let output = try XCTUnwrap(filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)))
        let image = try XCTUnwrap(CIContext().createCGImage(output, from: output.extent))

        let service = TextExtractorService(defaults: defaults)
        let recognized = try await service.recognizeText(image).formatted(.keep)

        XCTAssertEqual(recognized, payload)
    }

    func testTextRecognitionReadsSmallTextFromOneXDisplay() async throws {
        try skipWhereVisionCannotRead()
        let suiteName = "TextExtractorLowDensityTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let size = NSSize(width: 620, height: 54)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        ("MacPowerToys extracts small interface text 42" as NSString).draw(
            at: NSPoint(x: 12, y: 18),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.black,
            ]
        )
        image.unlockFocus()
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let service = TextExtractorService(defaults: defaults)
        service.settings.detectCodes = false

        let recognized = try await service.recognizeText(cgImage, sourceScale: 1).formatted(.keep)

        XCTAssertTrue(
            recognized.localizedCaseInsensitiveContains("MacPowerToys extracts small")
                && recognized.localizedCaseInsensitiveContains("text 42"),
            "Expected low-density interface text, got: \(recognized)"
        )
    }

    func testTextRecognitionPrewarmUsesRepresentativeText() async throws {
        try skipWhereVisionCannotRead()
        let suiteName = "TextExtractorPrewarmTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        let service = TextExtractorService(defaults: defaults)
        service.settings.detectCodes = false
        service.settings.languageCorrection = false

        let recognized = try await service.recognizeText(image).formatted(.keep)

        XCTAssertTrue(
            recognized.localizedCaseInsensitiveContains("MacPowerToys")
                && recognized.localizedCaseInsensitiveContains("warmup"),
            "Expected representative warmup text, got: \(recognized)"
        )
    }

    func testCopyingAnOlderTextDuringACaptureKeepsItTheOnlyCapture() throws {
        let suiteName = "TextExtractorBusy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            pasteboard.releaseGlobally()
        }
        let service = TextExtractorService(
            defaults: defaults,
            pasteboard: pasteboard,
            screenCapturePermission: { .granted },
            openTextExtractor: {},
            freezeScreens: { _, _ in [] }
        )
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))

        service.extract(TextImageSource.data([png]))
        XCTAssertEqual(service.state, .recognizing)
        service.copy(TextExtraction(text: "An older text"))
        XCTAssertEqual(pasteboard.string(forType: .string), "An older text", "the row is still copied")
        XCTAssertEqual(service.state, .recognizing)
        service.edit(UUID(), text: "An edited text")
        XCTAssertEqual(service.state, .recognizing)
        // A second capture must not start beside the first: turning the tool off cancels only one.
        service.extract(nil)
        XCTAssertEqual(service.state, .recognizing, "a drop during a capture starts nothing")
        service.begin()
        XCTAssertEqual(service.state, .recognizing, "and neither does the shortcut")
        service.stop()
        XCTAssertEqual(service.state, .idle)

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        service.copy(TextExtraction(text: "An older text"))
        XCTAssertEqual(service.state, .selecting)
        service.begin()
        XCTAssertEqual(service.state, .idle, "the second press still closes the open selection")

        service.copy(TextExtraction(text: "An older text"))
        XCTAssertEqual(service.state, .copied("An older text"), "with no capture, a copy shows as copied")
    }

    func testCancelledRecognitionDoesNotProcessTheCapture() async throws {
        let suite = "TextExtractorCancellation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = TextExtractorService(defaults: defaults)
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        let task = Task { @MainActor in try await service.recognizeText(image, sourceScale: 1) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A cancelled capture should stop before upscaling or running Vision.")
        } catch is CancellationError {}
    }

    func testTextRecognitionEnhancesOnlyLowDensityCaptures() throws {
        let size = NSSize(width: 180, height: 60)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        let source = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))

        let enhanced = try XCTUnwrap(TextExtractorService.enhancedImageForRecognition(source, sourceScale: 1))

        XCTAssertEqual(enhanced.width, source.width * 3)
        XCTAssertEqual(enhanced.height, source.height * 3)
        XCTAssertNil(TextExtractorService.enhancedImageForRecognition(source, sourceScale: 2))
    }

    func testSelectionRefreshesMissingDisplayOnlyOnce() async {
        var refreshes = 0
        func select(_ id: Int) async -> Int? {
            await TextExtractorService.selectedDisplay(in: [1], matching: { $0 == id }) {
                refreshes += 1
                return [1, 2]
            }
        }
        let present = await select(1)
        XCTAssertEqual(present, 1)
        XCTAssertEqual(refreshes, 0)
        let attached = await select(2)
        XCTAssertEqual(attached, 2)
        XCTAssertEqual(refreshes, 1)
        let detached = await select(3)
        XCTAssertNil(detached)
        XCTAssertEqual(refreshes, 2)
    }

    func testOnlyWebLinksInATextOpen() {
        XCTAssertEqual(TextExtraction(text: " https://example.com/path ").openableURL?.absoluteString, "https://example.com/path")
        XCTAssertNil(TextExtraction(text: "file:///tmp/private").openableURL)
        XCTAssertNil(TextExtraction(text: "https://").openableURL)
    }

    func testTextExtractionRelativeTimestampOmitsSeconds() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(TextExtraction(text: "", createdAt: now.addingTimeInterval(-30)).relativeTimestamp(at: now), "Just now")
        XCTAssertFalse(
            TextExtraction(text: "", createdAt: now.addingTimeInterval(-90))
                .relativeTimestamp(at: now)
                .localizedCaseInsensitiveContains("sec")
        )
    }

    func testTransferRecordSnapshotsJobAndComputesDurationAndSpeed() {
        let started = Date(timeIntervalSince1970: 100)
        let job = TransferJob(
            operation: .move,
            kind: .file,
            sourceFs: "/source/file",
            destinationFs: "remote:file",
            sourceDisplay: "file",
            destinationDisplay: "remote",
            excludePatterns: ["*.tmp"],
            maxRetries: 3,
            createdAt: Date(timeIntervalSince1970: 50)
        )
        job.state = .completed
        job.startedAt = started
        job.finishedAt = started.addingTimeInterval(4)
        job.stats.bytes = 400
        job.stats.totalBytes = 500
        job.stats.transfers = 1
        job.stats.totalTransfers = 1
        job.attempt = 2

        let record = TransferRecord(job: job)
        XCTAssertEqual(record.operation, .move)
        XCTAssertEqual(record.kind, .file)
        XCTAssertEqual(record.state, .completed)
        XCTAssertEqual(record.duration, 4)
        XCTAssertEqual(record.averageSpeed, 100)
        XCTAssertEqual(record.excludePatterns, "*.tmp")
        XCTAssertEqual(record.attempts, 2)
    }

    func testTransferRecordFallbacksAndMissingDuration() {
        let job = TransferJob(
            operation: .copy,
            sourceFs: "/source",
            destinationFs: "remote:dest",
            sourceDisplay: "source",
            destinationDisplay: "dest",
            excludePatterns: [],
            maxRetries: 1
        )
        let record = TransferRecord(job: job)
        record.operationRaw = "future"
        record.kindRaw = "future"
        record.stateRaw = "future"

        XCTAssertEqual(record.operation, .copy)
        XCTAssertEqual(record.kind, .directory)
        XCTAssertEqual(record.state, .completed)
        XCTAssertNil(record.duration)
        XCTAssertEqual(record.averageSpeed, 0)
    }
}
