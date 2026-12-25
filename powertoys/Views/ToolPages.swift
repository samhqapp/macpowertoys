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

    #if MPT_EXTRAS
    private static let portman = [
        ToolPage(id: "general", title: "General", symbol: "slider.horizontal.3", caption: "Monitoring"),
        ToolPage(id: "ports", title: "Ports & processes", symbol: "network", caption: "Monitoring"),
        ToolPage(id: "cleanup", title: "Clean up", symbol: "trash", caption: "Tools"),
        ToolPage(id: "integrations", title: "Integrations", symbol: "link", caption: "Tools")
    ]
    #else
    private static let portman: [ToolPage] = []
    #endif

    private static let grouped: [String: [ToolPage]] = [
        "stage-manager": WindowControlPage.allCases.map(\.page),
        "input-devices": [
            ToolPage(id: "mouse", title: "Mouse", symbol: "computermouse", caption: "Scrolling"),
            ToolPage(id: "trackpad", title: "Trackpad", symbol: "rectangle.and.hand.point.up.left", caption: "Scrolling"),
            ToolPage(id: "device", title: "Device selection", symbol: "keyboard", caption: "Input"),
            ToolPage(id: "buttons", title: "Buttons and clicks", symbol: "cursorarrow.click", caption: "Input"),
            ToolPage(id: "cleaning", title: "Keyboard cleaning", symbol: "lock", caption: "Input")
        ],
        "sound-control": [
            ToolPage(id: "general", title: "General", symbol: "slider.horizontal.3", caption: "Sound"),
            ToolPage(id: "equalizer", title: "Equalizer", symbol: "slider.vertical.3", caption: "Sound"),
            ToolPage(id: "hotkeys", title: "Hotkeys & Links", symbol: "command", caption: "Controls")
        ],
        "share-control": [
            ToolPage(id: "folders", title: "Shared folders", symbol: "folder", caption: "Sharing"),
            ToolPage(id: "log", title: "Access Log", symbol: "list.bullet.rectangle", caption: "Sharing"),
            ToolPage(id: "settings", title: "Settings", symbol: "gearshape", caption: "Setup")
        ],
        "media-control": [
            ToolPage(id: "automatic", title: "Automatic", symbol: "bolt", caption: "Media"),
            ToolPage(id: "tools", title: "Tools", symbol: "shippingbox", caption: "Setup")
        ],
        "portman": portman,
        "rclone": [
            // The first five are `RSyncMainPage`, the rest are settings.
            ToolPage(id: "transfers", title: "Transfers", symbol: "arrow.left.arrow.right", caption: "Sync"),
            ToolPage(id: "remotes", title: "Remotes", symbol: "externaldrive.connected.to.line.below", caption: "Sync"),
            ToolPage(id: "dev-sync", title: "Dev Sync", symbol: "externaldrive.badge.plus", caption: "Sync"),
            ToolPage(id: "activity", title: "Activity", symbol: "clock.arrow.circlepath", caption: "History"),
            ToolPage(id: "log", title: "Engine log", symbol: "text.alignleft", caption: "History"),
            ToolPage(id: "limits", title: "Limits", symbol: "speedometer", caption: "Setup"),
            ToolPage(id: "ignore", title: "Ignore patterns", symbol: "line.3.horizontal.decrease", caption: "Setup"),
            ToolPage(id: "retries", title: "Retries", symbol: "arrow.clockwise", caption: "Advanced"),
            ToolPage(id: "engine", title: "Sync engine", symbol: "gearshape", caption: "Advanced"),
            ToolPage(id: "binary", title: "rclone location", symbol: "terminal", caption: "Advanced")
        ]
    ]

    static func drillsIn(_ toolID: String) -> Bool { grouped[toolID]?.isEmpty == false }

    /// Pages that fill the pane and scroll by themselves, instead of settings cards in the page's own scroll view.
    static func fillsPane(_ pageID: String, for toolID: String) -> Bool { toolID == "rclone" && RSyncMainPage.pageIDs.contains(pageID) }

    static func pages(for toolID: String) -> [ToolPage] {
        (grouped[toolID] ?? []) + [overview]
    }

    static func storageKey(for toolID: String) -> String { "main.tool.\(toolID).page" }

    static func title(_ storedID: String, for toolID: String) -> String {
        if drillsIn(toolID) { return page(storedID, for: toolID).title }
        return ToolRegistry.tool(for: toolID)?.name ?? overview.title
    }

    static func openSettings(for toolID: String) {
        guard !select("settings", for: toolID), let first = grouped[toolID]?.first(where: { !fillsPane($0.id, for: toolID) }) else { return }
        select(first, for: toolID)
    }

    /// False when the tool has no page with that ID.
    static func select(_ pageID: String, for toolID: String) -> Bool {
        guard let page = grouped[toolID]?.first(where: { $0.id == pageID }) else { return false }
        select(page, for: toolID)
        return true
    }

    static func select(_ page: ToolPage, for toolID: String) {
        UserDefaults.standard.set(page.id, forKey: storageKey(for: toolID))
    }

    /// The saved page, or the first page when none is saved or it no longer exists.
    static func page(_ storedID: String, for toolID: String) -> ToolPage {
        let pages = pages(for: toolID)
        return pages.first { $0.id == storedID } ?? pages[0]
    }

    private static let settingsToolIDs: Set = ["rclone", "ruler", "awake", "color-picker", "text-extractor",
                                               "input-devices", "portman", "logs", "stage-manager"]

    static func hasSettings(_ toolID: String) -> Bool {
        settingsToolIDs.contains(toolID) || ProPackage.settingsIDs.contains(toolID) || SeparateApps.shared.tool(toolID) != nil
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
            if !Companion.isActive {
                SamLinearBackRow("All Tools") { selectedTool = "all-tools" }
                    .accessibilityIdentifier("main.sidebar.back")
            }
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
