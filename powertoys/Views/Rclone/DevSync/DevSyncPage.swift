//
//  DevSyncPage.swift
//  powertoys
//

import SwiftUI
import SamUI

enum DevSyncFormat {
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func relative(_ date: Date?, fallback: String = "Never") -> String {
        guard let date else { return fallback }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    static func count(_ value: Int, singular: String, plural: String) -> String {
        "\(value) \(value == 1 ? singular : plural)"
    }
}

enum DevSyncSidebarBadge {
    static func count(_ count: Int) -> Int? {
        count > 0 ? count : nil
    }
}

struct DevSyncSectionHeader: View {
    let title: String

    var body: some View {
        SamLinearSectionCaption(title)
    }
}

struct DevSyncStateBadge: View {
    let icon: String
    let title: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .linearText(SamLinearMetrics.control, color: tint)
            Text(title)
                .linearText(SamLinearMetrics.control, color: tint)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct DevSyncIconButton: View {
    let icon: String
    let label: String
    var tint: Color = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: SamLinearMetrics.control))
                .foregroundStyle(tint)
                .frame(width: SamLinearMetrics.appletRowAction, height: SamLinearMetrics.appletRowAction)
        }
        .buttonStyle(SamLinearButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

struct DevSyncValueRow: View {
    let label: String
    let value: String
    var icon: String?
    var tint: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .linearText(SamLinearMetrics.control, color: tint)
                }
                Text(value)
                    .linearText(SamLinearMetrics.control, color: tint)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}

// MARK: - Page

struct DevSyncPage: View {
    var manager: DevSyncManager = .shared

    static func title(for manager: DevSyncManager) -> String {
        guard let pair = manager.selectedPair else { return "Dev Sync" }
        return manager.isShowingPairSettings ? "\(pair.displayName) Settings" : pair.displayName
    }

    var body: some View {
        // Without Pro, pairs set up earlier stay here with Sync Now. With none, the locked page shows.
        ProPackage.gate("rclone", AnyView(page), locked: manager.hasLoaded && manager.pairs.isEmpty ? nil : AnyView(page))
            .task { await manager.loadIfNeeded() }
    }

    private var page: some View {
        @Bindable var manager = manager

        return Group {
            if !manager.hasLoaded {
                ProgressView("Loading Dev Sync…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let pair = manager.selectedPair {
                if manager.isShowingPairSettings {
                    DevSyncPairSettingsPage(pair: pair, manager: manager)
                } else {
                    DevSyncPairPage(pair: pair, manager: manager)
                }
            } else {
                emptyState
            }
        }
        .sheet(isPresented: $manager.isPresentingSetup) {
            DevSyncSetupSheet()
        }
        .sheet(item: $manager.previewPlan) { plan in
            SamLinearSheet("Pending Changes", width: .medium, close: { manager.previewPlan = nil }) {
                Text(plan.summary.primaryActionTitle)
                    .font(.system(size: SamLinearMetrics.body, weight: .semibold))
                    .foregroundStyle(SamLinearColor.ink)
                if !plan.scanComplete {
                    Text("The scan is incomplete. Deletions are blocked.").linearText(SamLinearMetrics.control, color: SamLinearColor.warning)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if plan.actions.isEmpty {
                            Text("No pending changes.").linearText()
                        }
                        ForEach(Array(zip(plan.actions.indices, plan.actions)), id: \.1.id) { index, action in
                            HStack(spacing: SamLinearMetrics.appletActionGap) {
                                Text(action.relativePath)
                                    .font(.system(size: SamLinearMetrics.control, design: .monospaced))
                                    .foregroundStyle(SamLinearColor.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).help(action.relativePath)
                                Text(action.reason).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).lineLimit(1).help(action.reason)
                            }
                            .samTableRow(index: index)
                        }
                    }
                }
                .samScrollIndicators()
                .frame(height: SamLinearSpace.page * 12)
            } footer: {
                Button("Done") { manager.previewPlan = nil }
                    .buttonStyle(SamLinearButtonStyle(.push))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var emptyState: some View {
        RSyncFixedPane {
            SamLinearEmptyState("Dev Sync is not set up", systemImage: "externaldrive.badge.plus", message: "Dev Sync copies a folder of projects on this Mac to an external drive. You see every change before files move.") {
                Button {
                    manager.isPresentingSetup = true
                } label: {
                    Label("Set Up Dev Sync", systemImage: "plus")
                }
                .buttonStyle(SamLinearButtonStyle(.soft))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Pair page

private struct DevSyncPairPage: View {
    @State private var isConfirmingRemoval = false

    let pair: DevSyncPair
    let manager: DevSyncManager

    private var status: DevPairStatus { manager.status(for: pair.id) }
    private var subtitle: String {
        [
            status.state.displayName,
            "\(pair.externalRoot.volumeName.isEmpty ? "External drive" : pair.externalRoot.volumeName) \(status.volumeOnline ? "online" : "offline")",
            "synced \(DevSyncFormat.relative(status.lastSuccessAt, fallback: "never"))"
        ].joined(separator: " · ")
    }

    var body: some View {
        RSyncFixedPane {
            RSyncPageToolbar {
                LinearCaption(subtitle)
            } trailing: {
                DevSyncPairActions(pair: pair, manager: manager, isConfirmingRemoval: $isConfirmingRemoval)
            }

            if let banner = manager.errorBanner {
                DevSyncErrorBanner(message: banner) { manager.errorBanner = nil }
            }
            if !RcloneJobManager.shared.automaticAllowed { RSyncByHandBanner() }

            DevSyncStatusCard(pair: pair, status: status)

            DevSyncProjectsList(pair: pair, manager: manager)
                .frame(maxHeight: .infinity)

            safetyCard
        }
        .confirmationDialog("Remove \"\(pair.displayName)\"?", isPresented: $isConfirmingRemoval) {
            Button("Remove Pair, Keep Safety Store", role: .destructive) {
                Task { await manager.removePair(pairID: pair.id, deleteSafetyStore: false) }
            }
            Button("Remove Pair and Delete Safety Store", role: .destructive) {
                Task { await manager.removePair(pairID: pair.id, deleteSafetyStore: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removing the pair stops syncing and keeps every project file on both drives. The safety store holds retained versions and conflict copies in .cloudsync-system on the external drive.")
        }
    }

    private var safetyCard: some View {
        SamLinearAppletSection("Safety") {
            SamLinearAppletRow(manager.safetyStoreURL(for: pair).path) {
                LinearCaption(RcloneFormat.bytes(status.safetyStoreBytes), monospaced: true)
                Button("Open Safety Store") { manager.reveal(manager.safetyStoreURL(for: pair)) }
                    .buttonStyle(SamLinearButtonStyle(.soft))
            }
            .help(manager.safetyStoreURL(for: pair).path)
        }
    }
}

private struct DevSyncProjectsList: View {
    let pair: DevSyncPair
    let manager: DevSyncManager

    @State private var projection = DevSyncProjectsProjection.empty
    @State private var projectionTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
                if projection.groups.isEmpty {
                    SamLinearAppletSection("Projects") {
                        SamLinearAppletRow("No projects discovered yet.") { EmptyView() }
                    }
                } else {
                    ForEach(projection.groups) { group in
                        SamLinearAppletSection(group.title.isEmpty ? "Projects" : group.title) {
                            ForEach(group.projects) { project in
                                DevSyncProjectRow(pair: pair, project: project, manager: manager)
                            }
                        }
                    }
                }

                let recoveryRecords = manager.status(for: pair.id).recoveryRecords
                if !recoveryRecords.isEmpty {
                    SamLinearAppletSection("Earlier versions to review") {
                        ForEach(recoveryRecords) { record in
                            SamLinearAppletRow(
                                record.originalRelativePath,
                                detail: "\(record.side == .internal ? "Mac" : "Drive") version kept \(DevSyncFormat.relative(record.createdAt)). A sync was interrupted before it finished."
                            ) {
                                Button("Restore from History") { resolve(record, restore: true) }
                                    .buttonStyle(SamLinearButtonStyle(.soft))
                                    .help("Moves the current file to the Safety Store and puts this version back")
                                Button("Keep Current") { resolve(record, restore: false) }
                                    .buttonStyle(SamLinearButtonStyle(.soft))
                                    .help("Leaves the current file in place. This version stays in the Safety Store until its retention ends")
                            }
                            .help(record.originalRelativePath)
                        }
                    }
                }

                if !projection.conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: SamLinearSpace.group) {
                        Text("Conflicts")
                            .linearText(SamLinearMetrics.control, weight: .semibold, color: SamLinearColor.secondary)
                            .padding(.leading, SamLinearMetrics.appletRowPadding)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(projection.conflicts) { conflict in
                            DevSyncConflictCard(pair: pair, conflict: conflict, manager: manager)
                        }
                    }
                }
            }
            .padding(.bottom, SamLinearEditorialMetrics.bottom)
        }
        .samScrollIndicators()
        .task(id: pair.id) { rebuildProjection() }
        .onChange(of: manager.projects(for: pair.id)) { rebuildProjection() }
        .onChange(of: manager.conflicts[pair.id] ?? []) { rebuildProjection() }
        .onChange(of: manager.focusedConflictProjectID) { rebuildProjection() }
        .onDisappear {
            projectionTask?.cancel()
            projectionTask = nil
        }
    }

    private func resolve(_ record: DevSafetyRecord, restore: Bool) {
        Task { await manager.resolveRecovery(pairID: pair.id, recordID: record.id, restore: restore) }
    }

    private func rebuildProjection() {
        projectionTask?.cancel()
        let projects = manager.projects(for: pair.id)
        let conflicts = manager.conflicts[pair.id] ?? []
        let focusedProjectID = manager.focusedConflictProjectID

        projectionTask = Task {
            let prepared = await Task.detached(priority: .userInitiated) {
                DevSyncProjectsProjection.make(
                    projects: projects,
                    conflicts: conflicts,
                    focusedProjectID: focusedProjectID
                )
            }.value
            guard !Task.isCancelled else { return }
            projection = prepared
        }
    }
}

// MARK: - Actions

private struct DevSyncPairActions: View {
    let pair: DevSyncPair
    let manager: DevSyncManager
    @Binding var isConfirmingRemoval: Bool

    private var status: DevPairStatus { manager.status(for: pair.id) }
    private var isPaused: Bool { status.state == .paused }

    var body: some View {
        @Bindable var manager = manager

        if manager.pairs.count > 1 {
            SamLinearSelect(
                choices: manager.pairs.map { (Optional($0.id), $0.displayName) },
                selection: $manager.selectedPairID,
                accessibilityLabel: "Selected pair",
                width: SamLinearControlWidth.wide
            )
        }

        SamMenuButton("More Dev Sync actions", variant: .borderedIcon, items: [
            .item(.init("Preview Pending") { Task { await manager.previewPending(pairID: pair.id) } }),
            .item(.init("Verify Now") { Task { await manager.verifyNow(pairID: pair.id) } }),
            .separator(),
            .item(.init("Open Folder on Drive") { manager.open(manager.externalRootURL(for: pair)) }),
            .item(.init("Open Safety Store") { manager.reveal(manager.safetyStoreURL(for: pair)) }),
            .item(.init("Repair Links") { Task { await manager.repairLinks(pairID: pair.id) } }),
            .separator(),
            .item(.init("Pair Settings") { manager.isShowingPairSettings = true }),
            .item(.init("New Pair…") {
                if RcloneJobManager.shared.automaticAllowed { manager.isPresentingSetup = true }
                else { ToolActionRouter.shared.openMainPage(toolID: ProPackage.proPageID) }
            }),
            .item(.init("Remove Pair…", role: .destructive) { isConfirmingRemoval = true })
        ])

        Button(isPaused ? "Resume" : "Pause") {
            Task {
                if isPaused {
                    await manager.resume(pairID: pair.id)
                } else {
                    await manager.pause(pairID: pair.id)
                }
            }
        }
        .buttonStyle(SamLinearButtonStyle(.soft))

        Button("Sync Now") {
            Task { await manager.syncNow(pairID: pair.id) }
        }
        .buttonStyle(SamLinearButtonStyle(.soft))
        .disabled(!status.volumeOnline)
    }
}

// MARK: - Status card

private struct DevSyncStatusCard: View {
    let pair: DevSyncPair
    let status: DevPairStatus

    private let columns = [
        GridItem(.flexible(minimum: 160), spacing: 20, alignment: .leading),
        GridItem(.flexible(minimum: 160), spacing: 20, alignment: .leading)
    ]

    var body: some View {
        SamLinearAppletGroup {
            VStack(alignment: .leading, spacing: SamLinearSpace.row) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                DevSyncValueRow(
                    label: "Drive",
                    value: status.volumeOnline ? "Online" : "Offline",
                    icon: status.volumeOnline ? "externaldrive.fill" : "externaldrive.badge.xmark",
                    tint: status.volumeOnline ? .green : .orange
                )
                DevSyncValueRow(
                    label: "Phase",
                    value: status.phaseDetail ?? status.state.displayName,
                    icon: status.state.icon,
                    tint: status.state.tint
                )
                DevSyncValueRow(label: "Last sync", value: DevSyncFormat.relative(status.lastSuccessAt))
                DevSyncValueRow(label: "Next sync", value: DevSyncFormat.relative(status.nextCheckpointAt, fallback: RcloneJobManager.shared.automaticAllowed ? "On change" : "When you start it"))
                DevSyncValueRow(
                    label: "Pending",
                    value: "\(DevSyncFormat.count(status.pendingProjectCount, singular: "project", plural: "projects")) · \(RcloneFormat.bytes(status.pendingBytes))"
                )
                DevSyncValueRow(label: "Written today", value: RcloneFormat.bytes(status.bytesWrittenToday))
                DevSyncValueRow(
                    label: "Conflicts",
                    value: "\(status.conflictCount)",
                    icon: status.conflictCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle",
                    tint: status.conflictCount > 0 ? .red : .green
                )
                DevSyncValueRow(
                    label: "Changed on drive",
                    value: "\(status.driftCount)",
                    icon: status.driftCount > 0 ? "arrow.triangle.branch" : "checkmark.circle",
                    tint: status.driftCount > 0 ? .orange : .green
                )
                DevSyncValueRow(label: "Safety store", value: RcloneFormat.bytes(status.safetyStoreBytes))
                DevSyncValueRow(label: "rsync", value: status.rsyncSummary ?? "Not checked")
            }

            if let fraction = status.progressFraction {
                DevSyncProgressCapsule(fraction: fraction, tint: status.state.tint)
                    .frame(height: 6)
                    .accessibilityLabel("Sync progress")
                    .accessibilityValue("\(Int(fraction * 100)) percent")
            }

            if let error = status.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.warning)
                    .textSelection(.enabled)
            }
            }
            .padding(SamLinearMetrics.appletRowPadding)
        }
    }
}

struct DevSyncProgressCapsule: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(SamLinearColor.barTrack)
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
    }
}

/// Without Pro, over jobs and pairs that would sync on their own.
struct RSyncByHandBanner: View {
    var body: some View {
        SamLinearBanner(.info, title: "With Pro, these folders sync on their own.",
                        message: "Their settings are kept. Click Sync Now to copy the changes yourself.") {
            Button("Get Pro") { ToolActionRouter.shared.openMainPage(toolID: ProPackage.proPageID) }
                .buttonStyle(SamLinearButtonStyle(.soft))
        }
    }
}

struct DevSyncErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        SamLinearBanner(.error, title: message) {
            DevSyncIconButton(icon: "xmark", label: "Dismiss", action: dismiss)
        }
    }
}

nonisolated struct DevSyncProjectsProjection: Sendable {
    let groups: [DevSyncProjectGrouping]
    let conflicts: [DevConflict]

    static let empty = DevSyncProjectsProjection(groups: [], conflicts: [])

    static func make(
        projects: [DevProject],
        conflicts: [DevConflict],
        focusedProjectID: UUID?
    ) -> DevSyncProjectsProjection {
        DevSyncProjectsProjection(
            groups: DevSyncProjectGrouping.groups(projects),
            conflicts: conflicts
                .filter { !$0.isResolved }
                .sorted { left, right in
                    let leftFocused = left.projectID == focusedProjectID
                    let rightFocused = right.projectID == focusedProjectID
                    if leftFocused != rightFocused { return leftFocused }
                    return left.createdAt < right.createdAt
                }
        )
    }
}

nonisolated struct DevSyncProjectGrouping: Identifiable, Sendable {
    var title: String
    var projects: [DevProject]
    var id: String { title }

    static func groups(_ projects: [DevProject]) -> [DevSyncProjectGrouping] {
        var order: [String] = []
        var byTitle: [String: [DevProject]] = [:]
        for project in projects {
            let title = project.isRootUnit ? "" : (project.relativePath.split(separator: "/").count > 1 ? String(project.relativePath.split(separator: "/")[0]) : "")
            if byTitle[title] == nil { order.append(title) }
            byTitle[title, default: []].append(project)
        }
        let sorted = order.sorted { left, right in
            if left.isEmpty != right.isEmpty { return left.isEmpty }
            return left.localizedStandardCompare(right) == .orderedAscending
        }
        return sorted.map { title in
            DevSyncProjectGrouping(title: title, projects: (byTitle[title] ?? []).sorted { left, right in
                if left.isRootUnit != right.isRootUnit { return left.isRootUnit }
                return left.relativePath.localizedStandardCompare(right.relativePath) == .orderedAscending
            })
        }
    }
}
