import AppKit
import SamUI
import SwiftUI
import UniformTypeIdentifiers

/// Menu bar panel tab (owner pick: Display switches + Active stage switcher).
struct StageManagerTrayView: View {
    @State private var service = StageManagerService.shared
    @State private var permissions = PermissionCenter.shared
    @Environment(\.samIsVisible) private var isVisible
    var showsOpenKey = true

    private var managedDisplays: [StageConnectedDisplay] {
        service.displayTracker.displays.filter { service.displayConfig(for: $0).isEnabled }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            if permissions.isMissing(.accessibility) {
                SamLinearBanner(.warning, title: "Stage Manager needs Accessibility") {
                    Button("Fix") { permissions.fixAccessibility() }
                        .buttonStyle(SamLinearKeyButtonStyle.compact)
                }
                .permissionWatch(.accessibility)
            }

            displaysList

            ForEach(managedDisplays) { display in
                stagesList(for: display)
            }

            if !managedDisplays.isEmpty {
                controlsList
            }

            if showsOpenKey {
                SamLinearActionBar([
                    SamLinearAction("Stage Manager Settings", systemImage: ToolGlyph.stageManager.symbol, id: "tray.action.stage-manager") {
                        ToolActionRouter.shared.openFromPanel(toolID: "main", page: "tool/stage-manager")
                    }
                ])
            }
        }
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible { service.refreshStatus() }
        }
    }

    private var displaysList: some View {
        SamLinearList(style: .panel) {
            ForEach(service.displayTracker.displays) { display in
                let cfg = service.displayConfig(for: display)
                SamLinearControlRow(
                    display.name,
                    systemImage: display.isMain ? "display" : "rectangle.on.rectangle",
                    titleWidth: nil
                ) {
                    HStack(spacing: 8) {
                        if cfg.isEnabled {
                            Text(cfg.stripEdge.title)
                                .linearText(SamLinearMetrics.caption, color: SamLinearColor.muted)
                        }
                        Toggle("Stage Manager on \(display.name)", isOn: Binding(
                            get: { cfg.isEnabled },
                            set: { service.toggleDisplay(display, enabled: $0) }
                        ))
                        .toggleStyle(SamLinearSwitchStyle())
                        .labelsHidden()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stagesList(for display: StageConnectedDisplay) -> some View {
        let state = service.displayStates[display.id]
        let active = state?.isDesktopRevealed == true ? nil : state?.activeSet
        let recent = state?.recentSets ?? []
        let orderedSets: [StageSet] = (active.map { [$0] } ?? []) + recent.filter { $0.id != active?.id }

        if !orderedSets.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                if managedDisplays.count > 1 {
                    Text(display.name)
                        .linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.muted)
                        .padding(.horizontal, 4)
                }
                SamLinearList(style: .panel) {
                    ForEach(orderedSets.prefix(6)) { set in
                        let isActive = (active?.id == set.id)
                        stageRow(set: set, isActive: isActive, displayID: display.id)
                    }
                }
            }
        }
    }

    private func stageRow(set: StageSet, isActive: Bool, displayID: StageDisplayID) -> some View {
        Button {
            if NSEvent.modifierFlags.contains(.shift) {
                service.addSetToCurrentStage(setID: set.id, on: displayID)
            } else {
                service.activateSet(setID: set.id, on: displayID)
            }
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: appIcon(for: set.primaryBundleID))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 16, height: 16)

                Text(set.primaryAppName)
                    .linearText(SamLinearMetrics.control, weight: isActive ? .semibold : .regular, color: SamLinearColor.ink)
                    .lineLimit(1)

                if set.windowCount > 1 {
                    Text("\(set.windowCount)")
                        .linearText(SamLinearMetrics.caption, color: SamLinearColor.muted)
                        .monospacedDigit()
                }

                Spacer(minLength: 4)

                Text(isActive ? "Active" : set.primaryTitle)
                    .linearText(SamLinearMetrics.caption, color: isActive ? SamLinearColor.accent : SamLinearColor.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 110, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isActive ? "\(set.primaryAppName) is active on this display" : "Click to switch · Shift+Click to add to active stage")
    }

    private var controlsList: some View {
        SamLinearList(style: .panel) {
            SamLinearControlRow(service.isPaused ? "Paused" : "Active", systemImage: service.isPaused ? "pause.circle" : "play.circle", titleWidth: nil) {
                Button(service.isPaused ? "Resume" : "Pause") {
                    service.togglePaused()
                }
                .buttonStyle(SamLinearKeyButtonStyle.compact)
            }

            if let primaryManaged = managedDisplays.first {
                let isDesktop = service.displayStates[primaryManaged.id]?.isDesktopRevealed == true
                SamLinearControlRow("Desktop", systemImage: "menubar.dock.rectangle", titleWidth: nil) {
                    Button(isDesktop ? "Restore Stage" : "Show Desktop") {
                        service.toggleDesktopReveal(on: primaryManaged.id)
                    }
                    .buttonStyle(SamLinearKeyButtonStyle.compact)
                }
            }
        }
    }

    private func appIcon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}
