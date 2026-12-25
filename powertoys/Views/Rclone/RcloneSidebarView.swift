import AppKit
import SamUI
import SwiftUI

struct RcloneSidebarView: View {
    @Environment(RcloneJobManager.self) private var manager
    @Binding var content: RSyncContent
    @Binding var showAddRemote: Bool

    private var devSyncManager: DevSyncManager { .shared }

    var body: some View {
        SamLinearSidebar {
            EmptyView()
        } navigation: {
            SamLinearNavCaption("Transfers")
            ForEach(JobFilter.allCases) { filter in
                let index = JobFilter.allCases.firstIndex(of: filter) ?? 0
                SamLinearNavRow(
                    filter.displayName,
                    systemImage: filter.icon,
                    selected: content == .transfers && manager.filter == filter,
                    count: manager.count(for: filter)
                ) {
                    manager.filter = filter
                    content = .transfers
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                .accessibilityIdentifier("rclone.transfers.\(filter.rawValue)")
            }

            SamLinearNavRow("Activity", systemImage: "clock.arrow.circlepath", selected: content == .activity) {
                content = .activity
            }
            .keyboardShortcut("5")
            SamLinearNavRow(
                "Dev Sync",
                systemImage: "externaldrive.badge.plus",
                selected: content == .devSync,
                count: DevSyncSidebarBadge.count(devSyncManager.attentionCount)
            ) {
                content = .devSync
            }
            .keyboardShortcut("6")

            remotesHeader
            if manager.remotes.isEmpty {
                LinearCaption("No remotes configured")
                    .padding(.horizontal, SamLinearMetrics.navPadding)
                    .frame(height: SamLinearMetrics.navRow)
            } else {
                ForEach(manager.remotes) { remote in
                    let index = manager.remotes.firstIndex(of: remote) ?? manager.remotes.count
                    RcloneRemoteNavRow(
                        remote: remote,
                        selected: content == .browse(remote),
                        showAddRemote: $showAddRemote
                    ) {
                        content = .browse(remote)
                    }
                    .modifier(RemoteShortcut(index: index))
                }
            }
        } bottom: {
            if !manager.daemonIsHealthy {
                SamLinearNavRow("Reconnect", systemImage: "arrow.clockwise") {
                    Task { await manager.restartDaemon() }
                }
            }
            SamLinearNavRow("Settings", systemImage: "gearshape", shortcut: "⌘,") {
                ToolActionRouter.shared.openMainPage(toolID: "rclone")
            }
            .keyboardShortcut(",")
        }
        .linearSidebarTitle("RSync UI")
    }

    private var remotesHeader: some View {
        SamLinearNavCaption("Remotes")
            .overlay(alignment: .bottomTrailing) {
                SamLinearIconButton(systemImage: "plus", help: "Add remote", size: SamLinearMetrics.toolbarButton) {
                    showAddRemote = true
                }
            }
    }

}

private struct RemoteShortcut: ViewModifier {
    let index: Int

    func body(content: Content) -> some View {
        if index < 3 {
            content.keyboardShortcut(KeyEquivalent(Character(String(index + 7))))
        } else {
            content
        }
    }
}

private struct RcloneRemoteNavRow: View {
    let remote: RcloneRemote
    let selected: Bool
    @Binding var showAddRemote: Bool
    let action: () -> Void

    var body: some View {
        SamLinearNavRow(
            remote.displayName,
            systemImage: remote.icon,
            selected: selected,
            shortcut: remote.typeLabel,
            action: action
        )
        .accessibilityValue(remote.typeLabel)
        .remoteActions(remote, showAddRemote: $showAddRemote)
        .accessibilityIdentifier("rclone.remote.\(remote.name)")
    }
}

extension View {
    /// A remote's right-click menu with its sheets and the question before it is removed.
    func remoteActions(_ remote: RcloneRemote, showAddRemote: Binding<Bool>) -> some View {
        modifier(RemoteActions(remote: remote, showAddRemote: showAddRemote))
    }
}

private struct RemoteActions: ViewModifier {
    @Environment(RcloneJobManager.self) private var manager
    let remote: RcloneRemote
    @Binding var showAddRemote: Bool
    @State private var showSettings = false
    @State private var showCleanup = false
    @State private var confirmRemoval = false

    func body(content: Content) -> some View {
        content
        .contextMenu {
            Button("Remote Settings…") { showSettings = true }
            Button("Reconnect…") {
                manager.beginReconnect(remote)
                showAddRemote = true
            }
            Button("Clean Up by Ignore Rules…") { showCleanup = true }
            Button("Copy Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(remote.name, forType: .string)
            }
            Divider()
            Button("Remove…", role: .destructive) { confirmRemoval = true }
        }
        .sheet(isPresented: $showSettings) { RemoteSettingsSheet(remote: remote) }
        .sheet(isPresented: $showCleanup) { CleanupRemoteSheet(remote: remote, startPath: "") }
        .confirmationDialog("Remove \"\(remote.displayName)\"?", isPresented: $confirmRemoval) {
            Button("Remove remote", role: .destructive) { manager.removeRemote(remote) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the remote from rclone. It does not delete files.")
        }
    }
}
