import SwiftUI
import SamUI

/// `guide` is a one-shot request to open How to use and scroll a tool page to it.
enum MainToolTab: String {
    case settings, guide
    static func storageKey(for toolID: String) -> String { "main.tool.\(toolID).tab" }
    static func select(_ tab: Self, for toolID: String) {
        UserDefaults.standard.set(tab.rawValue, forKey: storageKey(for: toolID))
    }
}

/// A tool pane: the editorial header, the menu-bar placement, the tool's inline settings, then How to use at the bottom.
struct ToolAboutView: View {
    let toolId: String
    @AppStorage private var storedTab: String
    @State private var guideOpen = false
    private static let guideAnchor = "guide"

    init(toolId: String) {
        self.toolId = toolId
        _storedTab = AppStorage(wrappedValue: MainToolTab.settings.rawValue, MainToolTab.storageKey(for: toolId))
    }

    var body: some View {
        if let tool = ToolRegistry.tool(for: toolId) {
            ScrollViewReader { proxy in
                SamLinearEditorialBody {
                    header(tool)
                    if let menuTool = IndividualMenuBarTool(rawValue: tool.id) {
                        SamLinearAppletGroup { MainMenuBarPlacement(tool: menuTool) }
                    }
                    ToolSettingsContent(toolID: tool.id)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                } footer: {
                    if !tool.manual.isEmpty {
                        ToolHowToUse(manual: tool.manual, isExpanded: $guideOpen).id(Self.guideAnchor)
                    }
                }
                .onChange(of: storedTab, initial: true) { _, value in
                    guard MainToolTab(rawValue: value) != .settings else { return }
                    if MainToolTab(rawValue: value) == .guide {
                        guideOpen = true
                        DispatchQueue.main.async { proxy.scrollTo(Self.guideAnchor, anchor: .top) }
                    }
                    storedTab = MainToolTab.settings.rawValue
                }
            }
            .accessibilityIdentifier("tool.\(tool.id).page")
        } else {
            SamEmptyState("Unknown tool", systemImage: "questionmark.circle",
                              caption: "This tool is no longer installed.")
        }
    }

    private func header(_ tool: any Tool) -> some View {
        SamLinearToolHeader(tool.name, detail: tool.description) { size in
            ToolIconView(tool: tool, size: size)
        } actions: {
            MainLaunchTile(tool: tool)
        }
    }

}

/// The page footer on every tool page: the slim How to use link over the tool's checklists, closed by default.
struct ToolHowToUse: View {
    let manual: [ToolManualSection]
    @Binding var isExpanded: Bool

    var body: some View {
        SamLinearSlimDisclosure("How to use", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
                ForEach(manual) { section in
                    VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
                        if manual.count > 1 { Text(section.title).linearText(color: SamLinearColor.secondary) }
                        SamLinearChecklist(steps: section.steps, keys: section.keys, notes: section.notes)
                    }
                }
            }
        }
        .accessibilityIdentifier("tool.how-to-use")
    }
}

private struct MainMenuBarPlacement: View {
    let tool: IndividualMenuBarTool
    @AppStorage private var mode: MenuBarDisplayMode

    init(tool: IndividualMenuBarTool) {
        self.tool = tool
        _mode = AppStorage(wrappedValue: tool.displayMode(), tool.preferenceKey)
    }

    var body: some View {
        SamLinearAppletRow("Menu bar icon", systemImage: "menubar.rectangle") {
            SamLinearSegmented(choices: MenuBarDisplayMode.allCases.map { ($0, $0.title) },
                                   selection: $mode, accessibilityLabel: "Menu bar placement", sizing: .fitted)
                .accessibilityIdentifier("tool.\(tool.id).menu-bar-icon")
        }
        .onChange(of: mode) { _, _ in IndividualMenuBarController.shared.refresh() }
    }
}
