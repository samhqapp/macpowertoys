import Foundation

enum MainCatalogFilter: String { case all, enabled, favorites }
enum MainSettingsTab: String, CaseIterable {
    case general, marketplace
    #if MPT_PRO
    case agents
    #endif
    case about
    var title: String { rawValue.capitalized }

    /// A separate app has only General and About.
    static func visible(companion: String? = Companion.toolID) -> [Self] { companion == nil ? allCases : [.general, .about] }

    /// The saved tab, or General when this build does not show it.
    static func saved(_ id: String, companion: String? = Companion.toolID) -> Self {
        visible(companion: companion).first { $0.rawValue == id } ?? .general
    }
}

struct MainToolGroup: Identifiable {
    let category: ToolCategory
    let tools: [any Tool]
    var id: ToolCategory { category }
}

enum MainPageRoute: Equatable {
    case catalog(MainCatalogFilter), settings(MainSettingsTab), tool(String), manual(String), appsBySam, proTools
    #if MPT_EXTRAS
    case fan
    #endif

    static func resolve(_ page: String, toolIDs: [String], savedSettingsTab: String = MainSettingsTab.general.rawValue) -> Self? {
        switch page {
        case "all-tools": return .catalog(.all)
        case "favorites": return .catalog(.favorites)
        case "settings": return .settings(MainSettingsTab.saved(savedSettingsTab))
        case "settings-general": return .settings(.general)
        case "settings-marketplace": return .settings(.marketplace)
        #if MPT_PRO
        case "settings-agents": return .settings(.agents)
        #endif
        case "settings-about": return .settings(.about)
        case AppsBySamView.pageID: return .appsBySam
        case ProPackage.proPageID: return ProPackage.hasProPage ? .proTools : nil
        #if MPT_EXTRAS
        case FanPageView.pageID where FanPageView.isAvailable: return .fan
        #endif
        default:
            if page.hasPrefix("manual/") {
                let id = String(page.dropFirst(7))
                return toolIDs.contains(id) ? .manual(id) : nil
            }
            let id = page.hasPrefix("tool/") ? String(page.dropFirst(5)) : page
            return toolIDs.contains(id) ? .tool(id) : nil
        }
    }

    /// A separate app has one tool and no list of tools, so its tool's page takes the place of All tools.
    static func page(_ id: String, companion: String? = Companion.toolID) -> String {
        guard let companion, ["all-tools", "favorites"].contains(id) else { return id }
        return companion
    }

    /// Whether a new window can open on this page. A tool that is off still has its page, with grayed settings.
    @MainActor static func canOpen(_ page: String) -> Bool { resolve(page, toolIDs: ToolRegistry.allTools.map(\.id)) != nil }
}

enum MainCatalog {
    static func matches(_ tool: any Tool, query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let text = ([tool.name, tool.category.rawValue, tool.description] + tool.searchKeywords).joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains($0) }
    }

    static func favorites(from stored: String) -> Set<String> {
        guard let data = stored.data(using: .utf8), let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    static func storing(favorites: Set<String>) -> String {
        guard let data = try? JSONEncoder().encode(favorites.sorted()) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Sidebar and overview groups: one per category, in category order, shortest name first inside.
    static func groups(_ tools: [any Tool]) -> [MainToolGroup] {
        ToolCategory.allCases.compactMap { category in
            let members = tools.filter { $0.category == category }.sorted {
                $0.name.count == $1.name.count ? $0.name < $1.name : $0.name.count < $1.name.count
            }
            return members.isEmpty ? nil : MainToolGroup(category: category, tools: members)
        }
    }

    /// Command-2 to Command-9 follow the sidebar order after All tools.
    static func shortcutTools(_ tools: [any Tool]) -> [any Tool] {
        Array(groups(tools).flatMap(\.tools).prefix(8))
    }
}
