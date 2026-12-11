import AppKit
import SamUI
import SwiftUI

/// Main window tool page settings for Stage Manager (DESIGN.md v15 Sam UI Linear style).
struct StageManagerSettingsView: View {
    @State private var service = StageManagerService.shared
    @State private var settings = SettingsManager.shared
    @State private var permissions = PermissionCenter.shared
    @State private var selectedDisplayID: StageDisplayID?
    @State private var showingAppPickerForPin = false
    @State private var showingAppPickerForExclude = false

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
        VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
            statusBanners
            displaysSection
            stripAppearanceSection
            behaviorSection
            appRulesSection
            shortcutsSection
            menuBarSection
            Button("Reset Stage Manager Settings", role: .destructive) {
                service.updateConfig { $0 = StageManagerConfig() }
            }
            .buttonStyle(SamLinearButtonStyle(.resetBlock))
        }
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
        .disabled(isToolDisabled)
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
                message: "Stage Manager needs Accessibility to read, group, and switch windows on each display."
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
        SamLinearAppletSection("Displays") {
            StageDisplayMapCanvas(
                displays: service.displayTracker.displays,
                config: service.config,
                selectedDisplayID: selectedDisplayID ?? activeDisplay?.id,
                onSelect: { selectedDisplayID = $0 }
            )
            .padding(.horizontal, SamLinearMetrics.appletRowPadding)
            .padding(.vertical, 12)

            if let display = activeDisplay {
                let dConfig = service.displayConfig(for: display)
                SamLinearAppletRow(
                    "Enable on \(display.name)",
                    detail: display.isMain ? "Main display · \(Int(display.frame.width))×\(Int(display.frame.height))" : "\(Int(display.frame.width))×\(Int(display.frame.height))",
                    systemImage: "display"
                ) {
                    Toggle("Enable on \(display.name)", isOn: Binding(
                        get: { dConfig.isEnabled },
                        set: { service.toggleDisplay(display, enabled: $0) }
                    ))
                    .toggleStyle(SamLinearSwitchStyle())
                    .labelsHidden()
                    .accessibilityIdentifier("stage-manager.display.\(display.id).enabled")
                }

                if dConfig.isEnabled {
                    SamLinearAppletRow("Strip edge", systemImage: "sidebar.left") {
                        SamLinearSegmented(
                            choices: StageStripEdge.allCases.map { ($0, $0.title) },
                            selection: displayBinding(for: display, keyPath: \.stripEdge),
                            accessibilityLabel: "Strip edge",
                            sizing: .fitted
                        )
                    }

                    SamLinearAppletRow("Auto-hide strip", detail: dConfig.autoHide.summary, systemImage: "eye.slash") {
                        SamLinearSegmented(
                            choices: StageAutoHideMode.allCases.map { ($0, $0.title) },
                            selection: displayBinding(for: display, keyPath: \.autoHide),
                            accessibilityLabel: "Auto-hide strip",
                            sizing: .fitted
                        )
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
                        SamLinearBanner(
                            .info,
                            title: "Dock shares this edge",
                            message: "Stage Strip automatically stays inside the Dock margin so both stay usable."
                        )
                        .padding(.horizontal, SamLinearMetrics.appletRowPadding)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    // MARK: - Strip Appearance

    private var stripAppearanceSection: some View {
        SamLinearAppletSection("Strip appearance") {
            SamLinearAppletRow("Strip style", detail: service.config.stripStyle.summary, systemImage: "rectangle.leftthird.inset.filled") {
                SamLinearSelect(
                    choices: StageStripStyle.allCases.map { ($0, $0.title) },
                    selection: configBinding(\.stripStyle),
                    accessibilityLabel: "Strip style"
                )
            }

            SamLinearAppletRow("Card size", systemImage: "rectangle.resize.vertical") {
                SamLinearSegmented(
                    choices: StageCardSize.allCases.map { ($0, $0.title) },
                    selection: configBinding(\.cardSize),
                    accessibilityLabel: "Card size",
                    sizing: .fitted
                )
            }

            SamLinearAppletRow("Visible sets", detail: "Extra sets scroll smoothly inside the strip.", systemImage: "square.stack") {
                SamStepperField(
                    "Sets",
                    value: configBinding(\.maxVisibleSets),
                    in: StageManagerConfig.minVisibleSets...StageManagerConfig.maxVisibleSetsLimit
                )
            }

            if !service.config.stripStyle.forcesFlatTilt {
                SamLinearAppletRow("3D perspective tilt", systemImage: "rotate.3d") {
                    SamLinearSegmented(
                        choices: StageTiltStyle.allCases.map { ($0, $0.title) },
                        selection: configBinding(\.tiltStyle),
                        accessibilityLabel: "3D perspective tilt",
                        sizing: .fitted
                    )
                }
            }

            SamLinearAppletRow("Window sets & hover", detail: service.config.stackStyle.summary, systemImage: "square.on.square") {
                SamLinearSegmented(
                    choices: StageStackStyle.allCases.map { ($0, $0.title) },
                    selection: configBinding(\.stackStyle),
                    accessibilityLabel: "Window sets and hover",
                    sizing: .fitted
                )
            }

            SamLinearAppletRow("Switch & hide motion", systemImage: "sparkles") {
                SamLinearSegmented(
                    choices: StageMotionStyle.allCases.map { ($0, $0.title) },
                    selection: configBinding(\.motionStyle),
                    accessibilityLabel: "Switch and hide motion",
                    sizing: .fitted
                )
            }

            toggleRow("Show app icon badges", systemImage: "app.badge", keyPath: \.showAppBadges)
            toggleRow("Show window title on hover", systemImage: "text.bubble", keyPath: \.showTitlesOnHover)
            toggleRow("Show window count on groups", systemImage: "number.circle", keyPath: \.showWindowCountBadge)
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
        SamLinearAppletSection("Behavior") {
            SamLinearAppletRow("Window grouping", systemImage: "macwindow.on.rectangle") {
                SamLinearSelect(
                    choices: StageGroupingMode.allCases.map { ($0, $0.title) },
                    selection: configBinding(\.groupingMode),
                    accessibilityLabel: "Window grouping"
                )
            }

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

            toggleRow(
                "Automatic cross-monitor handoff",
                detail: "Dragging a window out to an unmanaged screen releases it; dragging one in joins the stage.",
                systemImage: "arrow.left.arrow.right.square",
                keyPath: \.automaticCrossMonitorHandoff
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
        SamLinearAppletSection("App rules") {
            SamLinearAppletRow(
                "Pinned apps (always visible)",
                detail: service.config.pinnedBundleIDs.isEmpty
                    ? "None pinned. Pinned apps stay visible across stage switches."
                    : service.config.pinnedBundleIDs.map(appDisplayName).joined(separator: ", "),
                systemImage: "pin"
            ) {
                Menu("Add App") {
                    ForEach(runningAppChoices(excluding: service.config.pinnedBundleIDs), id: \.bundleID) { app in
                        Button(app.name) { service.pinBundleID(app.bundleID) }
                    }
                    if !service.config.pinnedBundleIDs.isEmpty {
                        Divider()
                        Button("Clear Pinned Apps", role: .destructive) {
                            service.updateConfig { $0.pinnedBundleIDs.removeAll() }
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            SamLinearAppletRow(
                "Excluded apps",
                detail: service.config.excludedBundleIDs.isEmpty
                    ? "None excluded. Excluded apps are completely ignored by Stage Manager."
                    : service.config.excludedBundleIDs.map(appDisplayName).joined(separator: ", "),
                systemImage: "nosign"
            ) {
                Menu("Add App") {
                    ForEach(runningAppChoices(excluding: service.config.excludedBundleIDs), id: \.bundleID) { app in
                        Button(app.name) { service.excludeBundleID(app.bundleID) }
                    }
                    if !service.config.excludedBundleIDs.isEmpty {
                        Divider()
                        Button("Clear Excluded Apps", role: .destructive) {
                            service.updateConfig { $0.excludedBundleIDs.removeAll() }
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    // MARK: - Global Shortcuts

    private var shortcutsSection: some View {
        SamLinearAppletSection("Shortcuts") {
            SamLinearAppletRow("Toggle current display", systemImage: "keyboard") {
                ShortcutRecorderField(action: .stageManagerToggle)
            }
            SamLinearAppletRow("Switch to next stage", systemImage: "arrow.right.square") {
                ShortcutRecorderField(action: .stageManagerNext)
            }
        }
    }

    // MARK: - Menu Bar Placement

    private var menuBarSection: some View {
        SamLinearAppletSection("Menu bar") {
            SamLinearAppletRow("Menu bar placement", systemImage: "menubar.rectangle") {
                SamLinearSegmented(
                    choices: MenuBarDisplayMode.allCases.map { ($0, $0.title) },
                    selection: Binding(
                        get: { IndividualMenuBarTool.stageManager.displayMode() },
                        set: { mode in
                            UserDefaults.standard.set(mode.rawValue, forKey: IndividualMenuBarTool.stageManager.preferenceKey)
                            IndividualMenuBarController.shared.refresh()
                        }
                    ),
                    accessibilityLabel: "Menu bar placement",
                    sizing: .fitted
                )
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

// MARK: - Interactive Visual Display Map

private struct StageDisplayMapCanvas: View {
    let displays: [StageConnectedDisplay]
    let config: StageManagerConfig
    let selectedDisplayID: StageDisplayID?
    let onSelect: (StageDisplayID) -> Void

    var body: some View {
        GeometryReader { geo in
            let bounds = combinedBounds
            let insetWidth = max(1, geo.size.width - 24)
            let insetHeight = max(1, geo.size.height - 24)
            let scale = min(insetWidth / max(1, bounds.width), insetHeight / max(1, bounds.height))
            let renderedWidth = bounds.width * scale
            let renderedHeight = bounds.height * scale
            let offsetX = (geo.size.width - renderedWidth) / 2
            let offsetY = (geo.size.height - renderedHeight) / 2

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(SamLinearColor.window)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(SamLinearColor.line, lineWidth: 1)
                    )

                ForEach(displays) { display in
                    let dConfig = config.displayConfig(for: display.id, name: display.name)
                    let isSelected = display.id == selectedDisplayID
                    let rect = CGRect(
                        x: offsetX + (display.axFrame.minX - bounds.minX) * scale,
                        y: offsetY + (display.axFrame.minY - bounds.minY) * scale,
                        width: max(68, display.axFrame.width * scale - 4),
                        height: max(48, display.axFrame.height * scale - 4)
                    )

                    Button { onSelect(display.id) } label: {
                        displayTile(display: display, dConfig: dConfig, isSelected: isSelected)
                            .frame(width: rect.width, height: rect.height)
                    }
                    .buttonStyle(.plain)
                    .position(x: rect.midX + 2, y: rect.midY + 2)
                }
            }
        }
        .frame(height: 132)
    }

    private func displayTile(display: StageConnectedDisplay, dConfig: StageDisplayConfig, isSelected: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? SamLinearColor.hover : SamLinearColor.fillGroup)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isSelected ? SamLinearColor.accent : (dConfig.isEnabled ? SamLinearColor.ink.opacity(0.35) : SamLinearColor.line),
                            lineWidth: isSelected ? 1.5 : 1
                        )
                )

            if dConfig.isEnabled {
                HStack(spacing: 0) {
                    if dConfig.stripEdge == .right { Spacer(minLength: 0) }
                    VStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(SamLinearColor.accent.opacity(0.85))
                                .frame(width: 8, height: 6)
                        }
                    }
                    .padding(.horizontal, 6)
                    if dConfig.stripEdge == .left { Spacer(minLength: 0) }
                }
            }

            VStack(spacing: 2) {
                Text(display.name)
                    .linearText(11, weight: .medium, color: SamLinearColor.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(dConfig.isEnabled ? "Stage ON · \(dConfig.stripEdge.title)" : "Normal")
                    .linearText(9.5, color: dConfig.isEnabled ? SamLinearColor.accent : SamLinearColor.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, dConfig.isEnabled ? 18 : 8)
        }
    }

    private var combinedBounds: CGRect {
        guard let first = displays.first?.axFrame else {
            return CGRect(x: 0, y: 0, width: 1920, height: 1080)
        }
        return displays.dropFirst().reduce(first) { $0.union($1.axFrame) }
    }
}
