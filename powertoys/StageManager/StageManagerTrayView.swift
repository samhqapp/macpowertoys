import SamUI
import SwiftUI

/// Menu bar panel tab for quick per-monitor Stage Manager toggles and active stage switching.
struct StageManagerTrayView: View {
    @State private var service = StageManagerService.shared
    @State private var permissions = PermissionCenter.shared
    @Environment(\.samIsVisible) private var isVisible
    var showsOpenKey = true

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

            if service.hasAnyEnabledDisplay {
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

    private var controlsList: some View {
        SamLinearList(style: .panel) {
            SamLinearControlRow(service.isPaused ? "Paused" : "Active", systemImage: service.isPaused ? "pause.circle" : "play.circle", titleWidth: nil) {
                Button(service.isPaused ? "Resume" : "Pause") {
                    service.togglePaused()
                }
                .buttonStyle(SamLinearKeyButtonStyle.compact)
            }

            if let managedDisplay = service.displayTracker.displays.first(where: { service.displayConfig(for: $0).isEnabled }) {
                let isDesktop = service.displayStates[managedDisplay.id]?.isDesktopRevealed == true
                SamLinearControlRow("Desktop", systemImage: "menubar.dock.rectangle", titleWidth: nil) {
                    Button(isDesktop ? "Restore Stage" : "Show Desktop") {
                        service.toggleDesktopReveal(on: managedDisplay.id)
                    }
                    .buttonStyle(SamLinearKeyButtonStyle.compact)
                }
            }
        }
    }
}
