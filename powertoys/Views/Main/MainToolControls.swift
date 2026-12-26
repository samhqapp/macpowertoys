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

struct MainToolEnableSwitch: View {
    let tool: any Tool
    @State private var settings = SettingsManager.shared

    var body: some View {
        HStack(spacing: 8) {
            Text(settings.isToolEnabled(tool.id) ? "On" : "Off").linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                .accessibilityHidden(true)
            Toggle("Enable \(tool.name)", isOn: MainToolEnablement.binding(for: tool.id, settings: settings))
                .toggleStyle(SamLinearSwitchStyle()).labelsHidden()
                .disabled(settings.isToolTransitioning(tool.id))
                .accessibilityIdentifier("tool.\(tool.id).enabled")
        }
    }
}

/// The same switch for a separate app: on while the app runs.
struct SeparateAppSwitch: View {
    let tool: SeparateAppTool
    @State private var apps = SeparateApps.shared
    @State private var failure: String?

    var body: some View {
        let isOn = apps.isRunning(tool)
        HStack(spacing: 8) {
            Text(isOn ? "On" : "Off").linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).accessibilityHidden(true)
            Toggle("Enable \(tool.name)", isOn: Binding(get: { isOn }, set: { on in
                Task { do { try await apps.setRunning(on, tool) } catch { failure = error.localizedDescription } }
            }))
            .toggleStyle(SamLinearSwitchStyle()).labelsHidden()
            .disabled(apps.switching.contains(tool.id))
            .help(isOn ? "Quit \(tool.name) and take it out of Login Items" : "Start \(tool.name)")
            .accessibilityIdentifier("tool.\(tool.id).enabled")
        }
        .alert("\(tool.name) did not quit", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }
}

/// The separate apps whose icon the user moved into the MacPowerToys menu, each with the first thing it can open.
struct SeparateAppMenuRows: View {
    @State private var apps = SeparateApps.shared

    var body: some View {
        ForEach(apps.tools.filter { $0.page?.isInCombinedMenu == true }, id: \.id) { tool in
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
            else if isStageManager { StageManagerService.shared.toggleCurrentMonitor() }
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
        if let app = tool as? SeparateAppTool {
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
