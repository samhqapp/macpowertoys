import AppKit
import SamUI
import SwiftUI

/// Main window tool page settings for Window Control, one sidebar page at a time (DESIGN.md v15 Sam UI Linear style).
struct StageManagerSettingsView: View {
    let page: WindowControlPage
    @State private var service = StageManagerService.shared
    @State private var settings = SettingsManager.shared
    @State private var permissions = PermissionCenter.shared
    @State private var selectedDisplayID: StageDisplayID?
    @State private var isConfirmingReset = false
    @State private var clearingList: AppList?

    private enum AppList: String, Identifiable {
        case pinned, excluded
        var id: String { rawValue }
        var keyPath: WritableKeyPath<StageManagerConfig, [String]> { self == .pinned ? \.pinnedBundleIDs : \.excludedBundleIDs }
    }

    private var activeDisplay: StageConnectedDisplay? {
        if let selectedDisplayID, let found = service.displayTracker.display(for: selectedDisplayID) {
            return found
        }
        return service.displayTracker.displays.first(where: \.isMain) ?? service.displayTracker.displays.first
    }

    private var isToolDisabled: Bool {
        !settings.isToolEnabled("stage-manager") || settings.isToolTransitioning("stage-manager")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) {
                switch page {
                case .stageManager:
                    statusBanners.samLinearAppletRailIndent()
                    displaysSection
                    behaviorSection
                case .windowManager: StageWindowShortcutsSection()
                case .appearance: stripSection
                case .shortcuts: shortcutsSection
                case .appRules: appRulesSection
                }
            }
            if page == .stageManager {
                Button("Reset Window Control Settings", role: .destructive) { isConfirmingReset = true }
                    .buttonStyle(SamLinearButtonStyle(.resetBlock))
                    .padding(.top, SamLinearMetrics.appletFooterGap)
                    .samLinearAppletRailIndent()
            }
        }
        .samLinearAppletRailPage()
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
        .disabled(isToolDisabled)
        .confirmationDialog("Reset Window Control settings?", isPresented: $isConfirmingReset) {
            Button("Reset", role: .destructive) { service.updateConfig { $0 = StageManagerConfig() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Turns Window Control off on every display and clears strip size, app rules, and behavior choices.") }
        .confirmationDialog("Clear \(clearingList?.rawValue ?? "") apps?", isPresented: Binding(
            get: { clearingList != nil }, set: { if !$0 { clearingList = nil } }
        ), presenting: clearingList) { list in
            Button("Clear", role: .destructive) { service.updateConfig { $0[keyPath: list.keyPath].removeAll() } }
            Button("Cancel", role: .cancel) {}
        } message: { list in
            Text(list == .pinned ? "Pinned apps go back to switching with their stage." : "Excluded apps join stages again.")
        }
        .onAppear {
            service.refreshStatus()
            if selectedDisplayID == nil {
                selectedDisplayID = activeDisplay?.id
            }
        }
    }

    // MARK: - Banners

    @ViewBuilder
    private var statusBanners: some View {
        if permissions.isMissing(.accessibility) {
            SamLinearBanner(
                .warning,
                title: "Accessibility access needed",
                message: "Window Control needs Accessibility to read, group, and switch windows on each display."
            ) {
                Button("Fix") { permissions.fixAccessibility() }
                    .buttonStyle(SamLinearKeyButtonStyle.compact)
            }
            .permissionWatch(.accessibility)
        }

        if permissions.isMissing(.screenRecording) {
            SamLinearBanner(
                .info,
                title: "Allow Screen Recording for live thumbnails",
                message: "Without Screen Recording, strip cards show app icons and window titles instead of live previews."
            ) {
                Button("Allow") { permissions.fixScreenRecording() }
                    .buttonStyle(SamLinearKeyButtonStyle.compact)
            }
            .permissionWatch(.screenRecording)
        }

        if service.appleStageManagerActive {
            SamLinearBanner(
                .warning,
                title: "macOS Stage Manager is currently on",
                message: "Turn off Apple's global Stage Manager so it does not conflict with per-monitor staging."
            ) {
                Button("Turn Off macOS Stage Manager") { service.disableAppleStageManager() }
                    .buttonStyle(SamLinearKeyButtonStyle.compact)
            }
        }
    }

    // MARK: - Per-Monitor Visual Map & Controls

    private var displaysSection: some View {
        SamLinearAppletSection("Displays", systemImage: "display.2") {
            StageDisplayMinis(
                displays: service.displayTracker.displays,
                config: service.config,
                selectedDisplayID: selectedDisplayID ?? activeDisplay?.id,
                recentApps: { id in service.recentSets(for: id).prefix(3).map(\.primaryBundleID) },
                onSelect: { selectedDisplayID = $0 }
            )
            .padding(SamLinearMetrics.appletRowPadding)

            if let display = activeDisplay {
                let dConfig = service.displayConfig(for: display)
                SamLinearAppletRow(
                    "Window Control",
                    detail: "Arranges your recent windows on \(display.name) into a single strip for less clutter and quick access.",
                    systemImage: "display"
                ) {
                    Toggle("Window Control on \(display.name)", isOn: Binding(
                        get: { dConfig.isEnabled },
                        set: { service.toggleDisplay(display, enabled: $0) }
                    ))
                    .toggleStyle(SamLinearSwitchStyle())
                    .labelsHidden()
                    .accessibilityIdentifier("stage-manager.display.\(display.id).enabled")
                }

                if dConfig.isEnabled {
                    SamLinearAppletRow(
                        "Show recent apps in Window Control",
                        detail: dConfig.autoHide == .alwaysHide ? "The strip shows when you move the pointer to the screen edge." : nil,
                        systemImage: "rectangle.leftthird.inset.filled"
                    ) {
                        Toggle("Show recent apps in Window Control", isOn: Binding(
                            get: { dConfig.autoHide != .alwaysHide },
                            set: { show in setAutoHide(show ? .smartOverlap : .alwaysHide, for: display) }
                        ))
                        .toggleStyle(SamLinearSwitchStyle())
                        .labelsHidden()
                    }

                    SamLinearAppletRow("Show windows from an application", systemImage: "macwindow.on.rectangle") {
                        SamLinearSelect(
                            choices: StageGroupingMode.allCases.map { ($0, $0.title) },
                            selection: configBinding(\.groupingMode),
                            accessibilityLabel: "Show windows from an application"
                        )
                    }

                    SamLinearAppletRow("Strip edge", systemImage: "sidebar.left") {
                        SamLinearSegmented(
                            choices: StageStripEdge.allCases.map { ($0, $0.title) },
                            selection: displayBinding(for: display, keyPath: \.stripEdge),
                            accessibilityLabel: "Strip edge",
                            sizing: .fitted
                        )
                    }

                    if dConfig.autoHide != .alwaysHide {
                        SamLinearAppletRow(
                            "Hide strip when a window covers it",
                            detail: "Slides the strip away while the stage's windows cover most of it.",
                            systemImage: "eye.slash"
                        ) {
                            Toggle("Hide strip when a window covers it", isOn: Binding(
                                get: { dConfig.autoHide == .smartOverlap },
                                set: { setAutoHide($0 ? .smartOverlap : .alwaysShow, for: display) }
                            ))
                            .toggleStyle(SamLinearSwitchStyle())
                            .labelsHidden()
                        }
                    }

                    if dConfig.autoHide == .alwaysShow {
                        SamLinearAppletRow(
                            "Keep stage windows clear of strip",
                            detail: "Nudges overlapping active windows clear of the strip edge.",
                            systemImage: "rectangle.inset.filled.and.person.filled"
                        ) {
                            Toggle("Reserve strip space", isOn: displayBinding(for: display, keyPath: \.reserveStripSpace))
                                .toggleStyle(SamLinearSwitchStyle())
                                .labelsHidden()
                        }
                    }

                    if display.dockSharesEdge(dConfig.stripEdge) {
                        SamLinearAppletRow(
                            "Dock shares this edge",
                            detail: "The strip stays inside the Dock margin, so both stay usable.",
                            systemImage: "dock.rectangle"
                        ) { EmptyView() }
                    }
                }
            }
        }
    }

    // MARK: - Strip

    private var stripSection: some View {
        SamLinearAppletSection("Strip", systemImage: "rectangle.leftthird.inset.filled") {
            SamLinearAppletRow(
                "Match macOS",
                detail: "Draws the strip exactly like Apple's Stage Manager. Only the strip size stays adjustable.",
                systemImage: "apple.logo"
            ) {
                Toggle("Match macOS", isOn: Binding(
                    get: { service.config.isMacOSLook },
                    set: { on in service.updateConfig { $0.matchesMacOS = on } }
                ))
                .toggleStyle(SamLinearSwitchStyle())
                .labelsHidden()
            }

            SamLinearAppletSliderRow(
                "Window contrast",
                value: Binding(
                    get: { service.config.stripStyle.windowContrast },
                    set: { value in service.updateConfig { $0.stripWindowContrast = value } }
                ),
                in: StageStripLook.windowContrastRange,
                step: StageStripLook.windowContrastStep,
                systemImage: "circle.lefthalf.filled"
            )
            .disabled(service.config.isMacOSLook)

            SamLinearAppletRow(
                "Strip size",
                detail: "Drag the strip's inner edge to make window sets smaller or larger.",
                systemImage: "arrow.left.and.right"
            ) {
                Button("Default Size") { service.updateConfig { $0.stripCardWidth = nil } }
                    .buttonStyle(SamLinearButtonStyle(.gray))
                    .disabled(service.config.stripCardWidth == nil)
            }

            SamLinearAppletRow("Visible sets", detail: "Extra sets scroll inside the strip.", systemImage: "square.stack") {
                SamStepperField(
                    "Visible sets",
                    value: configBinding(\.maxVisibleSets),
                    in: StageManagerConfig.minVisibleSets...StageManagerConfig.maxVisibleSetsLimit,
                    unit: "sets"
                )
                .fixedSize()
            }

            toggleRow(
                "Live strip thumbnail refresh",
                detail: "Refreshes visible strip cards every 3 seconds. Off uses snapshots on switch for lowest battery use.",
                systemImage: "video",
                keyPath: \.liveThumbnails
            )
        }
    }

    // MARK: - Behavior

    private var behaviorSection: some View {
        SamLinearAppletSection("Behavior", systemImage: "gearshape") {
            toggleRow(
                "Click wallpaper to show desktop",
                detail: "Click empty wallpaper on a managed display to clear the active stage; click again to bring it back.",
                systemImage: "menubar.dock.rectangle",
                keyPath: \.clickDesktopToShowDesktop
            )

            toggleRow(
                "Auto-pause for full-screen and games",
                detail: "Hides the strip and pauses work whenever a full-screen Space or game is active.",
                systemImage: "gamecontroller",
                keyPath: \.autoPauseForFullScreenAndGames
            )

            SamLinearAppletRow(
                "Shared-app parking",
                detail: "Used only when one app has windows on both a managed screen and a normal screen.",
                systemImage: "rectangle.split.2x1"
            ) {
                SamLinearSegmented(
                    choices: StageMultiMonitorFallback.allCases.map { ($0, $0.title) },
                    selection: configBinding(\.multiMonitorFallback),
                    accessibilityLabel: "Shared-app parking",
                    sizing: .fitted
                )
            }
        }
    }

    // MARK: - Pinned & Excluded Apps

    private var appRulesSection: some View {
        SamLinearAppletSection("App rules", systemImage: "app.badge.checkmark") {
            SamLinearAppletRow(
                "Pinned apps (always visible)",
                detail: service.config.pinnedBundleIDs.isEmpty
                    ? "None pinned. Pinned apps stay visible across stage switches."
                    : service.config.pinnedBundleIDs.map(appDisplayName).joined(separator: ", "),
                systemImage: "pin"
            ) {
                appMenu(.pinned) { service.pinBundleID($0) }
            }

            SamLinearAppletRow(
                "Excluded apps",
                detail: service.config.excludedBundleIDs.isEmpty
                    ? "None excluded. Excluded apps are completely ignored by Window Control."
                    : service.config.excludedBundleIDs.map(appDisplayName).joined(separator: ", "),
                systemImage: "nosign"
            ) {
                appMenu(.excluded) { service.excludeBundleID($0) }
            }
        }
    }

    private func appMenu(_ list: AppList, add: @escaping (String) -> Void) -> some View {
        SamMenuButton("Add App", systemImage: "plus", variant: .raised) {
            let current = service.config[keyPath: list.keyPath]
            var items: [SamPopupMenuEntry] = runningAppChoices(excluding: current).map { app in
                .item(SamPopupMenuItem(app.name, image: StageAppIconCache.icon(for: app.bundleID)) { add(app.bundleID) })
            }
            if !current.isEmpty {
                items.append(.separator())
                items.append(.item(SamPopupMenuItem(list == .pinned ? "Clear Pinned Apps" : "Clear Excluded Apps",
                                                    role: .destructive) { clearingList = list }))
            }
            return items
        }
    }

    // MARK: - Global Shortcuts

    private var shortcutsSection: some View {
        SamLinearAppletSection("Shortcuts", systemImage: "command") {
            SamLinearAppletRow("Toggle current display", systemImage: "keyboard") {
                ShortcutRecorderField(action: .stageManagerToggle)
            }
            SamLinearAppletRow("Switch to next stage", systemImage: "arrow.right.square") {
                ShortcutRecorderField(action: .stageManagerNext)
            }
        }
    }

    // MARK: - Helpers

    private func toggleRow(_ label: String, detail: String? = nil, systemImage: String, keyPath: WritableKeyPath<StageManagerConfig, Bool>) -> some View {
        SamLinearAppletRow(label, detail: detail, systemImage: systemImage) {
            Toggle(label, isOn: configBinding(keyPath))
                .toggleStyle(SamLinearSwitchStyle())
                .labelsHidden()
        }
    }

    private func configBinding<Value>(_ keyPath: WritableKeyPath<StageManagerConfig, Value>) -> Binding<Value> {
        Binding(
            get: { service.config[keyPath: keyPath] },
            set: { newValue in service.updateConfig { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func setAutoHide(_ mode: StageAutoHideMode, for display: StageConnectedDisplay) {
        displayBinding(for: display, keyPath: \.autoHide).wrappedValue = mode
    }

    private func displayBinding<Value>(
        for display: StageConnectedDisplay,
        keyPath: WritableKeyPath<StageDisplayConfig, Value>
    ) -> Binding<Value> {
        Binding(
            get: { service.displayConfig(for: display)[keyPath: keyPath] },
            set: { newValue in
                service.updateConfig { cfg in
                    var entry = cfg.displayConfig(for: display.id, name: display.name)
                    entry[keyPath: keyPath] = newValue
                    cfg.displays[display.id] = entry
                }
            }
        )
    }

    private func runningAppChoices(excluding existing: [String]) -> [(bundleID: String, name: String)] {
        let excluded = Set(existing)
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let id = app.bundleIdentifier,
                      !excluded.contains(id),
                      !StageManagerRules.isBuiltInIgnored(bundleID: id) else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    private func appDisplayName(_ bundleID: String) -> String {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
           let name = app.localizedName {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }
}
