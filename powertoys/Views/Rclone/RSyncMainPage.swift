import SamUI
import SwiftData
import SwiftUI

extension EnvironmentValues {
    /// The New Transfer sheet of the view's own window.
    @Entry var rsyncNewTransfer: Binding<Bool>?
    /// True in the main window, whose page is 623 pt wide.
    @Entry var rsyncIsNarrow = false
}

/// RSync UI's working pages in the MacPowerToys window: transfers, remotes, Dev Sync, activity, and the engine's log.
struct RSyncMainPage: View {
    static let pageIDs: Set = ["transfers", "remotes", "dev-sync", "activity", "log"]
    let pageID: String
    @Environment(\.modelContext) private var modelContext
    @Environment(\.samIsVisible) private var isVisible
    @State private var manager = RcloneJobManager.shared
    @State private var owner = UUID()
    @State private var showNewTransfer = false
    @State private var showAddRemote = false
    @State private var browsed: RcloneRemote?

    var body: some View {
        page
            .disabled(manager.isShuttingDown)
            .environment(manager)
            .environment(\.rsyncNewTransfer, $showNewTransfer)
            .environment(\.rsyncIsNarrow, true)
            .buttonStyle(SamLinearButtonStyle(.soft))
            .sheet(isPresented: $showNewTransfer) { NewTransferSheet().environment(manager) }
            .sheet(isPresented: $showAddRemote) { AddRemoteSheet().environment(manager) }
            .task(id: isVisible) {
                manager.modelContext = modelContext
                if isVisible, SettingsManager.shared.isToolEnabled("rclone") { await manager.windowDidOpen(owner: owner) }
                else { manager.windowDidClose(owner: owner) }
            }
            .onDisappear { manager.windowDidClose(owner: owner) }
            .onChange(of: pageID) { browsed = nil }
            .accessibilityIdentifier("rclone.page.\(pageID)")
    }

    @ViewBuilder private var page: some View {
        switch pageID {
        case "remotes":
            if let browsed { RemoteBrowserView(remote: browsed) { self.browsed = nil } }
            else { RSyncRemotesPage(showAddRemote: $showAddRemote) { browsed = $0 } }
        case "dev-sync": DevSyncPage()
        case "activity": ActivityView()
        case "log": RSyncLogPage()
        default: RcloneTransferListView(showsToolbar: true)
        }
    }
}

/// Every remote with its type and last transfer. A click browses it.
private struct RSyncRemotesPage: View {
    @Environment(RcloneJobManager.self) private var manager
    @Binding var showAddRemote: Bool
    let browse: (RcloneRemote) -> Void

    var body: some View {
        let last = TrayPopoverLayout.latestTransfersByRemote(manager.jobs)
        RSyncFixedPane {
            RSyncPageToolbar {
                LinearCaption(manager.remotes.count == 1 ? "1 remote" : "\(manager.remotes.count) remotes")
            } trailing: {
                Button { showAddRemote = true } label: { Label("Add Remote", systemImage: "plus") }
                    .disabled(!manager.daemonIsHealthy)
            }
            RSyncEngineBanner()
            if manager.remotes.isEmpty {
                SamLinearEmptyState("No remotes yet", systemImage: "externaldrive.connected.to.line.below",
                                    message: "A remote is a place to copy files to or from, such as Google Drive, S3, or an SSH server.") {
                    Button("Add Remote") { showAddRemote = true }
                        .buttonStyle(SamLinearButtonStyle(.soft))
                        .disabled(!manager.daemonIsHealthy)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    SamLinearList {
                        ForEach(manager.remotes) { remote in
                            RSyncRemoteRow(remote: remote, last: last[remote.name], showAddRemote: $showAddRemote) { browse(remote) }
                        }
                    }
                }
                .samScrollIndicators()
            }
        }
    }
}

private struct RSyncRemoteRow: View {
    let remote: RcloneRemote
    let last: TransferJob?
    @Binding var showAddRemote: Bool
    let browse: () -> Void

    var body: some View {
        Button(action: browse) {
            HStack(spacing: SamLinearSpace.group) {
                Image(systemName: remote.icon).font(.system(size: SamLinearEditorialMetrics.rowGlyphSize))
                    .foregroundStyle(SamLinearColor.secondary).frame(width: SamLinearEditorialMetrics.rowGlyph)
                VStack(alignment: .leading, spacing: SamLinearSpace.hair) {
                    Text(remote.displayName).linearText().lineLimit(1)
                    Text(detail).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).lineLimit(1)
                }
                Spacer(minLength: SamLinearSpace.small)
                Image(systemName: "chevron.right").font(.system(size: SamLinearMetrics.caption)).foregroundStyle(SamLinearColor.muted)
            }
            .padding(.horizontal, SamLinearMetrics.appletRowPadding)
            .padding(.vertical, SamLinearSpace.group)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .linearGroupRowHover()
        .remoteActions(remote, showAddRemote: $showAddRemote)
        .accessibilityLabel("Browse \(remote.displayName)")
        .accessibilityValue(detail)
    }

    private var detail: String {
        guard let last else { return remote.typeLabel }
        let when = last.finishedAt.map { " " + DevSyncFormat.relative($0) } ?? ""
        return "\(remote.typeLabel) · last transfer \(last.state.displayName.lowercased())\(when)"
    }
}

/// What the engine said since MacPowerToys started, newest first.
private struct RSyncLogPage: View {
    @State private var log = LogManager.shared
    private static let limit = 300

    var body: some View {
        let entries = log.logs.filter { $0.source.hasPrefix("Rclone") }.suffix(Self.limit).reversed()
        RSyncFixedPane {
            RSyncPageToolbar {
                LinearCaption("Since MacPowerToys started")
            } trailing: {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entries.map { "\($0.timestamp.formatted(.iso8601)) \($0.level.name) \($0.message)" }.joined(separator: "\n"),
                                                   forType: .string)
                }
                .disabled(entries.isEmpty)
            }
            RSyncEngineBanner()
            if entries.isEmpty {
                SamLinearEmptyState("Nothing logged yet", systemImage: "text.alignleft").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    SamLinearList {
                        ForEach(Array(entries)) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: SamLinearSpace.group) {
                                Text(entry.timestamp, format: .dateTime.hour().minute().second())
                                    .linearText(SamLinearMetrics.control, color: SamLinearColor.muted).monospacedDigit()
                                // rclone starts its lines with the time, which the row shows already.
                                Text(entry.message.replacingOccurrences(of: #"^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d "#, with: "", options: .regularExpression))
                                    .font(.system(size: SamLinearMetrics.control, design: .monospaced))
                                    .foregroundStyle(entry.level == .error ? SamLinearColor.destructiveText : entry.level == .warning ? SamLinearColor.warning : SamLinearColor.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, SamLinearMetrics.appletRowPadding)
                            .padding(.vertical, SamLinearSpace.tight)
                        }
                    }
                }
                .samScrollIndicators()
            }
        }
    }
}
