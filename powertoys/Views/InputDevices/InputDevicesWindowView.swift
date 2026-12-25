import SamUI
import SwiftUI

enum InputDevicesPage: String, CaseIterable, Identifiable {
    case devices
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .devices: "Devices"
        case .about: "About"
        }
    }

    var icon: String {
        switch self {
        case .devices: "computermouse"
        case .about: "info.circle"
        }
    }
}

struct InputDevicesWindowView: View {
    @State private var manager = InputDevicesManager.shared
    @State private var page: InputDevicesPage

    init(page: InputDevicesPage = .devices) {
        _page = State(initialValue: page)
    }

    var body: some View {
        LinearToolWindow(canvas: .inputDevicesWindow) {
            sidebar
        } content: {
            LinearToolPane(page: $page, title: page.title) { toolbarActions } content: { pageContent }
        }
        .background(WindowAccessor(identifier: "input-devices"))
        .inputDevicesWatch()
        .onOpenToolPage("input-devices") { pageID in
            if let destination = InputDevicesPage(rawValue: pageID) {
                page = destination
            }
        }
        .background {
            ForEach(Array(InputDevicesPage.allCases.enumerated()), id: \.offset) { index, destination in
                Button("") { page = destination }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                    .hidden()
            }
        }
    }

    private var sidebar: some View {
        SamLinearSidebar {
            EmptyView()
        } navigation: {
            navRow(.devices)
        } bottom: {
            SamLinearNavRow("Settings", systemImage: "gearshape", shortcut: "⌘,") {
                ToolActionRouter.shared.openMainPage(toolID: "input-devices")
            }
            .keyboardShortcut(",")
            navRow(.about)
        }
        .linearSidebarTitle("Input Control")
    }

    private func navRow(_ destination: InputDevicesPage) -> some View {
        SamLinearNavRow(destination.title, systemImage: destination.icon, selected: page == destination) {
            page = destination
        }
    }

    @ViewBuilder
    private var toolbarActions: some View {
        switch page {
        case .devices:
            LinearCaption(deviceSubtitle)
            Button("Refresh", systemImage: "arrow.clockwise") { manager.refresh() }
                .buttonStyle(SamLinearButtonStyle(.soft))
        case .about:
            LinearCaption(appVersion)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .devices:
            devicesPage
        case .about:
            aboutPage
        }
    }

    private var devicesPage: some View {
        SamLinearPaneBody {
            HStack(alignment: .top, spacing: SamMetrics.cardGap) {
                VStack(alignment: .leading, spacing: SamLinearMetrics.sectionGap) {
                    ForEach(manager.devices) { device in deviceCard(device) }
                    if !manager.devices.contains(where: { $0.kind == .mouse }) { missingDeviceCard(.mouse) }
                    if !manager.devices.contains(where: { $0.kind == .trackpad }) { missingDeviceCard(.trackpad) }
                    InputKeyboardCard()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The site's tall demo tile is too narrow for a second column.
                if DemoMode.inputDevicesSize == nil { InputButtonsSettings().frame(width: 360) }
            }
        }
    }

    private var deviceSubtitle: String {
        let count = manager.devices.count
        return count == 1 ? "1 pointing device found" : "\(count) pointing devices found"
    }

    private var aboutPage: some View {
        SamLinearPaneBody {
            SamLinearAppletSection("Input Control") {
                SamLinearAppletRow("Profiles", detail: InputEventOverride.automaticHelp) {
                    SamStatus("Saved locally")
                }
                SamLinearAppletRow(
                    "Accessibility permission",
                    detail: "Needed for custom scrolling, button actions, middle click, and keyboard cleaning."
                ) {
                    SamStatus(manager.permissionGranted ? "Allowed" : "No access",
                                  state: manager.permissionGranted ? .online : .warning)
                }
            }
        }
    }

    private var appVersion: String {
        "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")"
    }

    private func profile(for kind: InputDeviceDescriptor.Kind) -> InputScrollProfile {
        InputScrollPolicy.profile(for: kind, settings: manager.settings)
    }

    private func deviceCard(_ device: InputDeviceDescriptor) -> some View {
        InputDeviceCard(
            device: device,
            profile: profile(for: device.kind),
            state: InputControlState.state(
                settings: manager.settings,
                permissionGranted: manager.permissionGranted,
                interceptionActive: manager.interceptionActive,
                kind: device.kind
            ),
            eventOverride: manager.settings.eventOverride
        )
    }

    private func missingDeviceCard(_ kind: InputDeviceDescriptor.Kind) -> some View {
        InputDeviceCard(
            device: nil,
            kind: kind,
            profile: profile(for: kind),
            state: .disabled
        )
    }
}
