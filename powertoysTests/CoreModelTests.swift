import XCTest
import CoreImage
import SamPermissions
import Vision
@testable import powertoys

@MainActor
final class CoreModelTests: XCTestCase {
    func testHTMLFallbackAfterDowngrade() {
        func candidates(_ current: String?, ruled: Bool = false) -> [String] {
            OpenWithBrowsers.htmlCandidates(ruled: ruled, current: current, previous: "editor", fallback: "browser")
                .compactMap { $0 }
        }
        XCTAssertEqual(candidates(nil), ["editor", "browser"])
        XCTAssertEqual(candidates("new").first, "new")
        XCTAssertEqual(candidates("new", ruled: true), ["browser", "new"])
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
        service.record("After")

        let restored = TextExtractorService(defaults: defaults)
        XCTAssertFalse(restored.settings.keepHistory)
        XCTAssertEqual(restored.history.map(\.text), ["Before"])
    }

    func testTextExtractorPersistsAndMaintainsHistory() {
        let suiteName = "TextExtractorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TextExtractorService(defaults: defaults)
        service.settings.detectCodes = false
        let firstDate = Date(timeIntervalSince1970: 100)
        service.record("First", createdAt: firstDate)
        service.record("Second", createdAt: Date(timeIntervalSince1970: 200))

        XCTAssertEqual(service.history.map(\.text), ["Second", "First"])

        let restored = TextExtractorService(defaults: defaults)
        XCTAssertFalse(restored.settings.detectCodes)
        XCTAssertEqual(restored.history, service.history)
        restored.remove(restored.history[0].id)
        XCTAssertEqual(restored.history.map(\.text), ["First"])
        restored.clearHistory()
        XCTAssertTrue(restored.history.isEmpty)

        for index in 0...50 {
            restored.record("Item \(index)")
        }
        XCTAssertEqual(restored.history.count, 50)
        XCTAssertEqual(restored.history.first?.text, "Item 50")
        XCTAssertEqual(restored.history.last?.text, "Item 1")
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

    func testDeactivationDuringSelectionReturnsToIdleAndAllowsNewSelection() {
        let suiteName = "TextExtractorSelectionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let service = TextExtractorService(
            defaults: defaults,
            screenCapturePermission: { .granted },
            openTextExtractor: {},
            selectionScreens: { [] }
        )

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertEqual(service.state, .idle)

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        service.begin()
        XCTAssertEqual(service.state, .idle)

        service.begin()
        XCTAssertEqual(service.state, .selecting)
        service.stop()
        XCTAssertEqual(service.state, .idle, "Turning the tool off closes an open selection.")
    }

    func testPreferredLanguagesVisionCannotReadAreReported() {
        let settings = TextExtractorSettings(preferredLanguages: ["en", "fr-FR", "xx-XX"])
        XCTAssertEqual(TextExtractorService.unsupportedLanguages(settings, supported: ["en-US", "fr-FR"]), ["en", "xx-XX"])
        XCTAssertEqual(TextExtractorService.unsupportedLanguages(TextExtractorSettings(), supported: ["en-US"]), [])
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
                let text = try await service.recognize(
                    XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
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

        let text = try await service.recognize(cgImage)

        XCTAssertTrue(text.replacingOccurrences(of: " ", with: "").contains("PowerToys42"))
    }

    func testTextRecognitionReadsQRCodePayload() async throws {
        let suiteName = "TextExtractorQRCodeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let payload = "https://example.com/powertoys"
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        let output = try XCTUnwrap(filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)))
        let image = try XCTUnwrap(CIContext().createCGImage(output, from: output.extent))

        let service = TextExtractorService(defaults: defaults)
        let recognized = try await service.recognize(image)

        XCTAssertEqual(recognized, payload)
    }

    func testCodePayloadFollowsRecognizedText() {
        let url = "https://example.com/powertoys"
        XCTAssertEqual(TextExtractorService.extractedText("Scan to join", codePayload: url), "Scan to join\n" + url)
        XCTAssertEqual(TextExtractorService.extractedText("", codePayload: url), url)
        XCTAssertEqual(TextExtractorService.extractedText("Visit " + url, codePayload: url), "Visit " + url)
        XCTAssertEqual(TextExtractorService.extractedText("Scan to join", codePayload: nil), "Scan to join")
    }

    func testTallSelectionKeepsAdjacentLinesInReadingOrder() {
        let lineHeight = 0.007
        let upperIndented = CGRect(x: 0.2, y: 0.5, width: 0.5, height: lineHeight)
        let lower = CGRect(x: 0.05, y: 0.5 - 0.009, width: 0.5, height: lineHeight)
        let sameRowRight = CGRect(x: 0.6, y: 0.5 + 0.001, width: 0.2, height: lineHeight)

        XCTAssertEqual(TextExtractorService.readingOrder([lower, sameRowRight, upperIndented], bounds: \.self),
                       [upperIndented, sameRowRight, lower])
    }

    func testOverlappingRowTolerancesDoNotChainAcrossLines() {
        let top = CGRect(x: 20, y: 8, width: 5, height: 10)
        let middle = CGRect(x: 10, y: 4, width: 5, height: 10)
        let bottom = CGRect(x: 0, y: 0, width: 5, height: 10)
        for lines in [[top, bottom, middle], [middle, top, bottom], [bottom, middle, top]] {
            XCTAssertEqual(TextExtractorService.readingOrder(lines, bounds: \.self), [middle, top, bottom])
        }
    }

    func testTextRecognitionReadsSmallTextFromOneXDisplay() async throws {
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

        let recognized = try await service.recognize(cgImage, sourceScale: 1)

        XCTAssertTrue(
            recognized.localizedCaseInsensitiveContains("MacPowerToys extracts small")
                && recognized.localizedCaseInsensitiveContains("text 42"),
            "Expected low-density interface text, got: \(recognized)"
        )
    }

    func testTextRecognitionPrewarmUsesRepresentativeText() async throws {
        let suiteName = "TextExtractorPrewarmTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        let service = TextExtractorService(defaults: defaults)
        service.settings.detectCodes = false
        service.settings.languageCorrection = false

        let recognized = try await service.recognize(image)

        XCTAssertTrue(
            recognized.localizedCaseInsensitiveContains("MacPowerToys")
                && recognized.localizedCaseInsensitiveContains("warmup"),
            "Expected representative warmup text, got: \(recognized)"
        )
    }

    func testCancelledRecognitionDoesNotProcessTheCapture() async throws {
        let suite = "TextExtractorCancellation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = TextExtractorService(defaults: defaults)
        let image = try XCTUnwrap(TextExtractorService.prewarmImage())
        let task = Task { @MainActor in try await service.recognize(image, sourceScale: 1) }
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

    func testTextExtractorCaptureRectIsIntegralAndClampedToItsDisplay() {
        let screen = CGRect(x: 100, y: 200, width: 800, height: 600)
        let selection = CGRect(x: 98.4, y: 788.2, width: 24.7, height: 18.1)

        let rect = TextExtractorService.captureRect(selection: selection, screenFrame: screen)

        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 24, height: 12))
    }

    func testTextSelectionUsesOneCompositorDrivenHighContrastCursor() throws {
        XCTAssertEqual(TextSelectionCursor.cursor.image.size, NSSize(width: 36, height: 36))
        XCTAssertEqual(TextSelectionCursor.cursor.hotSpot, NSPoint(x: 18, y: 18))

        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("powertoys/Services/TextExtractorService.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertFalse(source.contains("mouseLocationOutsideOfEventStream"))
        XCTAssertFalse(source.contains("override func mouseMoved"))
    }

    func testLongTextExtractionNeedsExpandedView() {
        XCTAssertFalse(TextExtraction(text: "Short text").needsExpandedView)
        XCTAssertTrue(TextExtraction(text: String(repeating: "A", count: 181)).needsExpandedView)
        XCTAssertTrue(TextExtraction(text: "One\nTwo\nThree\nFour\nFive").needsExpandedView)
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
