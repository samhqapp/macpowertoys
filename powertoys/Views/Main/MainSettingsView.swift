import SwiftUI
import SamUI
import ServiceManagement

struct MainSettingsView: View {
    @Binding var tab: MainSettingsTab
    var showManual: (String) -> Void = { _ in }

    var body: some View {
        SamLinearPaneBody {
            switch tab {
            case .general: MainGeneralSettings()
            case .marketplace: MarketplaceSettingsView()
            #if MPT_PRO
            case .agents: AgentSettingsView()
            #endif
            case .about: MainAboutSettings(showManual: showManual)
            }
        }
        .accessibilityIdentifier("main.settings.\(tab.rawValue)")
    }

    static let tabs = MainSettingsTab.visible().map { SamTab($0, $0.title) }
}

private struct MainGeneralSettings: View {
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.dark
    @AppStorage("app.closeMainWindowAfterOpeningTool") private var closeMainAfterOpen = false
    @AppStorage("app.showTray") private var showTray = true
    @AppStorage(TrayHomeView.processesKey) private var topProcesses = false
    @AppStorage(IndividualMenuBarController.animatedIconsKey) private var animatedIcons = true
    @AppStorage(DailyCounts.storageKey) private var shareDailyCounts = true
    @State private var sync = SettingsSyncManager.shared
    @State private var shortcuts = GlobalShortcutManager.shared
    @State private var showSyncConflict = false
    private var loginStatus: SMAppService.Status { LoginItemStatus.shared.status }
    private var opensAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionGap) {
            appearanceCard
            launchCard
            shortcutCard
            privacyCard
            #if MPT_PRO
            LegacyInputRemovalRow()
            #endif
            AdvancedSettings { advancedCard }
        }
        .onChange(of: appearance) { _, value in value.apply() }
        .onChange(of: shareDailyCounts) { _, value in DailyCounts.setEnabled(value) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await LoginItemStatus.shared.refresh() }
        }
        .task { await LoginItemStatus.shared.refresh() }
        .confirmationDialog("iCloud already contains MacPowerToys settings", isPresented: $showSyncConflict,
                            titleVisibility: .visible) {
            Button("Use iCloud Settings") { sync.resolveConflict(useCloud: true) }
            Button("Replace iCloud with This Mac", role: .destructive) { sync.resolveConflict(useCloud: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use the settings in iCloud, or replace them with this Mac's settings.")
        }
    }

    private var appearanceCard: some View {
        MainSection(title: "Appearance and menu bar") {
            VStack(spacing: 0) {
                SamSettingRow("Appearance", controlWidth: SamCatalogMetrics.placementWidth) {
                    SamSegmented(choices: AppAppearance.allCases.map { ($0, $0.title) },
                                     selection: $appearance, accessibilityLabel: "Appearance")
                }
                SamSettingRow("Show the menu bar icon",
                                  help: "This switch controls MacPowerToys. macOS can hide the icon in System Settings > Menu Bar > Allow in the Menu Bar. If the menu bar is full, hide or move other items to make room.",
                                  separator: !Companion.isActive) {
                    HStack(spacing: SamMetrics.actionSpacing) {
                        Button("System Settings") {
                            // settings-link: not a permission (Menu Bar page)
                            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(SamButtonStyle(.link, horizontalPadding: 0))
                        .help("Open System Settings, then choose Menu Bar")
                        Toggle("Show the menu bar icon", isOn: $showTray).labelsHidden().toggleStyle(SamSwitchStyle())
                    }
                }
                if !Companion.isActive {
                    SamSettingRow("Top processes in the menu",
                                  help: "Shows the name, CPU and memory of your busiest apps in the menu. It stays on this Mac.",
                                  separator: false) {
                        Toggle("Top processes in the menu", isOn: $topProcesses).labelsHidden().toggleStyle(SamSwitchStyle())
                    }
                }
            }
        }
    }

    private var advancedCard: some View {
        MainSection(title: "Windows and animation") {
            VStack(spacing: 0) {
                SamSettingRow("Close this window after opening a tool") {
                    Toggle("Close this window after opening a tool", isOn: $closeMainAfterOpen)
                        .labelsHidden().toggleStyle(SamSwitchStyle())
                }
                SamSettingRow("Animated menu bar icons",
                                  help: "Lets a tool's menu bar icon move while it works, such as Awake's rays while it keeps the Mac awake. Each tool also has its own switch.",
                                  separator: false) {
                    Toggle("Animated menu bar icons", isOn: $animatedIcons)
                        .labelsHidden().toggleStyle(SamSwitchStyle())
                }
            }
        }
    }

    private var launchCard: some View {
        MainSection(title: "Launch and iCloud") {
            VStack(spacing: 0) {
                if WindowOnlyApp.offersOpenAtLogin(Companion.toolID, isOn: opensAtLogin) {
                    SamSettingRow("Open at login") {
                        Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setOpenAtLogin))
                            .labelsHidden().toggleStyle(SamSwitchStyle())
                    }
                }
                if loginStatus == .requiresApproval {
                    SamBanner("Allow MacPowerToys in Login Items to finish setup.", tone: .warning) {
                        Button("Open Login Items") { PermissionCenter.shared.openLoginItems() }
                    }.padding(SamMetrics.cardPadding)
                }
                if let loginError {
                    SamBanner(loginError, tone: .error).padding(SamMetrics.cardPadding)
                }
                SamSettingRow("Sync settings via iCloud",
                                  caption: syncCaption,
                                  help: "Syncs safe preferences and marketplace sources. Credentials, histories, file paths, installed apps, and catalog URLs with a query such as ?token= stay on this Mac.",
                                  separator: false) {
                    Toggle("Sync settings via iCloud", isOn: Binding(get: { sync.isAvailable && sync.isEnabled }, set: { enabled in
                        if enabled { showSyncConflict = sync.enable() == .conflict }
                        else { sync.disable() }
                    })).labelsHidden().toggleStyle(SamSwitchStyle()).disabled(!sync.isAvailable)
                }
            }
        }
    }

    private var syncCaption: String? {
        if !sync.isAvailable { return "iCloud sync is not available in this build." }
        return sync.isWaitingToSync ? "Offline. Your last change is not in iCloud yet." : nil
    }

    private var shortcutCard: some View {
        MainSection(title: "Menu shortcut") {
            VStack(spacing: 0) {
                SamSettingRow("Enable shortcut") {
                    Toggle("Enable the menu shortcut", isOn: Binding(
                        get: { shortcuts.isEnabled(.mainPanel) },
                        set: { shortcuts.setEnabled($0, for: .mainPanel) }
                    )).labelsHidden().toggleStyle(SamSwitchStyle())
                }
                SamSettingRow("Keyboard shortcut", help: "Opens the \(AppIdentity.displayName) menu from any app.",
                                  separator: false) {
                    ShortcutRecorderField(action: .mainPanel).disabled(!shortcuts.isEnabled(.mainPanel))
                }
                ShortcutPermissionNotice(action: .mainPanel)
            }
        }
    }

    private var privacyCard: some View {
        MainSection(title: "Privacy") {
            SamSettingRow("Share anonymous usage",
                              help: "Once a day, sends the app version, macOS version, chip type, and a random ID that changes every 90 days to crumb.samhq.app. No name, email, or files, and your IP address is not stored. Crash reports are sent only when you click Send.",
                              separator: false) {
                Toggle("Share anonymous usage", isOn: $shareDailyCounts)
                    .labelsHidden().toggleStyle(SamSwitchStyle())
            }
        }
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        Task {
            do {
                try await LoginItemStatus.set(enabled)
                loginError = nil
            } catch {
                loginError = "Could not change Login Items: \(error.localizedDescription)"
            }
            await LoginItemStatus.shared.refresh()
        }
    }
}

private struct MainAboutSettings: View {
    let showManual: (String) -> Void
    @State private var updates = HostUpdateChecker.shared

    var body: some View {
        SamAboutSettingsSection(info: MacPowerToysAbout.info, update: MacPowerToysAbout.update(updates)) {
            MainSection(title: "Using \(AppIdentity.displayName)") {
                SamSettingRow("Tool manuals", controlWidth: SamCatalogMetrics.placementWidth, separator: false) {
                    SamMenuButton("Open a manual", variant: .raised, items: ToolRegistry.allTools.map { tool in
                        .item(SamPopupMenuItem(tool.name) { showManual(tool.id) })
                    })
                }
            }
            Text("Closing a window leaves enabled background tools running. Choose Quit \(AppIdentity.displayName) to stop them. Each tool's How to use section explains its actions and background work.")
                .samText(.caption)
        }
    }
}
