import SamUI
import SwiftUI

/// The RSync UI tab in Home's language: a Transfers and Speed tile pair, the remotes group, the active and recent
/// transfer groups, and the New Transfer and Open keys. Rows use Home's row inset and hover fill step.
struct CloudSyncTrayView: View {
    @State private var manager = RcloneJobManager.shared
    @State private var owner = UUID()
    @State private var remoteTransfers: [String: TransferJob] = [:]
    @Environment(\.samIsVisible) private var isVisible
    @Binding var jobs: [TransferJob]
    var showsOpenKey = true

    private var activeJobs: [TransferJob] { jobs.filter { $0.state.isActive } }
    private var recentJobs: [TransferJob] { jobs.filter { $0.state.isTerminal } }

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            RSyncEngineBanner(panel: true)
            CloudSyncTiles(active: activeJobs)
            VStack(spacing: 0) {
                SamLinearPanelHeader("Remotes", note: manager.remotes.isEmpty ? nil : String(manager.remotes.count))
                SamLinearList(style: .panel) {
                    if manager.remotes.isEmpty {
                        CloudSyncEmptyRow(text: manager.daemonIsHealthy ? "No remotes yet" : manager.daemon.state == .starting ? "Starting the engine" : "Remotes show here once the engine runs")
                    } else {
                        ForEach(manager.remotes) { remote in
                            CloudSyncRemoteRow(remote: remote, lastTransfer: remoteTransfers[remote.name])
                        }
                    }
                }
            }
            jobSection("Active", jobs: activeJobs)
            jobSection("Recent", jobs: recentJobs)
            SamLinearActionBar(actions)
        }
        .modifier(MainPanelReveal(.cloudSync))
        .onChange(of: manager.jobs.map { TrayTransferOrderKey(id: $0.id, state: $0.state) }, initial: true) {
            guard isVisible else { return }
            manager.acknowledgeFailures()
            jobs = TrayPopoverLayout.visibleTransferJobs(manager.jobs)
            remoteTransfers = TrayPopoverLayout.latestTransfersByRemote(manager.jobs)
        }
        .task(id: isVisible) {
            // The engine runs while this tab is on screen, so its remotes and state are real.
            guard isVisible, SettingsManager.shared.isToolEnabled("rclone") else { return manager.windowDidClose(owner: owner) }
            await manager.windowDidOpen(owner: owner)
            jobs = TrayPopoverLayout.visibleTransferJobs(manager.jobs)
            remoteTransfers = TrayPopoverLayout.latestTransfersByRemote(manager.jobs)
            await manager.refreshRemotes()
        }
        .onDisappear { manager.windowDidClose(owner: owner) }
    }

    private var actions: [SamLinearAction] {
        var actions: [SamLinearAction] = []
        if manager.daemonIsHealthy {
            actions.append(SamLinearAction("New Transfer", systemImage: "plus", id: "tray.action.new-transfer") {
                ToolActionRouter.shared.openFromPanel(toolID: "rclone", page: "new-transfer")
            })
        }
        if showsOpenKey {
            actions.append(SamLinearAction("Open RSync UI", systemImage: TrayTab.cloudSync.symbol, id: "tray.action.rclone") {
                ToolActionRouter.shared.openFromPanel(toolID: "rclone")
            })
        }
        return actions
    }

    @ViewBuilder
    private func jobSection(_ title: String, jobs: [TransferJob]) -> some View {
        if !jobs.isEmpty {
            VStack(spacing: 0) {
                SamLinearPanelHeader(title, note: String(jobs.count))
                SamLinearList(style: .panel) {
                    ForEach(jobs) { job in TrayTransferRow(job: job) }
                }
            }
        }
    }
}

/// Home-style short tiles: bytes moved by the active transfers, and their summed speed with the file count.
/// The Transfers and Speed tiles, shared by the Cloud Sync panel and the RSync UI Transfers page.
struct CloudSyncTiles: View {
    let active: [TransferJob]

    var body: some View {
        let total = active.reduce(Int64(0)) { $0 + $1.effectiveTotalBytes }
        let done = active.reduce(Int64(0)) { $0 + $1.displayBytes }
        let files = active.reduce(0) { $0 + $1.effectiveTotalFiles }
        let doneFiles = active.reduce(0) { $0 + $1.displayFiles }
        let speed = Self.speed(active.reduce(0) { $0 + $1.stats.speed })
        SamLinearBento(style: .instrument) {
            SamLinearTile(height: SamLinearMetrics.shortTile, usage: SamLinearUsage(
                total > 0 ? Double(done) / Double(total) : 0, color: SamLinearColor.cpu,
                caption: total > 0 ? "\(RcloneFormat.bytes(done)) of \(RcloneFormat.bytes(total))" : "Idle", pace: .network),
                tint: SamLinearColor.cpu) {
                SamLinearTileLabel("Transfers", systemImage: "arrow.left.arrow.right", color: SamLinearColor.cpu) {
                    SamLinearInlineValue(String(active.count), unit: "active", color: SamLinearColor.cpu, pace: .process)
                }
            }
        } trailing: {
            SamLinearTile(height: SamLinearMetrics.shortTile, usage: SamLinearUsage(
                files > 0 ? Double(doneFiles) / Double(files) : 0, color: SamLinearColor.networkDown,
                caption: files > 0 ? "\(doneFiles) of \(files) files" : "No files moving", pace: .network),
                tint: SamLinearColor.networkDown) {
                SamLinearTileLabel("Speed", systemImage: "speedometer", color: SamLinearColor.networkDown) {
                    SamLinearInlineValue(speed.value, unit: speed.unit, color: SamLinearColor.networkDown, pace: .network)
                }
            }
        }
    }

    /// `34.2 MB/s` becomes `34.2` and `MB/s`, so the number rolls on its own like Home's values.
    /// No speed reads `0 B/s`: split at its last space, "Not available" showed a big "Not" and a small "available".
    static func speed(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        let text = bytesPerSecond > 0 ? RcloneFormat.speed(bytesPerSecond) : "0 B/s"
        guard let space = text.lastIndex(of: " ") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }
}

private struct CloudSyncEmptyRow: View {
    let text: String
    var body: some View {
        Text(text).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SamLinearMetrics.panelRowInset)
            .frame(height: SamLinearMetrics.controlRow)
    }
}

/// A 32 pt remote row: glyph, name, type, then the last transfer's state and time.
private struct CloudSyncRemoteRow: View {
    let remote: RcloneRemote
    let lastTransfer: TransferJob?
    @State private var hover = false
    @Environment(\.samControlState) private var sample
    @Environment(\.samLinearPanelStyle) private var panelStyle

    var body: some View {
        HStack(spacing: SamLinearMetrics.rowGap) {
            Image(systemName: remote.icon).font(.system(size: 12)).foregroundStyle(SamLinearColor.panelMuted)
                .frame(width: 14, height: 14).accessibilityHidden(true)
            Text(remote.displayName).linearText().lineLimit(1).help(remote.displayName)
            Text(remote.typeLabel).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).lineLimit(1)
            Spacer(minLength: SamLinearMetrics.rowGap)
            Group {
                Text(lastTransfer?.state.displayName ?? "No transfers")
                if let lastTransfer {
                    let date = lastTransfer.finishedAt ?? lastTransfer.createdAt
                    Text(date, format: .dateTime.hour().minute()).monospacedDigit()
                        .help(date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary).lineLimit(1)
        }
        .padding(.horizontal, SamLinearMetrics.panelRowInset)
        .frame(height: SamLinearMetrics.controlRow)
        .linearRowHover($hover, sample: sample, enabled: true, panelStyle: panelStyle)
    }
}

private struct TrayTransferOrderKey: Equatable {
    let id: UUID
    let state: TransferState
}

/// A transfer row: chevron, operation glyph, source to destination, state, and the pause, resume, or retry
/// key, then the progress bar with bytes, speed, and time left. Open, it lists up to four files in flight.
private struct TrayTransferRow: View {
    let job: TransferJob
    @State private var manager = RcloneJobManager.shared
    @State private var showsError = false
    @State private var hover = false
    @Environment(\.samControlState) private var sample
    @Environment(\.samLinearPanelStyle) private var panelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: SamLinearMetrics.rowGap) {
                Button { manager.setExpanded(!job.isExpanded, for: job) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SamLinearColor.panelMuted)
                        .rotationEffect(.degrees(job.isExpanded ? 90 : 0))
                        // It takes clicks 5 pt past its slot on every side, and the row stays as it is.
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(SamLinearPlainRowStyle())
                .padding(-5)
                .accessibilityLabel(job.isExpanded ? "Hide transfer files" : "Show transfer files")
                .help(job.isExpanded ? "Hide transfer files" : "Show transfer files")
                Image(systemName: job.operation.icon).font(.system(size: 12)).foregroundStyle(SamLinearColor.panelMuted)
                Text("\(job.sourceDisplay) → \(job.destinationDisplay)")
                    .linearText().lineLimit(1).truncationMode(.middle)
                    .help("\(job.sourceDisplay) → \(job.destinationDisplay)")
                Spacer(minLength: 4)
                if job.state == .failed, job.errorMessage?.isEmpty == false {
                    Button { showsError.toggle() } label: { stateText }
                        .buttonStyle(SamLinearPlainRowStyle())
                        .accessibilityLabel(showsError ? "Hide transfer error" : "Show transfer error")
                } else {
                    stateText
                }
                // One fixed key slot, so the state text lines up in rows with and without a key.
                Color.clear.frame(width: SamLinearMetrics.panelAccessory, height: SamLinearMetrics.panelAccessory)
                    .overlay {
                        // One key whose glyph changes in place.
                        if let key {
                            SamLinearIconButton(systemImage: key.symbol, help: key.title, size: SamLinearMetrics.panelAccessory, action: key.press)
                        }
                    }
            }
            .frame(height: SamLinearMetrics.panelAccessory)
            if job.effectiveTotalBytes > 0 || job.state.isActive { progress }
            if showsError, let error = job.errorMessage, !error.isEmpty {
                Text(error).linearText(SamLinearMetrics.caption, color: SamLinearColor.destructiveText)
                    .lineLimit(2).help(error).transition(.samRevealInPanel)
            }
            if job.isExpanded { files.transition(.samRevealInPanel) }
        }
        .padding(.horizontal, SamLinearMetrics.panelRowInset).padding(.vertical, 6)
        .linearRowHover($hover, sample: sample, enabled: true, panelStyle: panelStyle)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 4) {
            SamLinearUsageBar(job.progressFraction, color: stateColor)
            HStack(spacing: SamLinearMetrics.rowGap) {
                Text("\(RcloneFormat.bytes(job.progressBytes)) of \(RcloneFormat.bytes(job.effectiveTotalBytes))")
                Spacer(minLength: SamLinearMetrics.rowGap)
                if job.stats.speed > 0 || RcloneFormat.knownETA(job.displayEta) != nil {
                    if job.stats.speed > 0 { Text(RcloneFormat.speed(job.stats.speed)) }
                    if let eta = RcloneFormat.knownETA(job.displayEta) { Text("ETA \(eta)") }
                } else if job.effectiveTotalFiles > 0 {
                    Text("\(job.progressFiles) of \(job.effectiveTotalFiles) files")
                }
            }
            .linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
            .lineLimit(1).monospacedDigit()
        }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 6) {
            if job.stats.transferring.isEmpty {
                Text(job.state.isTerminal ? "No in-flight files" : "Waiting for file activity")
                    .linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
            } else {
                ForEach(Array(job.stats.transferring.prefix(4))) { file in TrayTransferFileRow(file: file) }
                if job.stats.transferring.count > 4 {
                    Text("\(job.stats.transferring.count - 4) more in-flight files")
                        .linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
                }
            }
        }
        .padding(.leading, 14 + SamLinearMetrics.rowGap)
    }

    private var stateText: some View {
        Text(job.state.displayName)
            .linearText(SamLinearMetrics.caption, weight: .medium, color: stateColor)
            .lineLimit(1)
    }

    private var stateColor: Color {
        switch job.state {
        case .running: SamLinearColor.cpu
        case .retrying, .paused: SamLinearColor.warning
        case .completed: SamLinearColor.battery
        case .failed: SamLinearColor.destructiveText
        case .queued, .cancelled: SamLinearColor.panelMuted
        }
    }

    private var key: (title: String, symbol: String, press: () -> Void)? {
        if job.canPause { return ("Pause transfer", "pause.fill", { manager.pause(job) }) }
        if job.canResume { return ("Resume transfer", "play.fill", { manager.resume(job) }) }
        guard manager.canRunAgain(job) else { return nil }
        return (job.canRetry ? "Retry transfer" : "Sync now", "arrow.clockwise", { manager.retry(job) })
    }
}

private struct TrayTransferFileRow: View {
    let file: FileProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "doc").font(.system(size: 11)).foregroundStyle(SamLinearColor.panelMuted)
                Text(file.name).linearText(SamLinearMetrics.caption)
                    .lineLimit(1).truncationMode(.middle).help(file.name)
                Spacer(minLength: 4)
                Text("\(file.percentage)%").linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary)
                    .monospacedDigit()
            }
            SamLinearUsageBar(file.fraction, color: SamLinearColor.cpu)
            HStack {
                Text("\(RcloneFormat.bytes(file.bytes)) of \(RcloneFormat.bytes(file.size))")
                Spacer()
                if file.speed > 0 { Text(RcloneFormat.speed(file.speed)) }
                if let eta = RcloneFormat.knownETA(file.eta) { Text("ETA \(eta)") }
            }
            .linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
            .monospacedDigit()
        }
    }
}
