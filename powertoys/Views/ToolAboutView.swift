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

/// Single-page tools keep their settings and overview together.
struct ToolAboutView: View {
    let toolId: String
    @AppStorage private var storedTab: String
    @AppStorage private var storedPage: String
    @State private var guideOpen = false
    private static let guideAnchor = "guide"

    init(toolId: String) {
        self.toolId = toolId
        _storedTab = AppStorage(wrappedValue: MainToolTab.settings.rawValue, MainToolTab.storageKey(for: toolId))
        _storedPage = AppStorage(wrappedValue: "", ToolPages.storageKey(for: toolId))
    }

    var body: some View {
        if let tool = ToolRegistry.tool(for: toolId) {
            let page = ToolPages.page(storedPage, for: tool.id)
            ScrollViewReader { proxy in
                Group {
                    if page == ToolPages.overview {
                        overview(tool)
                    } else if ToolPages.fillsPane(page.id, for: tool.id) {
                        if SettingsManager.shared.isToolEnabled(tool.id) {
                            AppStorageContent(canvas: nil) { ProPackage.gate(tool.id, AnyView(RSyncMainPage(pageID: page.id))) }
                        } else {
                            SamLinearEditorialBody { ToolOffBanner(tool: tool) }
                        }
                    } else {
                        SamLinearEditorialBody {
                            ToolOffBanner(tool: tool)
                            ToolSettingsContent(toolID: tool.id, pageID: page.id)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                }
                // One identity for the pages that fill the pane, so a page switch does not stop their engine.
                .id(ToolPages.fillsPane(page.id, for: tool.id) ? "fills-pane" : page.id)
                .onChange(of: storedTab, initial: true) { _, value in
                    guard MainToolTab(rawValue: value) != .settings else { return }
                    if MainToolTab(rawValue: value) == .guide {
                        storedPage = ToolPages.overview.id
                        guideOpen = true
                        DispatchQueue.main.async { proxy.scrollTo(Self.guideAnchor, anchor: .top) }
                    }
                    storedTab = MainToolTab.settings.rawValue
                }
                .onChange(of: SeparateApps.shared.requestedSection, initial: true) { _, wanted in
                    guard let wanted, wanted.tool == tool.id else { return }
                    SeparateApps.shared.requestedSection = nil
                    DispatchQueue.main.async { proxy.scrollTo(SeparateAppSettingsView.anchor(wanted.id), anchor: .top) }
                }
            }
            .accessibilityIdentifier("tool.\(tool.id).page")
        } else {
            SamEmptyState("Unknown tool", systemImage: "questionmark.circle",
                              caption: "This tool is no longer installed.")
        }
    }

    private func overview(_ tool: any Tool) -> some View {
        SamLinearEditorialBody {
            header(tool)
            ToolOffBanner(tool: tool)
            // A separate app always has its own icon and no combined menu.
            // Text Extractor keeps this row under Advanced.
            if !Companion.isActive, !(tool is SeparateAppTool), let menuTool = IndividualMenuBarTool(rawValue: tool.id), menuTool != .textExtractor {
                SamLinearAppletGroup { MainMenuBarPlacement(tool: menuTool) }
                    .disabled(!SettingsManager.shared.isToolEnabled(tool.id))
            }
            if !ToolPages.drillsIn(tool.id), ToolPages.hasSettings(tool.id) {
                ToolSettingsContent(toolID: tool.id)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } footer: {
            if !tool.manual.isEmpty {
                ToolHowToUse(manual: tool.manual, isExpanded: $guideOpen).id(Self.guideAnchor)
            }
        }
    }

    private func header(_ tool: any Tool) -> some View {
        SamLinearToolHeader(tool.name, detail: tool.description) { size in
            ToolIconView(tool: tool, size: size)
        } actions: {
            if let app = tool as? SeparateAppTool { SeparateAppUninstallButton(tool: app) }
            // A tool without a window (Mic Control) and a separate app are already open here.
            if SettingsManager.shared.isToolEnabled(tool.id), !(tool is SeparateAppTool), AppletHooks.find(tool.id).map({ $0.openWindow != nil }) ?? true {
                if tool.id == TextExtractorTool.shared.id { TextExtractorLaunchTile() } else { MainLaunchTile(tool: tool) }
            }
        }
    }

}

/// The trash at the top right of a separate app's page.
struct SeparateAppUninstallButton: View {
    let tool: SeparateAppTool
    @State private var isAsking = false
    @State private var isBusy = false
    @State private var failure: String?

    var body: some View {
        SamLinearIconButton(systemImage: "trash", help: "Uninstall \(tool.name)", busy: isBusy ? "Uninstalling" : nil) { isAsking = true }
            .opacity(0.6)
            .accessibilityIdentifier("separate.\(tool.id).uninstall")
            .confirmationDialog("Uninstall \(tool.name)?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Uninstall", role: .destructive) {
                    isBusy = true
                    Task {
                        do { try await SeparateApps.shared.uninstall(tool) } catch { failure = error.localizedDescription }
                        isBusy = false
                    }
                }
            } message: {
                Text("This quits \(tool.name) and removes the app. Its settings stay on this Mac. If it changed other apps or macOS, turn that off in \(tool.name) first.")
            }
            .alert("\(tool.name) was not uninstalled", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") {}
            } message: { Text(failure ?? "") }
    }
}

/// The one state every page of a tool that is off shows (owner pick 2026-12-23, "Grayed settings"): this line over the
/// tool's real settings, which `ToolSettingsContent` disables.
struct ToolOffBanner: View {
    let tool: any Tool
    @State private var settings = SettingsManager.shared

    var body: some View {
        if !settings.isToolEnabled(tool.id) {
            SamLinearBanner(.info, title: "\(tool.name) is off", message: "Turn it on to change these settings.") {
                Button("Turn On") { settings.setToolEnabled(true, for: tool.id) }
                    .buttonStyle(SamLinearButtonStyle(.push))
                    .disabled(settings.isToolTransitioning(tool.id))
                    .accessibilityLabel("Turn on \(tool.name)")
            }
            .accessibilityIdentifier("tool.\(tool.id).off")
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

struct MainMenuBarPlacement: View {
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
