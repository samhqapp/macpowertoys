import SwiftUI
import SamUI

/// Enablement goes through `SettingsManager`, which starts and stops the tool's services. A tool that is still
/// starting or stopping ignores new changes.
enum MainToolEnablement {
    @MainActor
    static func binding(for toolID: String, settings: SettingsManager) -> Binding<Bool> {
        Binding(get: { settings.isToolEnabled(toolID) }, set: { enabled in
            guard !settings.isToolTransitioning(toolID) else { return }
            settings.setToolEnabled(enabled, for: toolID)
        })
    }
}

/// The titlebar control of a tool page. The place it picks is the page's own "Menu bar icon" setting.
struct MainToolEnableSwitch: View {
    let tool: any Tool
    @State private var settings = SettingsManager.shared
    @AppStorage private var mode: MenuBarDisplayMode
    private let menuTool: IndividualMenuBarTool?

    init(tool: any Tool) {
        self.tool = tool
        menuTool = IndividualMenuBarTool(rawValue: tool.id)
        _mode = AppStorage(wrappedValue: menuTool?.displayMode() ?? .none, menuTool?.preferenceKey ?? "tool.\(tool.id).menuBarDisplayMode")
    }

    var body: some View {
        MenuBarPlacementControl(name: tool.name, toolID: tool.id, modes: menuTool == nil ? [] : MenuBarDisplayMode.allCases, mode: $mode,
                                isOn: MainToolEnablement.binding(for: tool.id, settings: settings)) {
            MenuBarDesk(tool: menuTool.map(MenuBarDesk.entry) ?? .init(id: tool.id, name: tool.name, image: nil), summary: tool.summary,
                        logo: AnyView(ToolIconView(tool: tool, size: 18)), others: MenuBarDesk.others(without: tool.id))
        }
        .disabled(settings.isToolTransitioning(tool.id))
        .onChange(of: mode) { IndividualMenuBarController.shared.refresh() }
        .id(tool.id)
    }
}

/// The same control for a separate app: on while the app runs. The place goes to the app like its other settings.
struct SeparateAppSwitch: View {
    let tool: SeparateAppTool
    @State private var apps = SeparateApps.shared
    @State private var failure: String?

    /// The places the installed version of the app knows. An older one has no Both.
    static func modes(_ page: SeparateAppPage?) -> [MenuBarDisplayMode] {
        let known = page?.menuBar?.choices ?? []
        return MenuBarDisplayMode.allCases.filter { known.contains($0.rawValue) }
    }

    private var mode: Binding<MenuBarDisplayMode> {
        Binding(get: {
            (apps.changes[tool.id]?[SeparateAppPage.menuBarID]?.value ?? tool.page?.menuBar?.value).flatMap(MenuBarDisplayMode.init(rawValue:)) ?? .separate
        }, set: { apps.send($0.rawValue, row: SeparateAppPage.menuBarID, tool: tool.id) })
    }

    var body: some View {
        MenuBarPlacementControl(name: tool.name, toolID: tool.id, modes: Self.modes(tool.page), mode: mode, isOn: Binding(get: { apps.isRunning(tool) }, set: { on in
            Task { do { try await apps.setRunning(on, tool) } catch { failure = error.localizedDescription } }
        })) {
            MenuBarDesk(tool: MenuBarDesk.entry(tool), summary: tool.summary, logo: AnyView(ToolIconView(tool: tool, size: 18)),
                        others: MenuBarDesk.others(without: tool.id),
                        readingFrom: apps.isRunning(tool) && tool.page?.showsReading == true ? tool.bundleID : nil)
        }
        .disabled(apps.switching.contains(tool.id))
        .id(tool.id)
        .alert("\(tool.name) did not quit", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }
}

/// The separate apps whose icon the user moved into the MacPowerToys menu.
enum CombinedMenuApps {
    static let systemStatsID = "system-control"
    /// The tiles already show what these read, so they get no row. A right click on the tiles opens their settings.
    static let shownByReadings = [systemStatsID]

    static func rows(_ tools: [SeparateAppTool]) -> [SeparateAppTool] {
        tools.filter { $0.page?.isInCombinedMenu == true && $0.page?.hasTab != true && !shownByReadings.contains($0.id) }
    }

    /// The apps with a tab of their own, which need no row.
    static func tabs(_ tools: [SeparateAppTool]) -> [SeparateAppTool] {
        tools.filter { $0.page?.isInCombinedMenu == true && $0.page?.hasTab == true }
    }

    /// The apps whose button stands beside Settings. An app outside the menu has the button in its own popover.
    static func windows(_ tools: [SeparateAppTool]) -> [SeparateAppTool] {
        tools.filter { $0.page?.isInCombinedMenu == true && $0.windowButton != nil }
    }

    static func readings(_ tools: [SeparateAppTool]) -> [SeparateAppTool] {
        tools.filter { $0.page?.isInCombinedMenu == true && shownByReadings.contains($0.id) }
    }
}

/// "System Stats Settings…" in the menu of the tiles, while the app is in the combined menu.
struct CombinedMenuSettingsButtons: View {
    var body: some View {
        ForEach(CombinedMenuApps.readings(SeparateApps.shared.tools), id: \.id) { tool in
            Button("\(tool.name) Settings…") { ToolActionRouter.shared.openFromPanel(toolID: tool.id) }
        }
    }
}

/// The row of a separate app in the combined menu, with the first thing it can open.
struct SeparateAppMenuRow: View {
    let tool: SeparateAppTool
    @State private var apps = SeparateApps.shared

    var body: some View {
        SamLinearControlRow(tool.name, systemImage: tool.glyph == nil ? tool.icon : "", status: apps.isRunning(tool) ? nil : "Off", titleWidth: nil) {
            if let button = tool.page?.firstButton {
                Button(button.title) {
                    DiagnosticsMenuPanels.shared.closeMenuPanels()
                    apps.press(button.id, tool: tool)
                }
                .buttonStyle(SamLinearKeyButtonStyle.compact)
            }
            Button("Settings") { ToolActionRouter.shared.openFromPanel(toolID: tool.id) }.buttonStyle(SamLinearKeyButtonStyle.compact)
        }
        // The row takes only an SF Symbol, so the app's own glyph goes over that empty 14 pt slot.
        .overlay(alignment: .leading) {
            tool.glyph?.renderingMode(.template).resizable().scaledToFit().foregroundStyle(SamLinearColor.panelMuted)
                .frame(width: 14, height: 14).padding(.leading, SamLinearMetrics.panelRowInset)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .accessibilityIdentifier("tray.separate.\(tool.id)")
    }
}

struct MainOpenToolButton: View {
    let toolID: String?
    var toolName: String? = nil
    var title = "Open"
    var style = SamLinearButtonStyle.Kind.raised
    @State private var settings = SettingsManager.shared

    var body: some View {
        let resolvedToolName = toolName ?? toolID.flatMap { ToolRegistry.tool(for: $0)?.name } ?? "selected tool"
        Button(title) {
            guard let toolID else { return }
            ToolActionRouter.shared.open(toolID: toolID)
        }
        .buttonStyle(SamLinearButtonStyle(style))
        .disabled(toolID == nil || !settings.isToolEnabled(toolID ?? "") || settings.isToolTransitioning(toolID ?? ""))
        .accessibilityIdentifier("tool.\(toolID ?? "none").launch")
        .accessibilityLabel("Open \(resolvedToolName)")
        .help("Open \(resolvedToolName)")
    }
}

/// The tool page "Launch tile": opens the tool, and shows its global shortcut when one is on.
struct MainLaunchTile: View {
    let tool: any Tool
    @State private var settings = SettingsManager.shared
    @State private var shortcuts = GlobalShortcutManager.shared

    static func action(for toolID: String) -> GlobalShortcutAction? {
        switch toolID {
        case "color-picker": .colorPicker
        case "text-extractor": .textExtractor
        #if MPT_EXTRAS
        case "portman": .portman
        #endif
        case "stage-manager": .stageManagerToggle
        default: GlobalShortcutAction.allCases.first { $0.toolID == toolID && $0 != .mainPanel }
        }
    }

    /// The tool's current global shortcut, or nil when it is off or unset. Awake's menu command is fixed.
    static func activeShortcut(for toolID: String, in shortcuts: GlobalShortcutManager) -> String? {
        if toolID == "awake" { return "⌃⌥⌘A" }
        return action(for: toolID).flatMap { shortcuts.isEnabled($0) && shortcuts.shortcut(for: $0).isSet
            ? shortcuts.shortcut(for: $0).display : nil }
    }

    var body: some View {
        let active = Self.action(for: tool.id).flatMap { shortcuts.isEnabled($0) && shortcuts.shortcut(for: $0).isSet ? $0 : nil }
        let isAwake = tool.id == "awake"
        let isStageManager = tool.id == "stage-manager"
        SamLinearLaunchTile(shortcut: isAwake ? Self.activeShortcut(for: tool.id, in: shortcuts) : active.map { shortcuts.shortcut(for: $0).display },
                                caption: isAwake ? "Show in menu bar"
                                    : isStageManager ? "Toggle current display"
                                    : active.map { $0 == .portman ? "Open \(tool.name)" : $0.title } ?? "Open \(tool.name)",
                                name: tool.name) {
            // Awake and Stage Manager have no standalone window.
            if isAwake { MainMenuBarController.shared.showAwakeRow() }
            else if isStageManager { ToolActionRouter.shared.execute(ToolActionRequest(action: .stageManagerToggle)) }
            else { ToolActionRouter.shared.open(toolID: tool.id) }
        }
        .disabled(!settings.isToolEnabled(tool.id) || settings.isToolTransitioning(tool.id))
        .accessibilityIdentifier("tool.\(tool.id).launch")
    }
}

struct MainToolContextMenu: View {
    let tool: any Tool
    let select: () -> Void
    @AppStorage("main.favorites") private var storedFavorites = "[]"
    @State private var settings = SettingsManager.shared

    var body: some View {
        let favorites = MainCatalog.favorites(from: storedFavorites)
        Button("Settings") {
            ToolPages.openSettings(for: tool.id)
            MainToolTab.select(.settings, for: tool.id)
            select()
        }
        if let app = tool as? SeparateAppTool, app.isOnlyWindow {
            Button("Open") { SeparateApps.shared.openWindow(of: app) }
        } else if let app = tool as? SeparateAppTool {
            let isOn = SeparateApps.shared.isRunning(app)
            Button(isOn ? "Disable" : "Enable") {
                Task {
                    do { try await SeparateApps.shared.setRunning(!isOn, app) }
                    catch { LogManager.shared.warning("\(app.name) did not quit: \(error.localizedDescription)", source: "SeparateApps") }
                }
            }
        } else {
            MainOpenToolButton(toolID: tool.id, toolName: tool.name)
            Button(settings.isToolEnabled(tool.id) ? "Disable" : "Enable") {
                settings.setToolEnabled(!settings.isToolEnabled(tool.id), for: tool.id)
            }.disabled(settings.isToolTransitioning(tool.id))
        }
        Button(favorites.contains(tool.id) ? "Remove favorite" : "Add favorite") {
            storedFavorites = MainCatalog.storing(
                favorites: MainCatalog.setting(favorite: !favorites.contains(tool.id), for: tool.id, in: favorites))
        }
    }
}
