import AppKit
import XCTest
@testable import powertoys

@MainActor
final class MainCatalogTests: XCTestCase {
    func testOnlyGroupedSettingsReplaceTheToolList() {
        let groups = ["stage-manager": 5, "input-devices": 5, "sound-control": 3, "share-control": 3, "media-control": 2,
                      "portman": 4, "rclone": 10]
        for id in ToolRegistry.builtInTools.map(\.id) + ["marketplace-example", "fan", "sound-control", "share-control", "media-control"] {
            let pages = ToolPages.pages(for: id)
            XCTAssertEqual(ToolPages.drillsIn(id), groups[id] != nil, id)
            XCTAssertEqual(pages.count, (groups[id] ?? 0) + 1, id)
            XCTAssertEqual(Set(pages.map(\.id)).count, pages.count, id)
            for page in pages {
                XCTAssertNotNil(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil),
                                "Choose an available SF Symbol for \(page.title) instead of \(page.symbol)")
            }
            XCTAssertEqual(pages.last, ToolPages.overview, id)
            XCTAssertEqual(ToolPages.page("removed", for: id), pages.first, id)
        }
        XCTAssertEqual(ToolPages.title("overview", for: "awake"), "Awake")
        XCTAssertEqual(ToolPages.page("general", for: "awake"), ToolPages.overview)
        XCTAssertTrue(ToolPages.hasSettings("awake"))
        XCTAssertFalse(ToolPages.hasSettings("marketplace-example"))
    }

    func testRarelyUsedRclonePagesComeLast() {
        let settings = ToolPages.pages(for: "rclone").filter { ["Setup", "Advanced"].contains($0.caption) }
        XCTAssertEqual(settings.map(\.id), ["limits", "ignore", "retries", "engine", "binary"])
        XCTAssertEqual(settings.map(\.caption), ["Setup", "Setup", "Advanced", "Advanced", "Advanced"])
    }

    func testEveryAppBySamHasADownloadPage() {
        for app in SamApp.all { XCTAssertNotNil(app.download, "\(app.name) has a Get button that does nothing") }
    }

    func testMainNavigationKeepsToolPagesStable() throws {
        let home = try sourceFile("powertoys/Views/HomeView.swift")
        XCTAssertFalse(home.contains("publisher(for: UserDefaults.didChangeNotification)"))
        // Each tool pane needs its own scroll offset and guide key, or a manual route lands where the last tool was.
        XCTAssertTrue(home.contains("ToolAboutView(toolId: toolID).id(toolID)"))

        let tool = try sourceFile("powertoys/Views/ToolAboutView.swift")
        XCTAssertFalse(tool.contains(".id(tool.id)"))
        XCTAssertTrue(tool.contains("proxy.scrollTo(Self.guideAnchor"))
        XCTAssertTrue(home.contains("case .manual(let id): MainToolTab.select(.guide, for: id)"))
    }

    func testMainCatalogPreparesRowsOutsideBodyEvaluation() throws {
        let catalog = try sourceFile("powertoys/Views/AllToolsGridView.swift")
        let catalogBody = try XCTUnwrap(catalog.range(of: "var body: some View"))
        let catalogHelpers = try XCTUnwrap(catalog.range(of: "private var emptyState"))
        let body = catalog[catalogBody.lowerBound..<catalogHelpers.lowerBound]
        XCTAssertFalse(body.contains(".filter"))
        XCTAssertFalse(body.contains("MainCatalog.groups"))
        XCTAssertTrue(catalog.contains("@State private(set) var visibleTools"))
        XCTAssertTrue(catalog.contains("private func refreshCatalog()"))

        let sidebar = try sourceFile("powertoys/Views/ToolSidebarView.swift")
        let sidebarBody = try XCTUnwrap(sidebar.range(of: "var body: some View"))
        let sidebarRefresh = try XCTUnwrap(sidebar.range(of: "private func refreshVisibleTools()"))
        XCTAssertFalse(sidebar[sidebarBody.lowerBound..<sidebarRefresh.lowerBound].contains(".filter"))

        let home = try sourceFile("powertoys/Views/HomeView.swift")
        XCTAssertFalse(home.contains("ForEach(Array(ToolRegistry.allTools"))
        XCTAssertTrue(home.contains("ForEach(shortcutTools.indices"))

        let marketplace = try sourceFile("powertoys/Views/Marketplace/MarketplaceSettingsView.swift")
        XCTAssertTrue(marketplace.contains("@State private var installed: [MarketplaceEntry]"))
        XCTAssertFalse(marketplace.contains("private var installed: [MarketplaceEntry] { manager.entries.filter"))
    }

    func testSearchMatchesEveryFieldAndRequiresEveryTerm() {
        let tool = CatalogTool(id: "notes", name: "Résumé Notes", description: "Copy useful passages",
                               category: .text, searchKeywords: ["clipboard"])
        for query in ["resume", "Text", "PASSAGES", "clipboard", " resume  clipboard\n"] {
            XCTAssertTrue(MainCatalog.matches(tool, query: query), query)
        }
        XCTAssertTrue(MainCatalog.matches(tool, query: " \n"))
        XCTAssertFalse(MainCatalog.matches(tool, query: "notes storage"))
    }

    func testFavoritesPersistStableIDsAndRecoverFromInvalidStorage() {
        let ids: Set<String> = ["rclone", "color-picker", "marketplace.example"]
        XCTAssertEqual(MainCatalog.favorites(from: MainCatalog.storing(favorites: ids)), ids)
        XCTAssertEqual(MainCatalog.storing(favorites: ids), "[\"color-picker\",\"marketplace.example\",\"rclone\"]")
        XCTAssertEqual(MainCatalog.favorites(from: "[\"logs\",\"logs\"]"), ["logs"])
        XCTAssertTrue(MainCatalog.favorites(from: "not json").isEmpty)
    }

    func testGroupsPutSystemFirstAndSortByNameLength() {
        let tools: [any Tool] = [
            CatalogTool(id: "notes", name: "Notes", category: .text),
            CatalogTool(id: "logs", name: "Activity", category: .system),
            CatalogTool(id: "files", name: "Files", category: .files),
            CatalogTool(id: "trace", name: "Trace", category: .system),
            CatalogTool(id: "board", name: "Board", category: .system)
        ]
        let groups = MainCatalog.groups(tools)
        XCTAssertEqual(groups.map(\.category), [.system, .text, .files])
        XCTAssertEqual(groups.map { $0.tools.map(\.id) }, [["board", "trace", "logs"], ["notes"], ["files"]])
        XCTAssertEqual(MainCatalog.shortcutTools(tools).map(\.id), ["board", "trace", "logs", "notes", "files"])
        XCTAssertEqual(MainCatalog.shortcutTools(ToolRegistry.builtInTools).map(\.id),
                       Array(MainCatalog.groups(ToolRegistry.builtInTools).flatMap(\.tools).map(\.id).prefix(8)))
    }

    func testPageHistoryGoesBackAndForwardAndForgetsForwardOnVisit() {
        var history = MainPageHistory()
        history.record(from: "all-tools", to: "ruler")
        history.record(from: "ruler", to: "ruler")
        history.record(from: "ruler", to: "settings")
        XCTAssertEqual(history.back, ["all-tools", "ruler"])
        XCTAssertEqual(history.goBack(from: "settings"), "ruler")
        XCTAssertEqual(history.goBack(from: "ruler"), "all-tools")
        XCTAssertNil(history.goBack(from: "all-tools"))
        XCTAssertEqual(history.goForward(from: "all-tools"), "ruler")
        history.record(from: "ruler", to: "logs")
        XCTAssertTrue(history.forward.isEmpty)
        for index in 0..<(MainPageHistory.limit + 10) { history.record(from: "page\(index)", to: "next") }
        XCTAssertEqual(history.back.count, MainPageHistory.limit)
    }

    func testRoutesCoverCatalogSettingsAndEveryRegisteredTool() {
        let ids = ToolRegistry.builtInTools.map(\.id) + ["marketplace.example"]
        let pages: [(String, MainPageRoute)] = [
            ("all-tools", .catalog(.all)), ("favorites", .catalog(.favorites)),
            ("settings", .settings(.general)), ("settings-marketplace", .settings(.marketplace)),
            ("settings-about", .settings(.about))
        ]
        for (page, route) in pages { XCTAssertEqual(MainPageRoute.resolve(page, toolIDs: ids), route) }
        for id in ids {
            XCTAssertEqual(MainPageRoute.resolve("tool/" + id, toolIDs: ids), .tool(id))
            XCTAssertEqual(MainPageRoute.resolve(id, toolIDs: ids), .tool(id))
            XCTAssertEqual(MainPageRoute.resolve("manual/" + id, toolIDs: ids), .manual(id))
        }
        XCTAssertEqual(MainPageRoute.resolve(ProPackage.proPageID, toolIDs: ids), ProPackage.hasProPage ? .proTools : nil)
        XCTAssertNil(MainPageRoute.resolve("tool/removed", toolIDs: ids))
        XCTAssertNil(MainPageRoute.resolve("manual/removed", toolIDs: ids))
        XCTAssertNil(MainPageRoute.resolve("tool/logs/history", toolIDs: ids))
    }

    func testANewWindowOpensOnThePageOfAToolThatIsOff() {
        let settings = SettingsManager.shared, wasEnabled = settings.isToolEnabled("ruler")
        defer { settings.setToolEnabled(wasEnabled, for: "ruler") }
        settings.setToolEnabled(false, for: "ruler")
        XCTAssertTrue(MainPageRoute.canOpen("ruler"), "a link to a tool that is off must not end on All tools")
        XCTAssertFalse(MainPageRoute.canOpen("removed-tool"))
    }

    func testSettingsRoutesRestoreValidTabsAndExplicitDestinationsWin() {
        for tab in MainSettingsTab.allCases {
            XCTAssertEqual(MainPageRoute.resolve("settings", toolIDs: [], savedSettingsTab: tab.rawValue), .settings(tab))
        }
        XCTAssertEqual(MainPageRoute.resolve("settings", toolIDs: [], savedSettingsTab: "removed"), .settings(.general))
        XCTAssertEqual(MainPageRoute.resolve("settings-general", toolIDs: [], savedSettingsTab: "about"), .settings(.general))
        XCTAssertEqual(MainPageRoute.resolve("settings-marketplace", toolIDs: [], savedSettingsTab: "about"), .settings(.marketplace))
        XCTAssertEqual(MainPageRoute.resolve("settings-about", toolIDs: [], savedSettingsTab: "marketplace"), .settings(.about))
    }

    func testAgentsSettingsTabShowsOnlyInThePaidMainApp() {
        let hasPro = ProPackage.hasProPage
        XCTAssertEqual(MainSettingsTab.visible(companion: nil).map(\.rawValue),
                       hasPro ? ["general", "marketplace", "agents", "about"] : ["general", "marketplace", "about"])
        XCTAssertEqual(MainSettingsTab.visible(companion: "portman"), [.general, .about])
        XCTAssertEqual(MainSettingsTab.saved("agents", companion: nil).rawValue, hasPro ? "agents" : "general")
        XCTAssertEqual(MainSettingsTab.saved("agents", companion: "portman"), .general)
        XCTAssertEqual(MainSettingsTab.saved("marketplace", companion: "portman"), .general)
        XCTAssertEqual(MainSettingsTab.saved("about", companion: "portman"), .about)
        XCTAssertEqual(MainPageRoute.resolve("settings-agents", toolIDs: []) != nil, hasPro)
    }
}

private func sourceFile(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}

private struct CatalogTool: Tool {
    let id: String
    let name: String
    var description = ""
    let category: ToolCategory
    var searchKeywords: [String] = []
    let icon = "doc.text"
    let logoAsset = "LogsLogo"
    let manual: [ToolManualSection] = []
}
