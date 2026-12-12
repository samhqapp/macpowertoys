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
                    SamLinearAction("Open Stage Manager", systemImage: TrayTab.stageManager.symbol, id: "tray.action.stage-manager") {
                        ToolActionRouter.shared.openFromPanel(toolID: TrayTab.stageManager.rawValue)
                    }
                ])
            }
        }
        .modifier(MainPanelReveal(.stageManager))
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
                    status: cfg.isEnabled ? "Strip \(cfg.stripEdge.title.lowercased())" : nil,
                    titleWidth: nil
                ) {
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

    @ViewBuilder
    private func stagesList(for display: StageConnectedDisplay) -> some View {
        let state = service.displayStates[display.id]
        let active = state?.isDesktopRevealed == true ? nil : state?.activeSet
        let recent = state?.recentSets ?? []
        let orderedSets: [StageSet] = (active.map { [$0] } ?? []) + recent.filter { $0.id != active?.id }

        if !orderedSets.isEmpty {
            VStack(spacing: 0) {
                SamLinearPanelHeader(managedDisplays.count > 1 ? "Stages on \(display.name)" : "Stages",
                                     columns: [("Windows", SamLinearMetrics.cpuColumn), ("", SamLinearMetrics.memoryColumn)])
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
            SamLinearProcessRow(set.primaryAppName, icon: Image(nsImage: appIcon(for: set.primaryBundleID)),
                                cpu: "\(set.windowCount)", memory: isActive ? "Active" : "",
                                color: SamLinearColor.panelMuted, selected: isActive)
        }
        .buttonStyle(SamLinearPlainRowStyle())
        .help(isActive ? "\(set.primaryAppName) is active on this display" : "Click to switch. Shift-click to add to the active stage.")
        .contextMenu {
            SamNativeMenuItem("Switch to \(set.primaryAppName)", systemImage: "arrow.right.square") {
                service.activateSet(setID: set.id, on: displayID)
            }.disabled(isActive)
            SamNativeMenuItem("Add to Current Stage", systemImage: "plus.square.on.square") {
                service.addSetToCurrentStage(setID: set.id, on: displayID)
            }.disabled(isActive)
            Divider()
            SamNativeMenuItem("Pin \(set.primaryAppName)", systemImage: "pin") { service.pinBundleID(set.primaryBundleID) }
            SamNativeMenuItem("Exclude \(set.primaryAppName)", systemImage: "nosign") { service.excludeBundleID(set.primaryBundleID) }
        }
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
        StageAppIconCache.icon(for: bundleID)
    }
}
