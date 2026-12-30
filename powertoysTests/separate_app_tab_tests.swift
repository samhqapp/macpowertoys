import Observation
import SamUI
import XCTest
@testable import powertoys

@MainActor
final class SeparateAppTabTests: XCTestCase {
    private typealias Tab = SeparateAppTab
    private static let ink = Tab.Ink(light: 0x4E9A78BF, dark: 0x5FA886B3)

    /// One of everything a tab can hold.
    private static func tab(_ title: String = "Lamp", picture: String = "front") -> Tab {
        let trial = Tab.Trial(title: "Not tested yet", detail: "Takes a minute.", button: .init(id: "tab.test", title: "Test"),
                              meters: [.init(title: "Up", amount: .init(value: "12", unit: "MB/s"), fraction: 0.4, ink: ink, caption: "30 MB/s limit")],
                              facts: [.init(title: "Copy", value: "1 min")], note: "Note")
        let rows: [Tab.Row] = [
            .init(id: "a", mark: "spot.1", symbol: "lamp.desk", title: title, detail: "Left", amount: .init(value: "60", unit: "W"), opens: [
                .text("Fine", "It works."), .stops([.init(title: "Port", amount: .init(value: "40"))]), .facts([.init(title: "Chip", value: "Unknown", isWarning: true)]),
                .trial(trial), .log(.init(title: "Last", empty: "None", lines: [["Now", "Here", "1"]])),
            ]),
            .init(id: "b", title: "Bulb", branch: ink),
            .init(id: "c", title: "Name", tools: [
                .init(id: "tab.name", title: "Rename", edit: .init(prompt: "Name", text: "", choiceID: "tab.assign", choices: [.init(id: "1", title: "One")])),
                .init(id: "tab.forget", title: "Forget", symbol: "trash", confirmation: .init(value: "", title: "Sure?", message: "", button: "Yes")),
            ]),
        ]
        return Tab(pages: [Tab.Page(id: "main", title: "Main", parts: [
            .picture(.init(image: picture, width: 356, height: 116, namesAt: 73, spots: [
                .init(mark: "spot.1", x: 10, y: 20, width: 30, height: 12, radius: 6, ink: ink, amount: .init(value: "60"), name: "Left"),
            ], label: "Front")),
            .card("Lamps", rows), .path([.init(title: "In", amount: .init(value: "1"))]), .quiet("Nothing"), .note("Note", isWarning: true),
            .chart(.init(title: "Power", waiting: "Reading", values: [1, nil, 3.5], room: 60, low: 0, high: 50, unit: "W", limit: 40, limitText: "Limit",
                         from: "then", to: "now", empty: "None", ink: ink)),
            .button(.init(id: "tab.copy", title: "Copy", done: "Copied")),
        ])], settings: Tab.Page(id: "settings", title: "Settings", parts: [.card("", [.init(id: "on", title: "On", control: .toggle(true))])]),
        strip: .init(row: "spot.1", title: "Lamp", detail: "Testing", amount: .init(value: "4", unit: "%"), fraction: 0.04, ink: ink, button: .init(id: "tab.stop", title: "Stop")))
    }

    private func suite() throws -> UserDefaults {
        let name = "com.surajmandal.powertoysTests.separate-tab"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    func testATabSurvivesTheTripThroughTheAppsDefaults() throws {
        let defaults = try suite()
        XCTAssertNil(Tab.read(defaults))
        var tab = Self.tab()
        tab.pictures = ["front": Data([1, 2])]
        defaults.set(try JSONEncoder().encode(tab), forKey: Tab.key)
        XCTAssertEqual(Tab.read(defaults), tab)
        XCTAssertFalse(Tab.key.contains("."), "macOS sends no change of a key with a dot to another app")
    }

    func testAnUpdateTakesItsDrawingsFromTheSavedCopy() {
        var old = Self.tab()
        old.pictures = ["front": Data([1]), "back": Data([2])]
        XCTAssertEqual(Self.tab("New").filled(from: old)?.pictures, ["front": Data([1])], "a drawing that no page shows is let go")
        XCTAssertNil(Self.tab(picture: "side").filled(from: old))
        XCTAssertNil(Self.tab().filled(from: nil))
    }

    @Observable final class Lamp {
        var title = "Lamp"
        var picture = "front"
    }

    func testTheAppSendsOnlyWhatChangedAndOnlyWhileTheTabShows() async throws {
        let defaults = try suite(), lamp = Lamp()
        var shown: [String?] = [], sent: [Tab] = [], applied: [String] = []
        let feed = SeparateAppTabFeed(source: .init(show: { shown.append($0) }, make: { Self.tab(lamp.title, picture: lamp.picture) },
                                                    picture: { Data($0.utf8) }, apply: { applied.append("\($0)=\($1)"); lamp.title = $1 }),
                                      defaults: defaults) { sent.append(try! JSONDecoder().decode(Tab.self, from: Data($0.utf8))) }
        feed.refresh()
        XCTAssertEqual(Tab.read(defaults)?.pictures, ["front": Data("front".utf8)])
        XCTAssertTrue(sent.isEmpty, "nobody looks yet")

        feed.watch("main")
        XCTAssertEqual(shown, ["main"])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.last?.pictures, [:])
        // Many changes in a row are one update.
        for step in 0..<20 { lamp.title = "Lamp \(step)" }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last?.rows.first?.title, "Lamp 19")
        XCTAssertEqual(Tab.read(defaults)?.rows.first?.title, "Lamp", "live updates do not touch the disk")
        // A new drawing is saved before the update that names it.
        lamp.picture = "side"
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(sent.count, 3)
        XCTAssertNotNil(sent.last?.filled(from: Tab.read(defaults)))

        feed.apply("tab.name", "Desk")
        XCTAssertEqual(applied, ["tab.name=Desk"])
        XCTAssertEqual(sent.last?.rows.first?.title, "Desk")
        let count = sent.count
        feed.watch("")
        XCTAssertEqual(shown, ["main", nil])
        XCTAssertEqual(sent.count, count)
        XCTAssertEqual(Tab.read(defaults)?.rows.first?.title, "Desk", "the next open starts with the newest state")
    }

    func testTheRingGlidesFromSpotToSpotAndStartsAtOnceFromOutside() async throws {
        let state = SeparateAppTabState()
        state.point(spot: "a", in: "front")
        XCTAssertEqual(state.hot, "a")
        let first = state.visit
        state.point(spot: "b", in: "front")
        XCTAssertEqual(state.hot, "b")
        // From one drawing to the next one reports the end first.
        state.point(spot: nil, in: "front")
        state.point(row: "c", true)
        XCTAssertEqual(state.visit, first, "the same ring moves on")
        state.point(row: "c", false)
        XCTAssertNil(state.hot)
        try await Task.sleep(for: .milliseconds(80))
        state.point(spot: "b", in: "front")
        XCTAssertGreaterThan(state.visit, first, "a new ring appears where the pointer is")
        state.keep(["a"])
        XCTAssertNil(state.hot, "a spot that is gone keeps no light")
    }

    /// A separate app can send the same spot twice for a moment, such as when a device comes out.
    func testTwoSpotsWithTheSameMarkAreDrawnOnce() {
        func spot(_ mark: String, x: Double) -> Tab.Spot {
            .init(mark: mark, x: x, y: 20, width: 30, height: 12, radius: 6, ink: Self.ink, amount: .init(value: "60", unit: "W"), name: "Left")
        }
        let spots = [spot("spot.1", x: 10), spot("spot.1", x: 10), spot("spot.2", x: 90)]
        XCTAssertEqual(SeparateAppPictureView.unique(spots).map(\.mark), ["spot.1", "spot.2"])
        XCTAssertEqual(Set(SeparateAppPictureView.shifts(spots, width: 356).keys), ["spot.1", "spot.2"])
    }

    /// macOS calls two key monitors in no fixed order, so this repeats: the menu must stay open in every round.
    func testEscapeCancelsTheFieldAndTheMenuStaysOpen() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        func window(_ frame: NSRect) -> NSWindow {
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSView(frame: NSRect(origin: .zero, size: frame.size))
            window.orderFrontRegardless()
            return window
        }
        let bar = window(NSRect(x: screen.midX, y: screen.maxY - 30, width: 20, height: 20)), anchor = try XCTUnwrap(bar.contentView)
        defer { bar.orderOut(nil) }
        for round in 1...20 {
            let before = Set(NSApp.windows.map(ObjectIdentifier.init)), presenter = SamMenuPresenter(), host = NSViewController()
            host.view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            presenter.contentViewController = host
            presenter.contentSize = NSSize(width: 200, height: 100)
            presenter.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY, takesFocus: false)
            let panel = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible })
            func escape() throws {
                NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                               windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                                                               charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
            }
            let question = EscapeCancels.Key()
            var cancelled = 0
            question.cancel = { cancelled += 1 }
            host.view.addSubview(question)
            try escape()
            XCTAssertEqual(cancelled, 1, "round \(round)")
            XCTAssertTrue(presenter.isShown, "round \(round)")
            question.removeFromSuperview()
            try escape()
            XCTAssertEqual(cancelled, 1, "round \(round)")
            XCTAssertFalse(presenter.isShown, "with no question, Escape closes the menu, round \(round)")
        }
    }

    func testTheFanRowSaysThatItsAppStarts() {
        let run = SeparateAppPage.Row(id: "fan.run", title: "Fan", control: .choice("auto", [.init(id: "auto", title: "Auto")]))
        let page = { (rows: [SeparateAppPage.Row]) in
            SeparateAppPage(name: "Test", summary: "", category: ToolCategory.system.rawValue, sections: [.init(id: "a", title: "A", rows: rows)])
        }
        XCTAssertEqual(SeparateFanRow.phase(isRunning: false, page: page([run])), .off)
        XCTAssertEqual(SeparateFanRow.phase(isRunning: true, page: nil), .starting, "no page yet is no Mac without fans")
        XCTAssertEqual(SeparateFanRow.phase(isRunning: true, page: page([run])), .fan(run))
        XCTAssertEqual(SeparateFanRow.phase(isRunning: true, page: page([])), .noFans)
        // The first questions come fast, until the app answers.
        XCTAssertEqual(SeparateFanRow.pause(asked: 1, hasAnswer: false), .milliseconds(500))
        XCTAssertEqual(SeparateFanRow.pause(asked: 1, hasAnswer: true), .seconds(SeparateAppPage.watchInterval))
        XCTAssertEqual(SeparateFanRow.pause(asked: 11, hasAnswer: false), .seconds(SeparateAppPage.watchInterval))
    }

    func testAToolbarButtonNeedsANameAndAlwaysHasASymbol() {
        func tool(_ id: String, button: String?, symbol: String?) -> SeparateAppTool {
            var page = SeparateAppPage(name: id, summary: "", category: ToolCategory.system.rawValue, sections: [])
            (page.menuButton, page.symbol) = (button, symbol)
            return SeparateAppTool(id: id, app: URL(filePath: "/Applications/\(id).app"), bundleID: "test.\(id)", iconFileURL: nil, page: page)
        }
        let tools = [tool("one", button: "Open", symbol: "lamp.desk"), tool("two", button: "", symbol: "lamp.desk"),
                     tool("three", button: " \n", symbol: nil), tool("four", button: nil, symbol: nil), tool("five", button: "Open", symbol: " ")]
        XCTAssertEqual(MainPanelTrack.buttons(tools).map(\.id), ["one", "five"])
        XCTAssertEqual(MainPanelTrack.buttons(tools).map(MainPanelTrack.symbol), ["lamp.desk", "macwindow"])
    }

    func testAnAppWithATabHasNoRowOnHome() {
        func tool(_ id: String, hasTab: Bool?, _ mode: MenuBarDisplayMode) -> SeparateAppTool {
            let row = SeparateAppPage.Row(id: SeparateAppPage.menuBarID, title: "Menu bar icon", control: .choice(
                mode.rawValue, MenuBarDisplayMode.allCases.map { .init(id: $0.rawValue, title: $0.title) }))
            return SeparateAppTool(id: id, app: URL(filePath: "/Applications/\(id).app"), bundleID: "test.\(id)", iconFileURL: nil,
                                   page: SeparateAppPage(name: id, summary: "", category: ToolCategory.system.rawValue,
                                                         sections: [.init(id: "app", title: "App", rows: [row])], hasTab: hasTab))
        }
        let tools = [tool("one", hasTab: true, .combined), tool("two", hasTab: nil, .both), tool("three", hasTab: true, .separate)]
        XCTAssertEqual(CombinedMenuApps.tabs(tools).map(\.id), ["one"])
        XCTAssertEqual(CombinedMenuApps.rows(tools).map(\.id), ["two"])
    }
}
