import SwiftUI
import SamUI

/// One page of a tool's drilled-in sidebar (owner pick 2026-12-14, "Back row and grouped list"). The content pane
/// shows one page at a time; its title sits in the title row.
struct ToolPage: Hashable {
    let id: String
    let title: String
    let symbol: String
    /// The caption the page sits under in the tool's sidebar.
    let caption: String
}

enum ToolPages {
    static let overview = ToolPage(id: "overview", title: "Overview", symbol: "info.circle", caption: "About")

    /// Window Control splits its settings into five pages; every other tool with settings has one General page.
    static func pages(for toolID: String) -> [ToolPage] {
        if toolID == "stage-manager" { return WindowControlPage.allCases.map(\.page) + [overview] }
        guard hasSettings(toolID), let tool = ToolRegistry.tool(for: toolID) else { return [overview] }
        return [ToolPage(id: "general", title: "General", symbol: "slider.horizontal.3", caption: tool.name), overview]
    }

    static func storageKey(for toolID: String) -> String { "main.tool.\(toolID).page" }

    static func select(_ page: ToolPage, for toolID: String) {
        UserDefaults.standard.set(page.id, forKey: storageKey(for: toolID))
    }

    /// The saved page, or the first page when none is saved or it no longer exists.
    static func page(_ storedID: String, for toolID: String) -> ToolPage {
        let pages = pages(for: toolID)
        return pages.first { $0.id == storedID } ?? pages[0]
    }

    private static let settingsToolIDs: Set = ["rclone", "ruler", "awake", "color-picker", "text-extractor", "mac-tweaks",
                                               "input-devices", "portman", "logs", "stage-manager"]

    private static func hasSettings(_ toolID: String) -> Bool {
        settingsToolIDs.contains(toolID) || ProPackage.settingsView(for: toolID) != nil
    }
}

enum WindowControlPage: String, CaseIterable {
    case stageManager = "stage-manager", windowManager = "window-manager", appearance, shortcuts, appRules = "app-rules"

    var page: ToolPage {
        switch self {
        case .stageManager: ToolPage(id: rawValue, title: "Stage Manager", symbol: "rectangle.leftthird.inset.filled", caption: "Window Control")
        case .windowManager: ToolPage(id: rawValue, title: "Window Manager", symbol: "rectangle.split.2x1", caption: "Window Control")
        case .appearance: ToolPage(id: rawValue, title: "Appearance", symbol: "paintbrush", caption: "Window Control")
        case .shortcuts: ToolPage(id: rawValue, title: "Shortcuts", symbol: "command", caption: "Controls")
        case .appRules: ToolPage(id: rawValue, title: "App Rules", symbol: "app.badge.checkmark", caption: "Controls")
        }
    }
}

/// A tool's own sidebar: Back to All Tools in the search field's place, the tool's pages under captions, then the
/// same bottom rows as the root sidebar.
struct ToolPageSidebar: View {
    let toolID: String
    @Binding var selectedTool: String?
    @AppStorage private var storedPage: String

    init(toolID: String, selectedTool: Binding<String?>) {
        self.toolID = toolID
        _selectedTool = selectedTool
        _storedPage = AppStorage(wrappedValue: "", ToolPages.storageKey(for: toolID))
    }

    var body: some View {
        let pages = ToolPages.pages(for: toolID)
        let current = ToolPages.page(storedPage, for: toolID)
        SamLinearSidebar {
            SamLinearBackRow("All Tools") { selectedTool = "all-tools" }
                .accessibilityIdentifier("main.sidebar.back")
        } navigation: {
            ForEach(pages.indices, id: \.self) { index in
                let page = pages[index]
                if index == 0 || pages[index - 1].caption != page.caption { SamLinearNavCaption(page.caption) }
                SamLinearNavRow(page.title, glyph: Image(systemName: page.symbol), symbol: true, selected: page == current) {
                    storedPage = page.id
                }
                .accessibilityIdentifier("main.sidebar.page.\(page.id)")
            }
        } bottom: {
            MainSidebarBottomRows(selectedTool: $selectedTool)
        }
    }
}
