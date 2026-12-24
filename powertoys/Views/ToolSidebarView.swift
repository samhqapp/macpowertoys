import SwiftUI
import SamUI

/// The main window sidebar: the tool list, and a tool's own page list that slides in when a tool is picked.
struct MainSidebar: View {
    @Binding var selectedTool: String?
    @Binding var searchText: String
    var searchFocusTrigger = 0
    /// The last drilled-in tool, so its list still shows while the sidebar slides back.
    @State private var lastTool: String?

    var body: some View {
        SamLinearDrillSidebar(drilled: currentTool != nil) {
            ToolSidebarView(selectedTool: $selectedTool, searchText: $searchText, searchFocusTrigger: searchFocusTrigger)
        } detail: {
            if let toolID = currentTool ?? lastTool {
                ToolPageSidebar(toolID: toolID, selectedTool: $selectedTool).id(toolID)
            }
        }
        .linearSidebarTitle(AppIdentity.displayName)
        .onChange(of: currentTool, initial: true) { _, tool in if let tool { lastTool = tool } }
    }

    private var currentTool: String? {
        guard let selectedTool, ToolPages.drillsIn(selectedTool), ToolRegistry.tool(for: selectedTool) != nil else { return nil }
        return selectedTool
    }
}

struct MainSidebarBottomRows: View {
    @Binding var selectedTool: String?

    var body: some View {
        if !Companion.isActive {
            SamLinearNavRow(AppsBySamView.title, glyph: Image(systemName: SidebarGlyph.appsBySam), symbol: true,
                            selected: selectedTool == AppsBySamView.pageID) {
                selectedTool = AppsBySamView.pageID
            }
            .accessibilityIdentifier("main.sidebar.apps-by-sam")
        }
        SamLinearNavRow("Settings", glyph: Image(systemName: "gearshape"), symbol: true, selected: selectedTool == "settings", shortcut: "⌘,") {
            #if MPT_EXTRAS
            if SeparateAppSettings.openInMacPowerToys(section: "app") { return }
            #endif
            selectedTool = "settings"
        }
        .accessibilityIdentifier("main.sidebar.settings")
        SamLinearNavRow("Exit", glyph: Image(systemName: "power"), symbol: true) { NSApp.terminate(nil) }
            .accessibilityIdentifier("main.sidebar.exit")
    }
}

struct ToolSidebarView: View {
    @Binding var selectedTool: String?
    @Binding var searchText: String
    var searchFocusTrigger = 0
    @State private var settings = SettingsManager.shared
    @State private var groups: [MainToolGroup] = []
    @State private var clicked: String?

    var body: some View {
        ScrollViewReader { rows in
            list.onChange(of: selectedTool, initial: true) { _, id in
                defer { clicked = nil }
                if let id, id != clicked { DispatchQueue.main.async { reveal(id, in: rows) } }
            }
        }
    }

    /// Scrolls only as far as needed, so a tool opened by a link, the search or Back is visible. A clicked row already is.
    private func reveal(_ id: String, in rows: ScrollViewProxy) {
        let ids = ["all-tools"] + groups.flatMap { $0.tools.map(\.id) }
        guard let index = ids.firstIndex(of: id) else { return }
        // The neighbors first: the list fades out at its edges.
        if index > 0 { rows.scrollTo(ids[index - 1]) }
        if index + 1 < ids.count { rows.scrollTo(ids[index + 1]) }
        rows.scrollTo(id)
    }

    private var list: some View {
        SamLinearSidebar {
            if !Companion.isActive {
                SamLinearSearchField(text: $searchText, accessibilityIdentifier: "main.sidebar.search",
                                         focusTrigger: searchFocusTrigger)
            }
        } navigation: {
            if !Companion.isActive {
                SamLinearNavRow("All tools", glyph: Image(SidebarGlyph.allTools), selected: selectedTool == "all-tools") {
                    selectedTool = "all-tools"
                }
                .id("all-tools")
                .accessibilityIdentifier("main.sidebar.all-tools")
            }
            if ProPackage.hasProPage {
                SamLinearNavRow(ProPackage.proPageTitle, glyph: Image(systemName: SidebarGlyph.proTools), symbol: true,
                                selected: selectedTool == ProPackage.proPageID) {
                    selectedTool = ProPackage.proPageID
                }
                .accessibilityIdentifier("main.sidebar.pro-tools")
            }
            ForEach(groups) { group in
                if !Companion.isActive { SamLinearNavCaption(group.category.rawValue) }
                #if MPT_EXTRAS
                // Fan is the first item in System.
                if FanPageView.isAvailable, group.category == .system, searchText.isEmpty || FanPageView.title.localizedCaseInsensitiveContains(searchText) {
                    SamLinearNavRow(FanPageView.title, glyph: Image(SidebarGlyph.fan),
                                        selected: selectedTool == FanPageView.pageID) {
                        selectedTool = FanPageView.pageID
                    }
                    .accessibilityIdentifier("main.sidebar.fan")
                }
                #endif
                ForEach(group.tools, id: \.id) { toolRow($0) }
            }
        } bottom: {
            MainSidebarBottomRows(selectedTool: $selectedTool)
        }
        .onChange(of: searchText, initial: true) { _, _ in refreshVisibleTools() }
        .onReceive(NotificationCenter.default.publisher(for: .marketplaceReceiptsChanged)) { _ in refreshVisibleTools() }
    }

    private func toolRow(_ tool: any Tool) -> some View {
        // Owner, 2026-12-24: every row has a one-color glyph, never the app icon.
        let glyph = SidebarGlyph.glyph(for: tool.id) ?? (tool as? SeparateAppTool)?.glyph
        return SamLinearNavRow(tool.name, glyph: glyph ?? Image(systemName: tool.icon), symbol: glyph == nil,
                               selected: selectedTool == tool.id, dimmed: !settings.isToolEnabled(tool.id)) {
            if selectedTool != tool.id { clicked = tool.id }
            selectedTool = tool.id
        }
        .overlay(alignment: .trailing) {
            if ProPackage.sells(tool.id) {
                Text("Pro").linearText(SamLinearMetrics.caption, color: SamLinearColor.muted)
                    .padding(.trailing, SamLinearMetrics.navPadding)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("main.sidebar.\(tool.id)")
        .accessibilityValue(settings.isToolEnabled(tool.id) ? "Enabled" : "Disabled")
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard settings.isToolEnabled(tool.id), !settings.isToolTransitioning(tool.id) else { return }
            ToolActionRouter.shared.open(toolID: tool.id)
        })
        .contextMenu { MainToolContextMenu(tool: tool) { selectedTool = tool.id } }
    }

    private func refreshVisibleTools() {
        var visible = MainCatalog.groups(ToolRegistry.allTools.filter { MainCatalog.matches($0, query: searchText) })
        #if MPT_EXTRAS
        // Fan is a page, not a tool, so a search that finds only Fan still needs its System caption.
        if FanPageView.isAvailable, !visible.contains(where: { $0.category == .system }),
           searchText.isEmpty || FanPageView.title.localizedCaseInsensitiveContains(searchText) {
            visible.insert(MainToolGroup(category: .system, tools: []), at: 0)
        }
        #endif
        groups = visible
    }
}
