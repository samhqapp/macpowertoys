import AppKit
import Combine
import SwiftUI
import SamUI
import XCTest
@testable import powertoys

@MainActor
final class BackgroundToolWindowTests: XCTestCase {
    func testOffSpaceRoutesUpdatePagesWithoutOrdering() {
        final class WindowSpy: NSWindow {
            var reportsActiveSpace = true
            var minimized = false
            var reportsVisible = false
            var backgroundOrders = 0
            var frontOrders = 0
            var keyOrders = 0
            var deminiaturizations = 0
            override var isOnActiveSpace: Bool { reportsActiveSpace }
            override var isMiniaturized: Bool { minimized }
            override var isVisible: Bool { reportsVisible }
            override func orderFrontRegardless() { frontOrders += 1 }
            override func orderFront(_ sender: Any?) { frontOrders += 1 }
            override func orderBack(_ sender: Any?) { backgroundOrders += 1 }
            override func makeKeyAndOrderFront(_ sender: Any?) { keyOrders += 1 }
            override func deminiaturize(_ sender: Any?) { deminiaturizations += 1 }
        }
        let tools = ["main", "rclone", "logs", "awake", "color-picker", "text-extractor",
                     "input-devices", "mac-tweaks"]
        XCTAssertFalse(NSApp.isActive, "The guarded unit host must stay inactive")
        for tool in tools {
            for visible in [false, true] {
                let window = WindowSpy(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
                window.identifier = .init(tool)
                window.reportsVisible = visible
                var activations = 0
                func present(_ explicit: Bool) {
                    ToolActionRouter.presentSingleWindow(id: tool, windows: [window], activateApp: explicit,
                        createWindow: { _ in XCTFail("Reuse must keep the window"); return nil },
                        activate: { activations += 1 },
                        openWindow: { _ in XCTFail("Reuse must not call openWindow") })
                }
                present(false)
                XCTAssertEqual(window.backgroundOrders, 1)
                window.reportsActiveSpace = false
                for page in tool == "main" ? ["all-tools", "favorites"] : ["settings", "settings"] {
                    ToolPageRouter.shared.post(tool: tool, page: page, recordTiming: false)
                    present(false)
                    XCTAssertEqual(ToolPageRouter.shared.take(tool: tool)?.page, page)
                    XCTAssertEqual(window.backgroundOrders, 1, "Off-Space route: \(tool)/\(page)")
                }
                window.minimized = true
                present(false)
                XCTAssertEqual(window.backgroundOrders, 1)
                XCTAssertEqual(window.keyOrders, 0)
                XCTAssertEqual(window.frontOrders, 0, "Inactive routes must make no front-ordering call")
                XCTAssertEqual(window.deminiaturizations, 0)
                XCTAssertEqual(activations, 0)
                present(true)
                XCTAssertEqual(window.keyOrders, 1)
                XCTAssertEqual(window.deminiaturizations, 1)
                XCTAssertEqual(activations, 1)
            }
        }
    }

    func testNativeCloseKeepsTheHostForTheNextOpenAndRestoresTheFixedFrame() throws {
        let window = BackgroundToolWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1240, height: 840),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.identifier = .init("main")
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.prepareContent()
        for _ in 0..<3 {
            let original = try XCTUnwrap(window.contentViewController)
            window.performClose(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            XCTAssertNil(window.contentViewController, "A closed window must not run its content")
            XCTAssertNil(original.view.window)
            window.prepareContent()
            XCTAssertTrue(window.contentViewController === original, "A reopen must not rebuild the content")
            XCTAssertEqual(window.frame.size, SamWindowCanvas.mainWindow.size)
            XCTAssertFalse(window.styleMask.contains(.resizable))
            XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
            XCTAssertTrue(window.titlebarAppearsTransparent)
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(window.isKeyWindow)
        }
    }

    func testBackgroundOpenKeepsTheSavedPlaceOnAnyScreen() throws {
        let key = "windowState.main"
        let original = UserDefaults.standard.data(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }
        let visible = try XCTUnwrap(NSScreen.screens.last).visibleFrame
        let size = SamWindowCanvas.mainWindow.size
        let saved = NSRect(x: visible.minX + 20, y: visible.maxY - 20 - size.height,
                           width: size.width, height: size.height)
        UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: [
            "x": saved.minX, "y": saved.minY, "width": saved.width, "height": saved.height,
        ]), forKey: key)

        let window = try XCTUnwrap(MacPowerToysApp.makeBackgroundWindow(id: "main"))
        defer { window.close() }

        let clamped = WindowStateManager.clamped(saved, to: visible)
        XCTAssertEqual(window.frame.minX, clamped.minX)
        XCTAssertEqual(window.frame.maxY, clamped.maxY)
        XCTAssertEqual(window.frame.size, size)
        XCTAssertNotNil(window.contentViewController)
    }

    /// An open context menu keeps a closed window on screen until the menu ends; freeing the content inside the
    /// menu's tracking loop showed a blank window there.
    func testCloseDuringMenuTrackingKeepsContentUntilTrackingEnds() throws {
        let window = BackgroundToolWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1240, height: 840),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.identifier = .init("main")
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.prepareContent()
        var keptInTracking: Bool?
        RunLoop.main.perform(inModes: [.eventTracking]) {
            window.close()
            keptInTracking = window.contentViewController != nil
        }
        while keptInTracking == nil { RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertEqual(keptInTracking, true, "Content must stay while the menu still shows the window")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertNil(window.contentViewController, "Content must leave the window once tracking ends")
    }

    /// Detached content gets no updates, so a camera preview would stay on if it did not hear first that it is hidden.
    func testCloseTellsTheContentThatItIsHiddenBeforeItLeavesTheWindow() {
        final class Heard { var values: [Bool] = [] }
        struct Listener: View {
            let heard: Heard
            @Environment(\.samIsVisible) private var visible
            var body: some View { Text("Window content").onChange(of: visible) { heard.values.append(visible) } }
        }
        let heard = Heard()
        let window = BackgroundToolWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 240),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: Listener(heard: heard).samLiveUpdates(includeOccluded: true))
        window.orderBack(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        window.close()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertEqual(heard.values, [true, false])
        XCTAssertNil(window.contentViewController)
    }

    func testColdHiddenSceneKeepsItsHostBeforeOrdering() throws {
        final class WindowSpy: NSWindow {
            override var isOnActiveSpace: Bool { true }
            var beforeOrdering: () -> Void = {}
            var backgroundOrders = 0
            var keyOrders = 0
            override func orderFrontRegardless() { XCTFail("Inactive scene ordered front") }
            override func orderBack(_ sender: Any?) { beforeOrdering(); backgroundOrders += 1 }
            override func makeKeyAndOrderFront(_ sender: Any?) { beforeOrdering(); keyOrders += 1 }
        }
        let window = WindowSpy(
            contentRect: NSRect(x: -10000, y: -10000, width: 1240, height: 840),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.identifier = .init("main")
        window.isReleasedWhenClosed = false
        defer { window.beforeOrdering = {}; window.close() }
        let probe = BackgroundWindowProbe()
        window.contentViewController = NSHostingController(rootView:
            SamWindowContent {
                BackgroundWindowPayloadView(probe: probe).samFixedCanvas(.mainWindow)
            })
        let original = try XCTUnwrap(window.contentViewController)
        let host = try XCTUnwrap(window.contentView)
        window.beforeOrdering = {
            XCTAssertTrue(window.contentViewController === original)
            XCTAssertTrue(window.contentView === host)
            XCTAssertNotNil(probe.payload)
            XCTAssertEqual(window.frame.size, SamWindowCanvas.mainWindow.size)
        }
        ToolActionRouter.presentSingleWindow(id: "main", windows: [window], activateApp: false,
            createWindow: { _ in XCTFail("Cold first route must keep its scene"); return nil },
            activate: { XCTFail("Cold first route must not activate") },
            openWindow: { _ in XCTFail("Cold first route must not call openWindow") })
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertEqual(window.backgroundOrders, 1)
        XCTAssertEqual(window.keyOrders, 0)
    }

    func testColdHiddenAppletMeasuresItsBodyBeforeOrdering() throws {
        final class WindowSpy: NSWindow {
            override var isOnActiveSpace: Bool { true }
            var beforeOrdering: () -> Void = {}
            override func orderFrontRegardless() { XCTFail("Inactive applet ordered front") }
            override func orderBack(_ sender: Any?) { beforeOrdering() }
        }
        for height: CGFloat in [250, 355, 460] {
            let window = WindowSpy(
                contentRect: NSRect(x: -10000, y: -10000, width: 420, height: height),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.identifier = .init("color-picker")
            window.isReleasedWhenClosed = false
            defer { window.beforeOrdering = {}; window.close() }
            let probe = BackgroundWindowProbe()
            // An unregistered ID keeps this fixture out of owner window preferences.
            window.contentViewController = NSHostingController(rootView: SamWindowContent {
                BackgroundWindowPayloadView(probe: probe, height: height)
                    .background(WindowAccessor(identifier: "BackgroundToolWindowTests"))
                    .samFixedCanvas(.colorPicker)
            })
            window.contentView?.layoutSubtreeIfNeeded()
            window.identifier = .init("color-picker")
            let original = try XCTUnwrap(window.contentViewController)
            window.beforeOrdering = {
                XCTAssertTrue(window.contentViewController === original)
                XCTAssertNotNil(probe.payload)
                XCTAssertEqual(window.frame.size, NSSize(width: 420, height: height))
            }
            ToolActionRouter.presentSingleWindow(id: "color-picker", windows: [window], activateApp: false,
                createWindow: { _ in XCTFail("Cold applet must keep its scene"); return nil },
                activate: { XCTFail("Background applet must not activate") },
                openWindow: { _ in XCTFail("Background applet must not call openWindow") })
            XCTAssertFalse(window.isKeyWindow)
        }
    }

    func testCloseReleasesTheHostAndModelWithoutReleasingTheWindow() {
        let window = BackgroundToolWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 240),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let probe = BackgroundWindowProbe()
        func settle() {
            autoreleasepool {
                window.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }
        }
        for _ in 0..<3 {
            autoreleasepool {
                window.contentViewController = NSHostingController(rootView:
                    SamWindowContent { BackgroundWindowPayloadView(probe: probe) })
            }
            settle()
            weak var controller = window.contentViewController
            weak var host = window.contentView
            XCTAssertNotNil(probe.payload)
            let size = window.contentView!.frame.size
            autoreleasepool {
                window.close()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            }
            settle()
            XCTAssertNil(controller)
            XCTAssertNil(host)
            XCTAssertNil(probe.payload)
            XCTAssertEqual(window.contentView?.frame.size, size)
            XCTAssertFalse(window.isVisible)
        }
    }
}

@MainActor private final class BackgroundWindowProbe {
    weak var payload: BackgroundWindowPayload?
}

@MainActor private final class BackgroundWindowPayload: ObservableObject {}

private struct BackgroundWindowPayloadView: View {
    let probe: BackgroundWindowProbe
    var height: CGFloat = 240
    @StateObject private var payload = BackgroundWindowPayload()
    var body: some View {
        let _ = { probe.payload = payload }()
        return Text("Window content").frame(width: 320, height: height)
    }
}
