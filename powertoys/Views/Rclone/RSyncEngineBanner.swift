import SamUI
import SwiftUI

/// What the RSync engine needs from the user, with the click that fixes it. An engine that is starting, or that stopped
/// because nothing uses it, needs nothing.
enum RSyncEngineProblem: Equatable {
    case missing, failed(String)

    init?(_ state: RcloneDaemon.State) {
        guard case .failed(let message) = state else { return nil }
        self = message == RcloneRCError.binaryNotFound.errorDescription ? .missing : .failed(message)
    }
}

struct RSyncEngineBanner: View {
    /// The menu panel's narrow look.
    var panel = false
    @State private var manager = RcloneJobManager.shared
    @State private var installer = RcloneInstaller.shared

    var body: some View {
        switch DemoMode.isActive ? nil : RSyncEngineProblem(manager.daemon.state) {
        case .missing:
            SamLinearBanner(.warning, title: "rclone is not on this Mac", message: missingMessage, actionsBelow: panel) {
                key("Choose") {
                    DiagnosticsMenuPanels.shared.closeMenuPanels()
                    RcloneSettingsView.openBinarySettings()
                }
                if ProPackage.installsRclone {
                    key(installer.progress.map { "Installing \(Int($0 * 100))%" } ?? "Install rclone", isMain: true) { Task { await installer.install() } }
                        .disabled(installer.progress != nil)
                        .monospacedDigit()
                } else {
                    key("Try Again", isMain: true) { Task { await manager.restartDaemon() } }
                }
            }
            .accessibilityIdentifier("rclone.engine.missing")
        case .failed(let message):
            SamLinearBanner(.error, title: "The sync engine did not start", message: message, actionsBelow: panel) {
                key("Try Again", isMain: true) { Task { await manager.restartDaemon() } }
            }
            .accessibilityIdentifier("rclone.engine.failed")
        case nil: EmptyView()
        }
    }

    private var missingMessage: String {
        if let failure = installer.failure { return "The download failed: \(failure)" }
        return ProPackage.installsRclone ? "RSync UI copies files with rclone, a free tool. Install it here in one click (about 35 MB)."
            : "RSync UI copies files with rclone, a free tool. Install it with Homebrew: brew install rclone."
    }

    @ViewBuilder private func key(_ title: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        if panel { Button(title, action: action).buttonStyle(SamLinearKeyButtonStyle.compact) }
        else { Button(title, action: action).buttonStyle(SamLinearButtonStyle(isMain ? .pushProminent : .push)) }
    }
}
