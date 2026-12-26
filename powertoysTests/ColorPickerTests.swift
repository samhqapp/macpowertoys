import AppKit
import SwiftUI
import XCTest
import SamUI
@testable import powertoys

@MainActor
final class ColorPickerTests: XCTestCase {
    func testPickIgnoresRequestsWhileSamplerIsActive() async {
        let sampler = ColorSamplerStub()
        let (service, defaults, suite) = makeService(sampler: sampler)
        defer { defaults.removePersistentDomain(forName: suite) }

        service.pick()
        service.pick()

        XCTAssertTrue(service.isPicking)
        XCTAssertEqual(sampler.showCount, 1)

        sampler.complete(with: nil)
        await Task.yield()
        XCTAssertFalse(service.isPicking)

        service.pick()
        XCTAssertEqual(sampler.showCount, 2)
    }

    func testProjectsOwnNewPicksAndDeduplicateIndependently() async throws {
        let (service, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let sample = ColorSample(red: 1, green: 0.5, blue: 0, alpha: 1)

        let website = try XCTUnwrap(service.createProject(named: "Website"))
        XCTAssertFalse(service.canCreateProject(named: " website "))
        XCTAssertTrue(service.canCreateProject(named: "App"))
        service.add(sample)
        let app = try XCTUnwrap(service.createProject(named: "App"))
        service.add(sample)
        service.add(sample)

        XCTAssertEqual(service.samples(in: website.id).count, 1)
        XCTAssertEqual(service.samples(in: app.id).count, 1)
        XCTAssertEqual(service.selectedProjectID, app.id)
        try await service.flushPersistence()
    }

    // Quit once timed out waiting on a background save; every change must already be saved when quit starts.
    func testEveryChangeIsSavedWithoutWaitingForQuit() {
        let (service, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        for index in 0..<100 {
            service.add(ColorSample(red: Double(index) / 100, green: 0.5, blue: 0.25, alpha: 1))
        }

        let restored = ColorPickerService(defaults: defaults)

        XCTAssertEqual(restored.history.count, 100)
        XCTAssertEqual(restored.history, service.history)
    }

    func testProjectsAndSelectionPersist() async throws {
        let (service, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let project = try XCTUnwrap(service.createProject(named: "Brand"))
        service.add(ColorSample(red: 0.1, green: 0.2, blue: 0.3, alpha: 1))

        try await service.flushPersistence()
        let restored = ColorPickerService(defaults: defaults)

        XCTAssertEqual(restored.projects, [project])
        XCTAssertEqual(restored.selectedProjectID, project.id)
        XCTAssertEqual(restored.samples(in: project.id).count, 1)
    }

    func testClearAllRemovesEveryColorAndKeepsProjects() async throws {
        let (service, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        service.add(ColorSample(red: 1, green: 0, blue: 0, alpha: 1))
        service.togglePin(service.history[0].id)
        let project = try XCTUnwrap(service.createProject(named: "Brand"))
        service.add(ColorSample(red: 0, green: 0, blue: 1, alpha: 1))
        service.togglePin(service.history[0].id)

        service.clearAll()
        try await service.flushPersistence()
        let restored = ColorPickerService(defaults: defaults)

        XCTAssertTrue(service.history.isEmpty)
        XCTAssertTrue(restored.history.isEmpty)
        XCTAssertEqual(restored.projects, [project])
    }

    func testQueuedSavesKeepTheLatestLargePinnedSnapshot() async throws {
        let suite = "ColorPersistence.\(UUID().uuidString)"
        let serviceDefaults = UserDefaults(suiteName: suite)!
        defer { serviceDefaults.removePersistentDomain(forName: suite) }
        let history = (0..<10_000).map { _ in ColorSample(red: 1, green: 0, blue: 0, alpha: 1, isPinned: true) }
        serviceDefaults.set(try JSONEncoder().encode(history), forKey: "color-picker.history.v1")
        let service = ColorPickerService(defaults: serviceDefaults, sampler: ColorSamplerStub())
        service.togglePin(history[0].id)
        service.togglePin(history[1].id)
        service.togglePin(history[0].id)
        try await service.flushPersistence()
        let restored = ColorPickerService(defaults: serviceDefaults, sampler: ColorSamplerStub())
        XCTAssertEqual(restored.history, service.history)
        XCTAssertEqual(restored.history.count, 10_000)
        XCTAssertEqual(restored.history.filter(\.isPinned).count, 9_999)
    }

    func testProjectCSSUsesHexAndAlphaOnlyWhenNeeded() {
        let samples = [
            ColorSample(red: 1, green: 0.5, blue: 0, alpha: 1),
            ColorSample(red: 0, green: 0.5, blue: 1, alpha: 0.5)
        ]

        XCTAssertEqual(ColorPickerService.css(for: samples), """
        :root {
          --color-1: #FF8000;
          --color-2: #0080FF80;
        }

        """)
    }

    /// Data saved before projects moves into "My palettes" with every palette and color, and saves back unchanged.
    func testDataFromBeforeProjectsMovesIntoMyPalettesWithNothingLost() async throws {
        let suite = "ColorPickerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        let oldProjects = #"[{"id":"\#(a)","name":"Brand"},{"id":"\#(b)","name":"Print","locked":true}]"#
        let oldHistory = "[" + [(a, 1), (a, 2), (b, 3), (nil, 4)].map { id, n in
            #"{"id":"00000000-0000-0000-0000-00000000000\#(n)","red":0.\#(n),"green":0.5,"blue":0,"alpha":1,"createdAt":\#(n),"isPinned":\#(n == 1)\#(id.map { #","projectID":"\#($0)""# } ?? "")}"#
        }.joined(separator: ",") + "]"
        defaults.set(Data(oldProjects.utf8), forKey: "color-picker.projects.v1")
        defaults.set(Data(oldHistory.utf8), forKey: "color-picker.history.v1")
        let oldColors = try JSONDecoder().decode([ColorSample].self, from: Data(oldHistory.utf8))

        let service = ColorPickerService(defaults: defaults, sampler: ColorSamplerStub())
        XCTAssertEqual(service.workspaces.map(\.name), ["My palettes"])
        XCTAssertEqual(service.projects.map(\.name), ["Brand", "Print"])
        XCTAssertEqual(Set(service.projects.compactMap(\.workspaceID)), [service.currentWorkspaceID])
        XCTAssertTrue(service.projects[1].isLocked)
        XCTAssertEqual(service.history, oldColors)
        XCTAssertEqual(service.currentProjects.count, 2)

        service.togglePin(oldColors[1].id)
        service.togglePin(oldColors[1].id)
        try await service.flushPersistence()
        let restored = ColorPickerService(defaults: defaults, sampler: ColorSamplerStub())
        XCTAssertEqual(restored.library, service.library)
        XCTAssertEqual(restored.workspaces.count, 1)

        // An iCloud copy or backup from before projects lands the same way.
        let oldBackup = #"{"history":\#(oldHistory),"projects":\#(oldProjects)}"#
        let backup = try JSONDecoder().decode(ColorLibrary.self, from: Data(oldBackup.utf8)).sanitized
        XCTAssertEqual(backup, service.library)
    }

    func testDeletingAProjectTakesItsPalettesAndUndoBringsThemBack() throws {
        let (service, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        let first = service.currentWorkspaceID
        undo.beginUndoGrouping()
        let client = try XCTUnwrap(service.createWorkspace(named: "Northwind", undoManager: undo))
        undo.endUndoGrouping()
        XCTAssertEqual(service.currentWorkspaceID, client.id)
        _ = service.createProject(named: "Brand")
        service.add(ColorSample(red: 0.1, green: 0.2, blue: 0.3, alpha: 1))
        let before = service.library
        XCTAssertEqual(service.contents(ofWorkspace: client.id).palettes, 1)
        XCTAssertEqual(service.contents(ofWorkspace: client.id).colors, 1)

        undo.beginUndoGrouping()
        service.deleteWorkspace(client.id, undoManager: undo)
        undo.endUndoGrouping()
        XCTAssertEqual(service.currentWorkspaceID, first)
        XCTAssertTrue(service.history.isEmpty)
        undo.undo()
        XCTAssertEqual(service.library, before)
        XCTAssertEqual(service.currentWorkspaceID, client.id)
    }

    func testNearWhiteSaturationUsesBothChannelDistancesFromWhite() {
        let high = Double(1).nextDown
        let sample = ColorSample(red: high, green: high.nextDown, blue: high.nextDown, alpha: 0.5)
        XCTAssertEqual(sample.string(.hsl), "hsl(0, 33%, 100%)")
        XCTAssertEqual(sample.string(.hsla), "hsla(0, 33%, 100%, 0.5)")
        XCTAssertEqual(sample.string(.hexa), "#FFFFFF80")
    }

    func testHistoryAndNewColorsUseTheSameChannelLimits() throws {
        let (_, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        let sample = ColorSample(red: 1.2, green: -0.1, blue: 0.5, alpha: 2, name: "Violet")
        defaults.set(try JSONEncoder().encode([sample]), forKey: "color-picker.history.v1")
        let service = ColorPickerService(defaults: defaults, pasteboard: NSPasteboard(name: NSPasteboard.Name(suite)))
        let restored = try XCTUnwrap(service.history.first)
        XCTAssertEqual(restored.id, sample.id)
        XCTAssertEqual(restored.name, sample.name)
        XCTAssertEqual(restored.string(.hexa), "#FF0080FF")
        service.add(sample)
        XCTAssertEqual(service.history, [restored])
    }

    func testDisplayP3PickUsesConvertedSRGBChannels() async throws {
        let sampler = ColorSamplerStub()
        let (service, defaults, suite) = makeService(sampler: sampler)
        defer { defaults.removePersistentDomain(forName: suite) }
        let color = NSColor(displayP3Red: 0.8, green: 0.4, blue: 0.3, alpha: 0.5)
        let srgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
        service.pick()
        sampler.complete(with: color)
        for _ in 0..<100 where service.isPicking { await Task.yield() }
        let saved = try XCTUnwrap(service.history.first)
        XCTAssertTrue(saved.matches(ColorSample(red: srgb.redComponent, green: srgb.greenComponent,
                                                blue: srgb.blueComponent, alpha: 0.5)))
        XCTAssertFalse(service.isPicking)
    }

    func testWidePickIsClampedBeforeItIsSaved() async throws {
        let sampler = ColorSamplerStub()
        let (service, defaults, suite) = makeService(sampler: sampler)
        defer { defaults.removePersistentDomain(forName: suite) }
        let extended = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB).flatMap(NSColorSpace.init(cgColorSpace:)))

        service.pick()
        sampler.complete(with: NSColor(colorSpace: extended, components: [1.2, -0.1, 0.5, 1], count: 4))
        for _ in 0..<100 where service.history.isEmpty { await Task.yield() }

        let saved = try XCTUnwrap(service.history.first)
        XCTAssertTrue([saved.red, saved.green, saved.blue, saved.alpha].allSatisfy { (0...1).contains($0) })
        XCTAssertEqual(saved.string(.hex).count, 7)
    }

    func testSliderStepsWaitForOneSaveAndQuitStillWritesThem() async throws {
        let (service, defaults, suite) = makeService()
        defer { defaults.removePersistentDomain(forName: suite) }
        service.add(ColorSample(red: 0, green: 0, blue: 0, alpha: 1))
        let start = service.history[0]

        let heard = expectation(forNotification: ColorPickerService.libraryChanged, object: service)
        service.setColor(start.id, red: 0.5, green: 0, blue: 0, alpha: 1)
        XCTAssertEqual(service.history[0].red, 0.5)
        XCTAssertEqual(ColorPickerService(defaults: defaults).history[0].red, 0, "A slider step must not write at once.")
        // Shorter than the save delay: Pro sync must hear of the step itself, not of the later write.
        await fulfillment(of: [heard], timeout: 0.1)

        try await service.flushPersistence()
        XCTAssertEqual(ColorPickerService(defaults: defaults).history[0].red, 0.5)

        service.setColor(start.id, red: 0.7, green: 0, blue: 0, alpha: 1, undoFrom: start, undoManager: UndoManager())
        XCTAssertEqual(ColorPickerService(defaults: defaults).history[0].red, 0.7, "The end of a drag saves at once.")
    }

    func testHistoryRefreshesWhenAColorChangesInPlace() {
        let old = ColorSample(red: 1, green: 0, blue: 0, alpha: 1)
        let edited = ColorSample(id: old.id, red: 0, green: 0, blue: 1, alpha: 1, createdAt: old.createdAt)
        XCTAssertNotEqual(ColorPickerHistoryRequest.Revision(old), ColorPickerHistoryRequest.Revision(edited))
    }

    func testLegacyColorSampleDecodesWithoutProject() throws {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","red":1,"green":0.5,"blue":0,"alpha":1,"createdAt":0,"isPinned":false}"#.utf8)

        let sample = try JSONDecoder().decode(ColorSample.self, from: data)

        XCTAssertNil(sample.projectID)
    }

    func testHistoryUsesNativeCompactContentSearch() throws {
        let hostingView = NSHostingView(rootView: ColorHistoryView())
        hostingView.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
        hostingView.layoutSubtreeIfNeeded()

        let searchField = try XCTUnwrap(searchField(in: hostingView))
        XCTAssertEqual(searchField.controlSize, .regular)
        XCTAssertLessThanOrEqual(searchField.frame.height, SamMetrics.controlHeight)
        XCTAssertEqual(searchField.accessibilityIdentifier(), "color-picker.search")
    }

    private func makeService(
        sampler: any ColorSampling = NSColorSampler()
    ) -> (ColorPickerService, UserDefaults, String) {
        let suite = "ColorPickerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(suite))
        return (ColorPickerService(defaults: defaults, sampler: sampler, pasteboard: pasteboard), defaults, suite)
    }

    private func searchField(in view: NSView) -> NSSearchField? {
        if let searchField = view as? NSSearchField { return searchField }
        return view.subviews.lazy.compactMap(searchField(in:)).first
    }
}

@MainActor
private final class ColorSamplerStub: ColorSampling {
    private(set) var showCount = 0
    private var selectionHandler: (@Sendable (NSColor?) -> Void)?

    func show(selectionHandler: @escaping @Sendable (NSColor?) -> Void) {
        showCount += 1
        self.selectionHandler = selectionHandler
    }

    func complete(with color: NSColor?) {
        let selectionHandler = selectionHandler
        self.selectionHandler = nil
        selectionHandler?(color)
    }
}
