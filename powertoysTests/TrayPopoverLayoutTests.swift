import SamUI
import SwiftUI
import XCTest
@testable import powertoys

@MainActor
final class TrayPopoverLayoutTests: XCTestCase {
    private var restoredModes: [IndividualMenuBarTool: String?] = [:]
    private var restoredSelection: String?
    private var restoredOrder: String?

    override func setUpWithError() throws {
        let defaults = UserDefaults.standard
        for tool in IndividualMenuBarTool.allCases {
            restoredModes[tool] = defaults.string(forKey: tool.preferenceKey)
            defaults.set(MenuBarDisplayMode.combined.rawValue, forKey: tool.preferenceKey)
        }
        restoredSelection = defaults.string(forKey: "tray.selectedTab.v2")
        restoredOrder = defaults.string(forKey: "tray.tabOrder.v2")
        defaults.set(TrayTab.home.rawValue, forKey: "tray.selectedTab.v2")
        defaults.removeObject(forKey: "tray.tabOrder.v2")
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for (tool, value) in restoredModes {
            if let value { defaults.set(value, forKey: tool.preferenceKey) }
            else { defaults.removeObject(forKey: tool.preferenceKey) }
        }
        restore(restoredSelection, key: "tray.selectedTab.v2")
        restore(restoredOrder, key: "tray.tabOrder.v2")
    }

    func testTabOrderUsesSavedUniqueAvailableTabsThenDefaults() {
        let app = TrayTab.separate("some-app"), tabs: [TrayTab] = [.home, .cloudSync, .inputDevices, app]
        XCTAssertEqual(TrayPopoverLayout.orderedTabs(tabs, savedIDs: []), tabs)
        // An order from before Home could move, with tabs that are gone and one named twice.
        XCTAssertEqual(TrayPopoverLayout.orderedTabs(tabs, savedIDs: ["input-devices", "unknown", "nettoys", "rclone", "input-devices"]),
                       [.home, .inputDevices, .cloudSync, app])
        XCTAssertEqual(TrayPopoverLayout.orderedTabs(tabs, savedIDs: ["some-app", "rclone", "home"]), [app, .cloudSync, .home, .inputDevices])
    }

    func testAMoveKeepsThePlaceOfTabsThatDoNotShowNow() {
        XCTAssertEqual(TrayPopoverLayout.savedOrder(["rclone", "home"], keeping: []), ["rclone", "home"])
        XCTAssertEqual(TrayPopoverLayout.savedOrder(["rclone", "home"], keeping: ["home", "some-app", "rclone"]), ["rclone", "home", "some-app"])
        XCTAssertEqual(TrayPopoverLayout.savedOrder(["home", "rclone"], keeping: ["some-app", "other", "rclone", "home"]), ["some-app", "other", "home", "rclone"])
        // An order from before Home could move: a tab that does not show now stays behind Home.
        XCTAssertEqual(TrayPopoverLayout.savedOrder(["home", "input-devices", "rclone"], keeping: ["some-app", "rclone", "input-devices"]),
                       ["home", "some-app", "input-devices", "rclone"])
        XCTAssertEqual(TrayPopoverLayout.ids("home,,rclone"), ["home", "rclone"])
    }

    /// The panel body keeps its region heights between layout passes; every kind of change must still reach them.
    func testPanelBodyHeightFollowsItsRegions() {
        let regions = PanelRegions()
        let host = NSHostingView(rootView: PanelRegionsView(regions: regions))
        let gap = TrayPopoverLayout.style.blockGap
        func height() -> CGFloat { host.layoutSubtreeIfNeeded(); return host.fittingSize.height }

        XCTAssertEqual(height(), 50 + gap + 200)
        regions.rowHeight = 80
        XCTAssertEqual(height(), 80 + gap + 200)
        regions.rows = 3
        XCTAssertEqual(height(), 240 + gap + 200)
        regions.showsExtra = true
        XCTAssertEqual(height(), 240 + gap + 30 + gap + 200)
        regions.ceiling = 400
        XCTAssertEqual(height(), 400)
    }

    func testDiagnosticsTabIDsMapToStoredTabs() {
        XCTAssertEqual(
            ["home", "cloud-sync", "input-devices", "system-care", "nettoys"]
                .compactMap(TrayTab.init(panelID:)),
            [.home, .cloudSync, .inputDevices]
        )
    }

    func testEveryTrayCapableBuiltInHasAHomeActionOrComplexTab() {
        let trayToolIDs = Set(
            TrayPopoverLayout.homeToolIDs
                + TrayPopoverLayout.defaultComplexTabs.compactMap(\.toolID)
        )
        let expected = Set(ToolRegistry.builtInTools.filter(\.hasTrayTab).map(\.id) + [TrayTab.openWith.rawValue])
        XCTAssertEqual(trayToolIDs, expected)
        XCTAssertFalse(LogsTool.shared.hasTrayTab)
    }

    func testTransferConsoleBoundsActiveAndRecentJobs() {
        let active = (0..<7).map { index in
            transferJob(state: index == 0 ? .paused : .running, createdAt: Date(timeIntervalSince1970: Double(index)))
        }
        let recent = (0..<5).map { index in
            transferJob(state: index == 0 ? .failed : .completed, createdAt: Date(timeIntervalSince1970: Double(100 + index)))
        }

        let visible = TrayPopoverLayout.visibleTransferJobs(active + recent)

        XCTAssertEqual(visible.count, 8)
        XCTAssertEqual(visible.filter { $0.state.isActive }.count, 5)
        XCTAssertEqual(visible.filter { $0.state.isTerminal }.count, 3)
        XCTAssertEqual(visible.first?.createdAt, Date(timeIntervalSince1970: 6))
        XCTAssertEqual(visible.last?.createdAt, Date(timeIntervalSince1970: 102))
    }

    func testRemoteActivityUsesBothEndpointsAndLatestFinishTime() {
        let latest = transferJob(state: .completed, createdAt: Date(timeIntervalSince1970: 1),
                                 sourceFs: "foo:source", destinationFs: "bar:destination")
        latest.finishedAt = Date(timeIntervalSince1970: 20)
        let older = transferJob(state: .completed, createdAt: Date(timeIntervalSince1970: 5),
                                destinationFs: "foo:older")
        let other = transferJob(state: .running, createdAt: Date(timeIntervalSince1970: 30),
                                destinationFs: "foobar:destination")
        let activity = TrayPopoverLayout.latestTransfersByRemote([latest, older, other])
        XCTAssertEqual(activity["foo"]?.id, latest.id)
        XCTAssertEqual(activity["bar"]?.id, latest.id)
        XCTAssertEqual(activity["foobar"]?.id, other.id)
        XCTAssertNil(activity["/source"])
    }

    func testTrayUsesSharedMenuPanelWithReorderableTabs() throws {
        let source = try sourceFile("Views/MenuPanels")

        XCTAssertEqual(TrayPopoverLayout.width, SamLinearMetrics.panelWidth)
        // The width moves with the menu's size animation from tab to tab.
        XCTAssertTrue(source.contains("SamLinearPanel(style: TrayPopoverLayout.style, width: MainPanelResize.between(resize.start?.width, width, progress)) {"))
        XCTAssertTrue(source.contains("SamLinearPanelFooter"))
        XCTAssertTrue(source.contains("SamLinearIconTabs(tabs: menuTabs"))
        XCTAssertTrue(source.contains("SamLinearIconButton(systemImage: \"gearshape\""))
        XCTAssertTrue(source.contains("\"tray.open-app\""))
        XCTAssertEqual(TrayTab.home.symbol, "square.grid.2x2")
        XCTAssertEqual(TrayTab.cloudSync.symbol, ToolGlyph.cloudSync.symbol)
        XCTAssertTrue(source.contains("SamLinearDisclosureRow"))
        XCTAssertFalse(source.contains("TrayToolHeader"))
        XCTAssertTrue(source.contains("SamLinearActionBar"))
        XCTAssertTrue(source.contains("SamLinearControlRow(\"Awake\""))
        XCTAssertFalse(source.contains("TrayTabStrip"))
        XCTAssertFalse(source.contains("LogsTrayView"))
        XCTAssertFalse(source.contains("ToolSettingsContent"))
        XCTAssertFalse(source.contains("ToolIconColor.major"))
        XCTAssertFalse(source.contains("accessibilityReduceTransparency"))
        // Only the first-open reveal animates, through the shared motion tokens (DESIGN.md "Panel motion").
        XCTAssertTrue(source.components(separatedBy: "withAnimation(").dropFirst().allSatisfy { $0.hasPrefix("SamMotion.") })
    }

    func testTrayCorrectionPassKeepsGroupsAlignedAndErrorsOnDemand() throws {
        let source = try sourceFile("Views/MenuPanels")

        XCTAssertTrue(source.contains("@State private var showsError = false"))
        XCTAssertTrue(source.contains("if showsError, let error = job.errorMessage"))
        XCTAssertTrue(source.contains("TextExtractorPanel()"))
    }

    func testCorrectedSharedSurfacesHaveOneTrailingAndHoverGeometry() throws {
        let input = try sourceFile("Views/InputDevices/InputDevicesSettingsView.swift")
        let launcher = try sourceFile("Views/AllToolsGridView.swift")

        XCTAssertTrue(input.contains("SamLinearAppletRow"))
        XCTAssertFalse(input.contains(".frame(width: 160, alignment: .trailing)"))
        XCTAssertFalse(input.contains(".frame(maxWidth: .infinity, alignment: .trailing)"))
        XCTAssertFalse(launcher.contains(".buttonStyle(UtilityInteractionButtonStyle(cornerRadius: 8))"))
    }

    func testTrayPopoverHeightStaysWithinSeventyPercentOfTheScreen() {
        let ceiling: CGFloat = 900 * TrayPopoverLayout.heightFraction
        let body = TrayPopoverLayout.maximumBodyHeight(panelCeiling: ceiling)

        XCTAssertEqual(body + TrayPopoverLayout.chromeHeight, ceiling)
        XCTAssertEqual(TrayPopoverLayout.maximumBodyHeight(panelCeiling: 100), TrayPopoverLayout.minimumBodyHeight)
    }

    func testTrayRendersEveryPrimarySurfaceInLightAndDark() throws {
        for (tab, scheme, name) in [
            (TrayTab.home, ColorScheme.light, "Home — Light"),
            (.home, .dark, "Home — Dark"),
            (.cloudSync, .dark, "RSync UI — Dark"),
            (.cloudSync, .light, "RSync UI — Light"),
            (.inputDevices, .dark, "Input Control — Dark"),
            (.inputDevices, .light, "Input Control — Light"),
        ] {
            let attachment = XCTAttachment(image: try render(tab: tab, colorScheme: scheme))
            attachment.name = "Menu Bar — \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func restore(_ value: String?, key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func transferJob(state: TransferState, createdAt: Date,
                             sourceFs: String = "/source", destinationFs: String = "/destination") -> TransferJob {
        let job = TransferJob(
            operation: .copy,
            sourceFs: sourceFs,
            destinationFs: destinationFs,
            sourceDisplay: "Source",
            destinationDisplay: "Destination",
            excludePatterns: [],
            maxRetries: 1,
            createdAt: createdAt
        )
        job.state = state
        job.finishedAt = state.isTerminal ? createdAt : nil
        return job
    }

    private func sourceFile(_ path: String) throws -> String {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("powertoys")
            .appendingPathComponent(path)
        if path.hasSuffix(".swift") {
            return try String(contentsOf: sourceURL, encoding: .utf8)
        }
        let files = try FileManager.default.contentsOfDirectory(at: sourceURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    private func render(tab: TrayTab, colorScheme: ColorScheme) throws -> NSImage {
        let priorAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        defer { NSApp.appearance = priorAppearance }
        UserDefaults.standard.set(tab.rawValue, forKey: "tray.selectedTab.v2")
        let host = NSHostingView(
            rootView: TrayPopoverView()
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, colorScheme)
        )
        host.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        host.frame = NSRect(origin: NSPoint(x: -10000, y: -10000), size: NSSize(width: TrayPopoverLayout.width,
                                                              height: screen.height * TrayPopoverLayout.heightFraction))
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close(); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let deadline = Date().addingTimeInterval(2)
        while host.fittingSize.height <= 100 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
        }

        let size = host.fittingSize
        // The Pro panel of a tool can be wider.
        let applet = AppletHooks.find(tab.rawValue)
        XCTAssertEqual(size.width, TrayPopoverLayout.width(for: applet, combined: true), accuracy: 1, tab.rawValue)
        XCTAssertGreaterThan(size.height, 100, "\(tab.rawValue): visible=\(window.isVisible), occlusion=\(window.occlusionState.rawValue)")
        XCTAssertLessThanOrEqual(
            size.height,
            (NSScreen.main?.visibleFrame.height ?? 900) * TrayPopoverLayout.heightFraction + 1
        )

        host.frame.size = size
        host.layoutSubtreeIfNeeded()
        let representation = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: representation)
        let surface = try XCTUnwrap(representation.colorAt(x: representation.pixelsWide - 5,
                                                          y: representation.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        let brightness = (surface.redComponent + surface.greenComponent + surface.blueComponent) / 3
        if colorScheme == .dark { XCTAssertLessThan(brightness, 0.5) }
        else { XCTAssertGreaterThan(brightness, 0.5) }
        let image = NSImage(size: size)
        image.addRepresentation(representation)
        return image
    }
}

@MainActor @Observable
private final class PanelRegions {
    var rowHeight: CGFloat = 50
    var rows = 1
    var showsExtra = false
    var ceiling: CGFloat = 1000
}

private struct PanelRegionRows: View {
    let regions: PanelRegions
    var body: some View {
        VStack(spacing: 0) { ForEach(0..<regions.rows, id: \.self) { _ in Color.clear.frame(height: regions.rowHeight) } }
    }
}

private struct PanelRegionsView: View {
    let regions: PanelRegions
    var body: some View {
        MainPanelBodyLayout(maximumHeight: regions.ceiling) {
            PanelRegionRows(regions: regions)
            if regions.showsExtra { Color.clear.frame(height: 30) }
            MainPanelScrollBody { Color.clear.frame(height: 200) }
        }
        .frame(width: 320).fixedSize(horizontal: false, vertical: true)
    }
}
