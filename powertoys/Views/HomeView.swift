import SwiftUI
import SamUI

struct HomeView: View {
    @Environment(\.appearsActive) private var appearsActive
    @AppStorage("main.page") private var storedPage = "all-tools"
    @State private var selectedPage: String?
    private var selectedTool: String? {
        get { MainPageRoute.page(selectedPage ?? storedPage) }
        nonmutating set { selectedPage = newValue ?? "all-tools" }
    }
    private var selectedToolBinding: Binding<String?> {
        Binding(get: { selectedTool }, set: { selectedTool = $0 })
    }
    @State private var query = ""
    @State private var searchFocusTrigger = 0
    @State private var toolRouter = ToolActionRouter.shared
    @State private var filter = MainCatalogFilter.all
    @AppStorage("main.settingsTab") private var storedSettingsTab = MainSettingsTab.general.rawValue
    @State private var focusedToolID: String?
    @State private var shortcutTools: [any Tool] = []
    @State private var history = MainPageHistory()
    @State private var traversingHistory = false
    /// The tool a click in All tools just showed. The second click of a double-click lands on that tool's page.
    @State private var clickedTool: String?
    @State private var removal = AppRemovalRequest.shared

    var body: some View {
        MainWindowShell {
            MainSidebar(selectedTool: selectedToolBinding, searchText: $query, searchFocusTrigger: searchFocusTrigger)
        } content: {
            VStack(spacing: 0) {
                ToolPageTitleReader(toolID: selectedToolID, fallback: pageTitle) { title in
                    SamLinearPaneToolbar(title: title, canGoBack: !history.back.isEmpty,
                                         canGoForward: !history.forward.isEmpty, back: goBack, forward: goForward) {
                        toolbarTabs
                    }
                }
                .id(selectedToolID)
                .accessibilityIdentifier("main.toolbar")
                SamLinearPageSwitch(selectedTool) { content }
                    .overlay { if let clickedTool { SecondClickCatcher(toolID: clickedTool) { self.clickedTool = nil }.id(clickedTool) } }
            }
        }
        .samLinearMotion(.spring)
        .modifier(MainPageStorage(save: saveSelectedPage))
        .samLiveUpdates()
        .onChange(of: storedPage) { _, page in selectedPage = page }
        .background { keyboardActions }
        .focusedSceneValue(\.appOpenSettings, { openPage("settings") })
        .focusedSceneValue(\.appGlobalSearch, focusSearch)
        .focusedSceneValue(\.appFind, AppCommandAction(title: "Find a Tool", perform: focusSearch))
        .alert("Could not open tool", isPresented: Binding(
            get: { appearsActive && NSApp.isActive && toolRouter.launchFailure != nil },
            set: { if !$0 && appearsActive && NSApp.isActive { toolRouter.launchFailure = nil } }
        ), presenting: toolRouter.launchFailure) { failure in
            Button("Retry") { toolRouter.open(toolID: failure.toolID) }
            Button("Cancel", role: .cancel) {}
        } message: { failure in
            Text("\(ToolRegistry.tool(for: failure.toolID)?.name ?? failure.toolID): \(failure.message)")
        }
        .appRemovalSheet($removal.plan)
        .onOpenToolPage("main", perform: openPage)
        .onReceive(NotificationCenter.default.publisher(for: .commandOpenSettings)) { _ in
            guard ToolActionRouter.windowIdentifier(NSApp.keyWindow?.identifier?.rawValue, matches: "main") else { return }
            openPage("settings")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openToolSettings)) { note in
            guard note.object as? String == "home" else { return }
            openPage("settings")
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToCategory)) { note in
            guard let category = note.object as? ToolCategory else { return }
            openPage(category == .all ? "all-tools" : ToolRegistry.tools(for: category).first?.id ?? "all-tools")
        }
        .onChange(of: query) { _, value in
            if !value.isEmpty { selectedTool = "all-tools" }
        }
        .onChange(of: selectedTool) { old, value in
            if value != "all-tools" { query = "" }
            focusedToolID = nil
            clickedTool = old == "all-tools" ? selectedToolID : nil
            if traversingHistory { traversingHistory = false }
            else { history.record(from: old ?? "all-tools", to: value ?? "all-tools") }
        }
        .onReceive(NotificationCenter.default.publisher(for: .marketplaceReceiptsChanged)) { _ in
            refreshShortcutTools()
            // The page of an app that was just uninstalled has nothing left to show.
            if !MainPageRoute.canOpen(selectedTool ?? "") { selectedTool = "all-tools" }
        }
        .onAppear {
            if selectedPage == nil { selectedPage = storedPage }
            if !MainPageRoute.canOpen(selectedTool ?? "") { selectedTool = "all-tools" }
            refreshShortcutTools()
        }
    }

    @ViewBuilder private var content: some View {
        switch selectedTool {
        case "all-tools":
            AllToolsGridView(selectedTool: selectedToolBinding, query: query, filter: $filter,
                             focusedToolID: $focusedToolID)
        case "settings":
            MainSettingsView(tab: settingsTab, showManual: { openPage("manual/" + $0) })
        case AppsBySamView.pageID:
            AppsBySamView()
        case ProPackage.proPageID:
            ProPackage.proPage(open: openPage)
        #if MPT_EXTRAS
        case FanPageView.pageID:
            ProPackage.gate(FanPageView.pageID, AnyView(FanPageView()))
        #endif
        case let toolID?:
            // One identity per tool: a reused pane keeps the last tool's scroll offset and tab key.
            ToolAboutView(toolId: toolID).id(toolID)
        default:
            SamEmptyState("Select a tool", systemImage: "wrench.adjustable",
                              caption: "Choose a tool from the sidebar.")
        }
    }

    @ViewBuilder private var toolbarTabs: some View {
        switch selectedTool {
        case "all-tools": MainCatalogTabs(filter: $filter)
        case "settings":
            SamLinearTextTabs(tabs: MainSettingsView.tabs, selection: settingsTab)
                .accessibilityLabel("Settings page")
        case let id?:
            if !Companion.isActive, let tool = ToolRegistry.tool(for: id) {
                if let app = tool as? SeparateAppTool {
                    // The page of an app that is only a window has its own Open button.
                    if !app.isOnlyWindow { SeparateAppSwitch(tool: app) }
                } else { MainToolEnableSwitch(tool: tool) }
            }
        default: EmptyView()
        }
    }

    private var keyboardActions: some View {
        Group {
            Button("All tools") { openPage("all-tools") }.keyboardShortcut("1")
            ForEach(shortcutTools.indices, id: \.self) { index in
                Button(shortcutTools[index].name) { openPage(shortcutTools[index].id) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 2))))
            }
            MainOpenToolButton(toolID: selectedLaunchToolID, title: "Open selected tool")
                .keyboardShortcut("o")
        }.hidden().accessibilityHidden(true)
    }

    private var selectedToolID: String? {
        guard let selectedTool, ToolRegistry.tool(for: selectedTool) != nil else { return nil }
        return selectedTool
    }

    private var selectedLaunchToolID: String? {
        if let selectedTool, ToolRegistry.tool(for: selectedTool) != nil { return selectedTool }
        return focusedToolID
    }

    private func openPage(_ id: String) {
        #if MPT_EXTRAS
        if id == "settings", SeparateAppSettings.openInMacPowerToys(section: "app") { return }
        #endif
        let page = SeparateApps.shared.page(for: id)
        guard let route = MainPageRoute.resolve(page, toolIDs: ToolRegistry.allTools.map(\.id),
                                               savedSettingsTab: storedSettingsTab) else { return }
        query = ""
        switch route {
        case .catalog(let requestedFilter): filter = requestedFilter; selectedTool = "all-tools"
        case .settings(let tab): storedSettingsTab = tab.rawValue; selectedTool = "settings"
        case .tool(let id): selectedTool = id
        case .manual(let id): MainToolTab.select(.guide, for: id); selectedTool = id
        case .appsBySam: selectedTool = AppsBySamView.pageID
        case .proTools: selectedTool = ProPackage.proPageID
        #if MPT_EXTRAS
        case .fan: selectedTool = FanPageView.pageID
        #endif
        }
    }

    private var settingsTab: Binding<MainSettingsTab> {
        Binding(get: { MainSettingsTab.saved(storedSettingsTab) },
                set: { storedSettingsTab = $0.rawValue })
    }

    private var pageTitle: String {
        switch selectedTool {
        case "settings": "Settings"
        case AppsBySamView.pageID: AppsBySamView.title
        case ProPackage.proPageID: ProPackage.proPageTitle
        #if MPT_EXTRAS
        case FanPageView.pageID: FanPageView.title
        #endif
        default: ""
        }
    }

    private func goBack() {
        guard let page = history.goBack(from: selectedTool ?? "all-tools") else { return }
        openFromHistory(page)
    }

    /// The page of a tool that was uninstalled since then opens All tools.
    private func openFromHistory(_ saved: String) {
        let page = MainPageRoute.canOpen(saved) ? saved : "all-tools"
        traversingHistory = page != selectedTool
        selectedTool = page
    }

    private func goForward() {
        guard let page = history.goForward(from: selectedTool ?? "all-tools") else { return }
        openFromHistory(page)
    }

    private func focusSearch() {
        if selectedToolID != nil { selectedTool = "all-tools" }
        searchFocusTrigger &+= 1
    }

    private func refreshShortcutTools() {
        shortcutTools = MainCatalog.shortcutTools(ToolRegistry.allTools)
    }

    private func saveSelectedPage() {
        if let selectedPage, storedPage != selectedPage { storedPage = selectedPage }
    }
}

/// Covers a tool's page for one double-click interval, so the second click on an All tools row opens the tool and never
/// presses what the page shows at that spot.
struct SecondClickCatcher: View {
    let toolID: String
    let done: () -> Void

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture {
                done()
                if NSApp.currentEvent?.clickCount == 2 { ToolActionRouter.shared.openFromRow(toolID: toolID) }
            }
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                if !Task.isCancelled { done() }
            }
    }
}

/// Hands the title row the drilled-in tool's current page name, or `fallback` on other pages.
private struct ToolPageTitleReader<Content: View>: View {
    let toolID: String?
    let fallback: String
    @ViewBuilder let content: (String) -> Content
    @AppStorage private var storedPage: String

    init(toolID: String?, fallback: String, @ViewBuilder content: @escaping (String) -> Content) {
        self.toolID = toolID; self.fallback = fallback; self.content = content
        _storedPage = AppStorage(wrappedValue: "", ToolPages.storageKey(for: toolID ?? ""))
    }

    var body: some View {
        content(toolID.map { ToolPages.title(storedPage, for: $0) } ?? fallback)
    }
}

private struct MainPageStorage: ViewModifier {
    @Environment(\.samIsVisible) private var isVisible
    let save: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isVisible) { _, visible in if !visible { save() } }
            .onDisappear(perform: save)
    }
}
