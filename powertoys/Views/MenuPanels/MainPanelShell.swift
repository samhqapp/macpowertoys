import SamUI
import SwiftUI

nonisolated struct TrayTab: RegisteredID, Identifiable, Sendable {
    let rawValue: String
    private init(_ id: String) { rawValue = id }
    static let home = Self("home")
    static let cloudSync = Self("rclone")
    static let inputDevices = Self("input-devices")
    static let stageManager = Self("stage-manager")
    /// Pro only: the tab shows when the Pro build registers Open With and it is on.
    static let openWith = Self("open-with")
    private static let builtIns: [Self] = [.home, .cloudSync, .inputDevices, .stageManager, .openWith]
    static let allCases = builtIns + AppletHooks.all.filter { $0.panel != nil }
        .map { Self($0.id) }.filter { !builtIns.contains($0) }
    /// The tab of a separate app. It is not in `allCases`, because apps come and go while MacPowerToys runs.
    static func separate(_ toolID: String) -> Self { Self(toolID) }
    @MainActor static var separate: [Self] { CombinedMenuApps.tabs(SeparateApps.shared.tools).map { .separate($0.id) } }

    var id: String { rawValue }

    @MainActor var title: String {
        switch self {
        case .home: "Home"
        case .cloudSync: "RSync UI"
        case .inputDevices: "Input Control"
        case .stageManager: "Window Control"
        case .openWith: "Open With"
        default: ToolRegistry.tool(for: rawValue)?.name ?? rawValue
        }
    }

    @MainActor var symbol: String {
        ToolGlyph(rawValue: rawValue)?.symbol ?? ToolRegistry.tool(for: rawValue)?.icon ?? "square.grid.2x2"
    }

    var toolID: String? { self == .home ? nil : rawValue }
    /// What the panel's Open arrow opens on this tab.
    var openToolID: String { toolID ?? "main" }

    var panelID: String {
        self == .cloudSync ? "cloud-sync" : rawValue
    }

    init?(panelID: String) {
        self.init(rawValue: panelID == "cloud-sync" ? Self.cloudSync.rawValue : panelID)
    }
}

/// The combined menu panel: the toolbar with the tab icons, Settings, and Open App, then the
/// selected tab's body. Only the selected tab is mounted; Quit lives in the status item's context menu.
struct TrayPopoverView: View {
    private let diagnostic: Bool
    @AppStorage("tray.selectedTab.v2") private var selectedTabID = TrayTab.home.rawValue
    @AppStorage("tray.tabOrder.v2") private var storedTabOrder = ""
    @Environment(\.samMenuMaximumHeight) private var suppliedCeiling
    @State private var cloudJobs: [TransferJob]
    @State private var preparedHomeTools: [String] = []
    @State private var preparedTabs: [TrayTab] = [.home]
    @State private var resize = MainPanelResize()

    init(diagnostic: Bool = false) {
        self.diagnostic = diagnostic
        let order = UserDefaults.standard.string(forKey: "tray.tabOrder.v2") ?? ""
        _preparedHomeTools = State(initialValue: Self.homeToolIDs())
        _preparedTabs = State(initialValue: Self.tabs(order: order))
        _cloudJobs = State(initialValue: TrayPopoverLayout.visibleTransferJobs(RcloneJobManager.current?.jobs ?? []))
    }

    static func homeToolIDs() -> [String] {
        TrayPopoverLayout.homeToolIDs.filter { id in
            IndividualMenuBarTool(rawValue: id)?.usesMenuBarMode(.combined, enabled: SettingsManager.shared.isToolEnabled(id)) == true
        }
    }

    private static func tabs(order: String) -> [TrayTab] {
        let available = TrayPopoverLayout.defaultComplexTabs.filter { tab in
            guard let toolID = tab.toolID,
                  SettingsManager.shared.isToolEnabled(toolID),
                  ToolRegistry.tool(for: toolID)?.hasTrayTab == true else {
                return false
            }
            if let menuBarTool = IndividualMenuBarTool(rawValue: toolID) {
                return menuBarTool.usesMenuBarMode(.combined, enabled: true)
            }
            return true
        }
        return TrayPopoverLayout.orderedTabs([.home] + available + TrayTab.separate, savedIDs: TrayPopoverLayout.ids(order))
    }

    private var tabs: [TrayTab] { preparedTabs }
    private var selectedTab: TrayTab {
        guard let tab = tabs.first(where: { $0.rawValue == selectedTabID }),
              tab.toolID.map(SettingsManager.shared.isToolEnabled) ?? true else { return .home }
        return tab
    }
    private var panelCeiling: CGFloat {
        suppliedCeiling ?? (NSScreen.main?.visibleFrame.height ?? 800) * TrayPopoverLayout.heightFraction
    }

    var body: some View {
        let applet = AppletHooks.find(selectedTab.rawValue)
        let width = TrayPopoverLayout.width(for: applet, combined: true)
        MainPanelFrame(maximumHeight: TrayPopoverLayout.maximumBodyHeight(panelCeiling: panelCeiling),
                       width: width,
                       tabs: tabs, selection: Binding(get: { selectedTab }, set: { select($0) }),
                       onMove: move, openSettings: openSettings, openApp: openApp,
                       windowApps: CombinedMenuApps.windows(SeparateApps.shared.tools), resize: resize) {
            let app = SeparateApps.shared.tool(selectedTab.rawValue)
            MainPanelScrollBody(width: width - 2 * TrayPopoverLayout.style.bodyInset, reachesEdges: app != nil) {
                if let panel = applet?.panel { panel(false) }
                else if let app { SeparateAppTabView(tool: app, model: .of(app.bundleID)).id(app.id) }
                else { builtInTab }
            }
        }
        .samLiveUpdates()
        .samPanelTimings(panel: "main", tab: selectedTab.panelID)
        .focusedValue(\.appOpenSettings, openSettings)
        .onOpenToolPage(diagnostic ? "menu.main" : nil) { id in
            if let tab = tabs.first(where: { $0.panelID == id }) { select(tab) }
        }
        .onAppear(perform: prepareTabs)
        .onChange(of: TrayTab.separate) { prepareTabs() }
        .onChange(of: MainPanelAwakeMark.shared.pending) { _, pending in if pending && !diagnostic { select(.home) } }
        .onChange(of: storedTabOrder) { prepareTabs() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            prepareTabs()
        }
    }

    @ViewBuilder
    private var builtInTab: some View {
        switch selectedTab {
        case .home:
            TrayHomeView(toolIDs: preparedHomeTools)
        case .cloudSync:
            CloudSyncTrayView(jobs: $cloudJobs)
        case .inputDevices:
            InputDevicesTrayView()
        case .stageManager:
            ProPackage.gate("stage-manager", panel: true, AnyView(StageManagerTrayView()))
        case .openWith:
            ProPackage.trayView(for: TrayTab.openWith.rawValue)
        default: EmptyView()
        }
    }

    private func openApp() {
        ToolActionRouter.shared.openFromPanel(toolID: selectedTab.openToolID)
    }

    private func openSettings() {
        ToolActionRouter.shared.openFromPanel(toolID: "main", page: "settings")
    }

    private func select(_ tab: TrayTab) {
        guard tab != selectedTab else { return }
        if !SamPanelTimings.shared.hasPending("main", tab: tab.panelID) {
            SamPanelTimings.shared.begin(panel: "main", operation: .tabSwitch, tab: tab.panelID)
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            resize.begin()
            selectedTabID = tab.rawValue
        }
    }

    private func prepareTabs() {
        let home = Self.homeToolIDs()
        let available = Self.tabs(order: storedTabOrder)
        if preparedHomeTools != home { preparedHomeTools = home }
        if preparedTabs != available { preparedTabs = available }
        guard !tabs.contains(where: { $0.rawValue == selectedTabID }) else { return }
        selectedTabID = TrayTab.home.rawValue
    }

    private func move(from source: Int, to destination: Int) {
        guard tabs.indices.contains(source), tabs.indices.contains(destination), source != destination else { return }
        var ids = tabs.map(\.rawValue)
        ids.insert(ids.remove(at: source), at: destination)
        storedTabOrder = TrayPopoverLayout.savedOrder(ids, keeping: TrayPopoverLayout.ids(storedTabOrder)).joined(separator: ",")
    }
}

/// The v15 panel frame: the toolbar with the tab icons, Settings, and Open App above the body regions.
struct MainPanelFrame<Regions: View>: View {
    let maximumHeight: CGFloat
    var width: CGFloat = TrayPopoverLayout.width
    let tabs: [TrayTab]
    @Binding var selection: TrayTab
    let onMove: (Int, Int) -> Void
    let openSettings: () -> Void
    let openApp: () -> Void
    var windowApps: [SeparateAppTool] = []
    var resize = MainPanelResize()
    @ViewBuilder let regions: Regions

    var body: some View {
        TimelineView(.animation(paused: resize.start == nil)) { frame in panel(resize.progress(at: frame.date)) }
            // Also ends a move without frames: the menu can close on the way.
            .task(id: resize.number) {
                guard (try? await Task.sleep(for: MainPanelResize.settling)) != nil else { return }
                if resize.start != nil { guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return } }
                resize.settle()
            }
            .fixedSize(horizontal: false, vertical: true)
            .samDensity(.compact)
            .samNeutralControls()
            .samFocusPolicy()
            .samAppAppearance()
            .transaction { $0.animation = nil }
    }

    private func panel(_ progress: CGFloat) -> some View {
        SamLinearPanel(style: TrayPopoverLayout.style, width: MainPanelResize.between(resize.start?.width, width, progress)) {
            SamLinearPanelFooter(edge: .top) {
                if Companion.isActive {
                    HStack(spacing: SamLinearMetrics.rowGap) {
                        CompanionPanelIcon()
                        Text(AppIdentity.displayName).linearText(weight: .semibold).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                } else {
                    SamLinearIconTabs(tabs: menuTabs, selection: $selection, onMove: onMove)
                }
            } trailing: {
                AttentionBell()
                MainPanelTrack(windowApps: windowApps,openSettings: openSettings, openApp: openApp)
            }
        } content: {
            let inset = 2 * TrayPopoverLayout.style.bodyInset
            MainPanelResizeLayout(width: width - inset, startHeight: resize.start?.height, target: resize.target, progress: progress) {
                MainPanelBodyLayout(maximumHeight: maximumHeight) { regions }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { resize.follow($0) }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) {
                resize.shown = CGSize(width: $0.width + inset, height: $0.height)
            }
        }
        .onChange(of: progress) { if progress == 1 { resize.end() } }
    }

    private var menuTabs: [SamMenuTab<TrayTab>] {
        tabs.map { tab in
            SamMenuTab(tab, tab.title, systemImage: tab.symbol,
                       image: ToolGlyph(rawValue: tab.rawValue)?.assetImage ?? SeparateApps.shared.tool(tab.rawValue)?.glyph?.renderingMode(.template),
                       accessibilityIdentifier: "tray.tab.\(tab.rawValue)")
        }
    }
}

/// A separate app's own icon beside its name in its panel.
struct CompanionPanelIcon: View {
    /// Read once from this copy's file: an install replaces the app while it runs, and macOS then hands out a folder icon.
    static let image = ((Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String)
        .flatMap { Bundle.main.url(forResource: $0, withExtension: "icns") }.flatMap(NSImage.init(contentsOf:))
        ?? NSApp.applicationIconImage ?? NSImage()).smoothed()

    var body: some View {
        Image(nsImage: Self.image).resizable()
            .frame(width: SamLinearMetrics.navIcon, height: SamLinearMetrics.navIcon).accessibilityHidden(true)
    }
}

/// The tab body: natural height, scrolling only when the panel reaches its display ceiling.
struct MainPanelScrollBody<Content: View>: View {
    var width: CGFloat = TrayPopoverLayout.bodyWidth
    /// The content may draw over the panel's side margins. Its cards keep them.
    var reachesEdges = false
    @ViewBuilder let content: Content

    var body: some View {
        let inset = TrayPopoverLayout.style.bodyInset
        ScrollView(.vertical) {
            content.frame(width: width).padding(.horizontal, reachesEdges ? inset : 0)
        }
        .scrollBounceBehavior(.basedOnSize)
        .samScrollIndicators(axes: .vertical, gutter: reachesEdges ? 0 : inset)
        .padding(.horizontal, reachesEdges ? -inset : 0)
        .layoutValue(key: MainPanelScrollingBody.self, value: true)
    }
}

/// Marks the one region of the panel body that scrolls once the panel reaches its display ceiling.
struct MainPanelScrollingBody: LayoutValueKey {
    static let defaultValue = false
}

/// Stacks the fixed regions and the scrolling body 12 pt apart. Every region keeps its natural height; the
/// scrolling body gets what remains under `maximumHeight`, so the panel height is known in the first layout pass.
struct MainPanelBodyLayout: Layout {
    let maximumHeight: CGFloat

    /// The region heights for one width. SwiftUI makes a new cache when a region, its size, or `maximumHeight` changes.
    struct Cache {
        var width: CGFloat?
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? TrayPopoverLayout.bodyWidth
        let heights = resolvedHeights(subviews, width: width, cache: &cache)
        let gap = CGFloat(max(0, heights.filter { $0 > 0 }.count - 1)) * TrayPopoverLayout.style.blockGap
        return CGSize(width: width, height: heights.reduce(0, +) + gap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, resolvedHeights(subviews, width: bounds.width, cache: &cache)) where height > 0 {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + TrayPopoverLayout.style.blockGap
        }
    }

    private func resolvedHeights(_ subviews: Subviews, width: CGFloat, cache: inout Cache) -> [CGFloat] {
        if cache.width == width { return cache.heights }
        let natural = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let fixed = zip(subviews, natural).filter { !$0.0[MainPanelScrollingBody.self] }.map(\.1).reduce(0, +)
        let gapTotal = CGFloat(max(0, natural.filter { $0 > 0 }.count - 1)) * TrayPopoverLayout.style.blockGap
        let room = max(0, maximumHeight - fixed - gapTotal)
        cache.width = width
        cache.heights = zip(subviews, natural).map { $0.0[MainPanelScrollingBody.self] ? min($0.1, room) : $0.1 }
        return cache.heights
    }
}

struct IndividualToolMenuPanel: View {
    let tool: IndividualMenuBarTool
    @State private var cloudJobs: [TransferJob]

    init(tool: IndividualMenuBarTool) {
        self.tool = tool
        _cloudJobs = State(initialValue: tool == .cloudSync
            ? TrayPopoverLayout.visibleTransferJobs(RcloneJobManager.shared.jobs) : [])
    }

    var body: some View {
        if tool == .textExtractor, SettingsManager.shared.isToolEnabled(tool.id) { panel.modifier(TextExtractorPanelOverlay()) }
        else { panel }
    }

    @ViewBuilder
    private var panel: some View {
        let applet = AppletHooks.find(tool.id)
        Group {
            if applet?.drawsOwnPanel == true, SettingsManager.shared.isToolEnabled(tool.id), let ownPanel = applet?.panel {
                ownPanel(true)
                    .fixedSize(horizontal: false, vertical: true)
                    .samDensity(.compact)
                    .samNeutralControls()
                    .samFocusPolicy()
                    .samAppAppearance()
                    .samLiveUpdates()
            } else {
                barPanel(applet)
            }
        }
        .environment(\.samLinearPanelSurface, applet?.glassPanel == true ? .glass : .solid)
        .samPanelTimings(panel: tool.id, tab: tool.id)
        .focusedValue(\.appOpenSettings) {
            ToolActionRouter.shared.open(toolID: tool.id, page: "settings")
        }
    }

    /// Opens the window of a separate app. While the MacPowerToys menu holds the app, the button is there (`CombinedMenuApps.windows`).
    /// Without MacPowerToys, the arrow opens that window already.
    private var windowButton: String? {
        #if MPT_EXTRAS
        guard SeparateAppSettings.hasMacPowerToys, !SeparateAppSettings.menuBarMode.includes(.combined) else { return nil }
        return SeparateAppPage.named(AppletHooks.find(tool.id)?.menuButton)
        #else
        return nil
        #endif
    }

    private func barPanel(_ applet: AppletHooks?) -> some View {
        SamLinearMenuPanel(width: TrayPopoverLayout.width(for: applet)) {
            HStack(spacing: SamLinearMetrics.rowGap) {
                if let logo = ToolRegistry.builtInTools.first(where: { $0.id == tool.id }) {
                    ToolIconView(tool: logo, size: SamLinearMetrics.navIcon).accessibilityHidden(true)
                } else if Companion.isActive {
                    CompanionPanelIcon()
                }
                Text(tool.title).linearText(weight: .semibold).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } trailing: {
            AttentionBell()
            SamLinearIconTrack {
                if let windowButton {
                    SamLinearIconButton(systemImage: ToolRegistry.tool(for: tool.id)?.icon ?? "macwindow", help: windowButton, size: SamLinearMetrics.iconTab) {
                        ToolActionRouter.shared.openFromPanel(toolID: tool.id, page: SeparateAppPage.windowPage)
                    }
                    .accessibilityIdentifier("tray.window.\(tool.id)")
                }
                SamLinearIconButton(systemImage: "gearshape", help: "Open Settings", size: SamLinearMetrics.iconTab) {
                    ToolActionRouter.shared.openFromPanel(toolID: tool.id, page: "settings")
                }
                SamLinearIconButton(systemImage: "arrow.up.right", help: "Open App", size: SamLinearMetrics.iconTab) {
                    ToolActionRouter.shared.openFromPanel(toolID: tool.id)
                }
                .accessibilityIdentifier("tray.\(tool.id).open-app")
            }
        } content: {
            if SettingsManager.shared.isToolEnabled(tool.id) {
                if let panel = applet?.panel { panel(true) }
                else { content }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tool {
        case .cloudSync:
            CloudSyncTrayView(jobs: $cloudJobs, showsOpenKey: false)
        case .awake:
            AwakeTrayRow()
        case .colorPicker:
            if let pro = ProPackage.trayView(for: tool.id) {
                pro
            } else {
                quickAction("Pick Color", symbol: ToolGlyph.colorPicker.symbol, action: .colorPickerPick)
            }
        case .textExtractor:
            TextExtractorPanel()
        case .inputDevices:
            InputDevicesTrayView(showsOpenKey: false)
        case .stageManager:
            ProPackage.gate("stage-manager", panel: true, AnyView(StageManagerTrayView()))
        case .ruler:
            quickAction("Open Ruler", symbol: ToolGlyph.ruler.symbol, action: .rulerOpen)
        default: EmptyView()
        }
    }

    private func quickAction(_ title: String, symbol: String, action: ToolActionID) -> some View {
        SamLinearActionBar([SamLinearAction(title, systemImage: symbol) {
            ToolActionRouter.shared.execute(ToolActionRequest(action: action))
        }])
    }
}
