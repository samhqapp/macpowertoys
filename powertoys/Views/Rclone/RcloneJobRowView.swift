import SamUI
import SwiftUI

struct TransferJobRow: View {
    @Environment(RcloneJobManager.self) private var manager
    let job: TransferJob

    @Environment(\.rsyncIsNarrow) private var isNarrow
    @State private var showInfo = false
    @State private var isConfirmingContinuous = false

    private var hasFiles: Bool { !job.stats.transferring.isEmpty }
    private var stateColor: Color {
        switch job.state {
        case .completed: SamLinearColor.success
        case .retrying, .paused: SamLinearColor.warning
        case .failed: SamLinearColor.destructiveText
        case .cancelled: SamLinearColor.muted
        default: SamLinearColor.cpu
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearSpace.row) {
            if isNarrow { narrowRow } else { identityRow }
            SamLinearUsageBar(job.progressFraction, color: stateColor)
                .frame(height: SamLinearMetrics.usageBar)
                .accessibilityLabel("Transfer progress")
            if isNarrow {
                HStack(spacing: SamLinearSpace.small) {
                    statusColumn
                    Spacer(minLength: 0)
                    sizeText
                }
            }

            if let message = job.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.destructiveText)
                    .textSelection(.enabled)
            }

            if job.isExpanded { fileDetails.transition(.samReveal) }
        }
        .padding(.horizontal, SamLinearMetrics.appletRowPadding)
        .padding(.vertical, SamLinearSpace.group)
        .linearGroupRowHover()
        .contextMenu { contextMenu }
        .sheet(isPresented: $showInfo) { TransferInfoSheet(job: job) }
        .confirmationDialog("Turn on continuous \(job.operation.displayName)?", isPresented: $isConfirmingContinuous) {
            Button("Turn On", role: .destructive) { manager.setContinuousSync(true, for: job) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(RcloneJobManager.continuousSyncWarning(for: job) ?? "")
        }
        .accessibilityIdentifier("rclone.transfer.\(job.id)")
    }

    /// The paths and keys; the state, speed and size go under the bar.
    private var narrowRow: some View {
        HStack(spacing: SamLinearSpace.group) {
            paths
            Spacer(minLength: SamLinearSpace.small)
            if job.kind == .file { priorityMenu }
            keys
        }
    }

    @ViewBuilder private var paths: some View {
        Image(systemName: job.operation.icon)
            .font(.system(size: SamLinearEditorialMetrics.rowGlyphSize))
            .foregroundStyle(SamLinearColor.secondary)
            .frame(width: SamLinearEditorialMetrics.rowGlyph)
            .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: SamLinearSpace.hair) {
            pathChip(job.sourceDisplay, color: SamLinearColor.ink)
            pathChip(job.destinationDisplay, color: SamLinearColor.secondary)
        }
    }

    @ViewBuilder private var keys: some View {
        actionButtons
            .frame(width: Self.keySlot * 3 + SamLinearSpace.tight * 2, alignment: .trailing)
        disclosureButton
            .opacity(hasFiles || job.isExpanded ? 1 : 0)
            .disabled(!(hasFiles || job.isExpanded))
            .accessibilityHidden(!(hasFiles || job.isExpanded))
    }

    private var identityRow: some View {
        HStack(spacing: SamLinearSpace.group) {
            paths
            Spacer(minLength: SamLinearSpace.small)
            // Left of the size text, so the size, status, and key columns stay at one x in every row.
            if job.kind == .file { priorityMenu }
            sizeText
            statusColumn
            keys
        }
    }

    private var sizeText: some View {
        Text("\(RcloneFormat.bytes(job.progressBytes)) / \(RcloneFormat.bytes(job.effectiveTotalBytes))\(job.isSizing ? "~" : "") · \(job.progressFiles)/\(job.effectiveTotalFiles) files")
            .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).monospacedDigit().lineLimit(1)
    }

    private static let keySlot = SamLinearMetrics.toolbarButton

    /// Fixed-width status column (state, then speed while running), so every row's text lines up.
    private var statusColumn: some View {
        HStack(spacing: SamLinearSpace.small) {
            if job.state == .retrying { retryHint } else { stateBadge }
            Spacer(minLength: 0)
            if job.state == .running, job.stats.speed > 0 {
                Text(RcloneFormat.speed(job.stats.speed))
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                    .monospacedDigit().lineLimit(1)
            }
        }
        .frame(width: SamLinearControlWidth.wide)
    }

    private func pathChip(_ value: String, color: Color) -> some View {
        Text(value)
            .linearText(color: color)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(value)
    }

    private var stateBadge: some View {
        HStack(spacing: SamLinearSpace.tight) {
            Image(systemName: job.state.icon).accessibilityHidden(true)
            Text(job.state == .running ? RcloneFormat.knownETA(job.displayEta).map { "ETA \($0)" } ?? job.state.displayName
                                       : job.state.displayName)
                .monospacedDigit()
        }
        .font(.system(size: SamLinearMetrics.control, weight: .medium))
        .foregroundStyle(stateColor)
        .help("Attempt \(job.attempt)/\(job.maxRetries)")
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var retryHint: some View {
        if let nextRetryAt = job.nextRetryAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("Retrying in \(max(0, Int(nextRetryAt.timeIntervalSince(context.date).rounded())))s")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.warning).monospacedDigit()
            }
        } else {
            Text("Retrying…").linearText(SamLinearMetrics.control, color: SamLinearColor.warning)
        }
    }

    private var priorityMenu: some View {
        SamLinearSelect(
            choices: TransferPriority.allCases.reversed().map { ($0, $0.displayName) },
            selection: Binding(
                get: { job.priority },
                set: { manager.setPriority($0, for: job) }
            ),
            accessibilityLabel: "File priority",
            width: SamLinearControlWidth.regular
        )
    }

    private var actionButtons: some View {
        HStack(spacing: SamLinearSpace.tight) {
            if job.canPause { iconButton("pause", "Pause") { manager.pause(job) } }
            if job.canResume { iconButton("play", "Resume") { manager.resume(job) } }
            if manager.canRunAgain(job) { iconButton("arrow.clockwise", runAgainTitle) { manager.retry(job) } }
            iconButton("info.circle", "Transfer info") { showInfo = true }
            if job.canCancel { iconButton("xmark", "Cancel") { manager.cancel(job) } }
            if job.state.isTerminal { iconButton("trash", "Remove") { manager.remove(job) } }
        }
    }

    private var runAgainTitle: String { job.canRetry ? "Retry" : "Sync Now" }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        SamLinearIconButton(systemImage: symbol, help: label, size: SamLinearMetrics.toolbarButton, action: action)
    }

    private var disclosureButton: some View {
        SamLinearIconButton(
            systemImage: job.isExpanded ? "chevron.down" : "chevron.right",
            help: job.isExpanded ? "Hide files" : "Show files",
            size: SamLinearMetrics.toolbarButton
        ) {
            withAnimation(SamMotion.reveal) { manager.setExpanded(!job.isExpanded, for: job) }
        }
    }

    private var fileDetails: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            SamLinearColor.lineSoft.frame(height: 1)
            if job.stats.transferring.isEmpty {
                Text("No files transferring")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                    .padding(.top, SamLinearSpace.row)
            } else {
                ForEach(job.stats.transferring) { file in
                    TransferFileProgressRow(file: file, ignore: job.kind == .file ? nil : { global in
                        manager.ignoreFile(job, path: file.name, addToGlobalList: global)
                    })
                }
            }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button("Transfer Info…") { showInfo = true }
        Divider()
        if let provider = manager.websiteName(for: job.sourceFs) {
            Button("Open Source in \(provider)") {
                manager.openFolderInWebsite(fs: job.sourceFs, transferKind: job.kind)
            }
            .disabled(!manager.daemonIsHealthy)
        }
        if let provider = manager.websiteName(for: job.destinationFs) {
            Button("Open Destination in \(provider)") {
                manager.openFolderInWebsite(fs: job.destinationFs, transferKind: job.kind)
            }
            .disabled(!manager.daemonIsHealthy)
        }
        if manager.websiteName(for: job.sourceFs) != nil || manager.websiteName(for: job.destinationFs) != nil {
            Divider()
        }
        if job.canPause { Button("Pause") { manager.pause(job) } }
        if job.canResume { Button("Resume") { manager.resume(job) } }
        if manager.canRunAgain(job) { Button(runAgainTitle) { manager.retry(job) } }
        if job.canCancel { Button("Cancel") { manager.cancel(job) } }
        if RcloneJobManager.supportsContinuousSync(job), job.state == .completed || job.continuousSync {
            Button(job.continuousSync ? "Turn Off Continuous Sync" : "Turn On Continuous Sync") {
                if !job.continuousSync, !manager.automaticAllowed {
                    ToolActionRouter.shared.openMainPage(toolID: ProPackage.proPageID)
                } else if !job.continuousSync, RcloneJobManager.continuousSyncWarning(for: job) != nil {
                    isConfirmingContinuous = true
                } else {
                    manager.setContinuousSync(!job.continuousSync, for: job)
                }
            }
        }
        if job.state.isTerminal { Button("Remove", role: .destructive) { manager.remove(job) } }
    }
}

private struct TransferFileProgressRow: View {
    let file: FileProgress
    /// Nil for a single file transfer, which takes no ignore rules.
    let ignore: ((Bool) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SamLinearSpace.row) {
                Text(file.name)
                    .font(.system(size: SamLinearMetrics.control, design: .monospaced))
                    .foregroundStyle(SamLinearColor.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(RcloneFormat.bytes(file.size))
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).monospacedDigit()
                SamLinearUsageBar(file.fraction, color: SamLinearColor.cpu)
                    .frame(width: SamLinearSpace.page * 3, height: SamLinearMetrics.usageBar)
                Text("\(file.percentage)%").linearText(SamLinearMetrics.control).monospacedDigit()
                Text(RcloneFormat.speed(file.speed))
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).monospacedDigit()
                if let ignore {
                    SamMenuButton("Ignore this file", systemImage: "nosign", variant: .borderedIcon, items: [
                        .item(.init("Ignore This Time") { ignore(false) }),
                        .item(.init("Ignore and Add to Ignore List") { ignore(true) })
                    ])
                }
            }
            .frame(minHeight: SamTable.rowHeight(.regular))
            SamLinearColor.lineSoft.frame(height: 1)
        }
    }
}
