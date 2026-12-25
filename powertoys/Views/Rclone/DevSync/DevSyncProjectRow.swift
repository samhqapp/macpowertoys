//
//  DevSyncProjectRow.swift
//  powertoys
//

import SwiftUI
import SamUI

struct DevSyncProjectRow: View {
    let pair: DevSyncPair
    let project: DevProject
    let manager: DevSyncManager

    @State private var isShowingDrift = false
    @State private var pendingDrift: (path: String, resolution: DevDriftResolution)?
    @State private var isConfirmingExternalDelete = false
    @State private var isConfirmingDeletions = false

    private var driftPaths: [String] { manager.driftPaths[project.id] ?? [] }

    private func replacedCopy(_ resolution: DevDriftResolution?) -> String {
        resolution == .adoptExternal ? "Mac" : "drive"
    }

    private func safetyRetentionText(_ copy: String, days: Int) -> String {
        days > 0
            ? "The \(copy) copy stays in the Safety Store for \(DevSyncFormat.count(days, singular: "day", plural: "days"))."
            : "Safety Store retention is 0 days, so nothing is kept to recover."
    }

    private func driftMessage(_ path: String, _ resolution: DevDriftResolution) -> String {
        let replacement = resolution == .adoptExternal
            ? "\(path) on this Mac is replaced with the drive version."
            : "\(path) on the drive is replaced with the Mac version."
        return "\(replacement) \(safetyRetentionText(replacedCopy(resolution), days: pair.configuration.safety.retainOverwritesDays))"
    }

    private var linkNeedsRepair: Bool {
        guard let link = manager.link(for: project) else { return false }
        return link.state != .healthy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearSpace.row) {
            identityLine

            ForEach(project.warnings, id: \.self) { warning in
                Label(warning.displayName, systemImage: "exclamationmark.triangle.fill")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.warning)
            }

            if project.state == .missing {
                missingDecisions
            }
            if let count = project.pendingDeletionCount {
                deletionDecision(count)
            }
        }
        .padding(.horizontal, SamLinearSpace.section)
        .padding(.vertical, SamLinearSpace.row)
        .frame(minHeight: SamLinearEditorialMetrics.toolRow)
        .linearGroupRowHover()
        .overlay(alignment: .bottom) { SamLinearColor.lineSoft.frame(height: 1) }
        .confirmationDialog("Replace the \(replacedCopy(pendingDrift?.resolution)) copy in \"\(project.displayName)\"?", isPresented: Binding(
            get: { pendingDrift != nil }, set: { if !$0 { pendingDrift = nil } }
        ), presenting: pendingDrift) { drift in
            Button(drift.resolution.displayName, role: .destructive) { resolveDrift(drift.path, drift.resolution) }
            Button("Cancel", role: .cancel) {}
        } message: { drift in
            Text(driftMessage(drift.path, drift.resolution))
        }
        .confirmationDialog("Delete \"\(project.displayName)\" from the drive?", isPresented: $isConfirmingExternalDelete) {
            Button("Delete from Drive", role: .destructive) { decideMissingProject(.deleteExternalToHistory) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The project is already gone from the Mac. \(safetyRetentionText("drive", days: pair.configuration.safety.retainDeletesDays))")
        }
        .confirmationDialog("Delete the other copies in \"\(project.displayName)\"?", isPresented: $isConfirmingDeletions) {
            Button("Delete Files", role: .destructive) {
                Task { await manager.approveDeletions(pairID: pair.id, projectID: project.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(safetyRetentionText("remaining", days: pair.configuration.safety.retainDeletesDays))        }
    }

    private func resolveDrift(_ path: String, _ resolution: DevDriftResolution) {
        Task {
            await manager.resolveDrift(pairID: pair.id, projectID: project.id, relativePath: path, resolution: resolution)
        }
    }

    private func decideMissingProject(_ decision: DevMissingProjectDecision) {
        Task { await manager.decideMissingProject(pairID: pair.id, projectID: project.id, decision: decision) }
    }

    // MARK: Identity

    private var identityLine: some View {
        HStack(spacing: 10) {
            residencyChip
            VStack(alignment: .leading, spacing: 2) {
                Text(project.displayName)
                    .linearText()
                Text(project.isRootUnit ? "Files outside repositories" : project.relativePath)
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: SamLinearSpace.row)
            Text(metricsText).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).lineLimit(1).help(metricsText)
            DevSyncStateBadge(
                icon: project.residency.icon,
                title: project.residency.displayName,
                tint: SamLinearColor.secondary
            )
            DevSyncStateBadge(
                icon: stateIcon,
                title: project.state.displayName,
                tint: project.state.tint
            )
            if !driftPaths.isEmpty { driftButton }
            DevSyncIconButton(icon: "arrow.triangle.2.circlepath", label: "Sync Project") {
                Task { await manager.syncProject(pairID: pair.id, projectID: project.id) }
            }
            DevSyncIconButton(icon: "list.bullet.clipboard", label: "Preview") {
                Task { await manager.previewProject(pairID: pair.id, projectID: project.id) }
            }
            projectMenu
        }
    }

    private var residencyChip: some View {
        Image(systemName: project.residency.icon)
            .linearText(weight: .semibold, color: SamLinearColor.accent)
            .frame(width: SamLinearMetrics.navIcon)
            .accessibilityHidden(true)
    }

    private var stateIcon: String {
        switch project.state {
        case .clean: return "checkmark.circle.fill"
        case .syncing: return "arrow.up.arrow.down.circle"
        case .conflict: return "exclamationmark.triangle.fill"
        case .destinationDrift: return "arrow.triangle.branch"
        case .linkOffline, .linkMissing: return "link.badge.plus"
        case .missing: return "questionmark.circle"
        case .paused: return "pause.circle.fill"
        case .error, .blockedByTopology, .blockedByFileSystem: return "hand.raised.fill"
        default: return "clock"
        }
    }

    // MARK: Metrics

    private var metricsText: String {
        [
            "included \(RcloneFormat.bytes(project.includedBytes))",
            "excluded \(RcloneFormat.bytes(project.excludedBytes))",
            "synced \(DevSyncFormat.relative(project.lastSuccessAt, fallback: "never"))"
        ].joined(separator: " · ")
    }

    private var driftButton: some View {
        Button {
            isShowingDrift = true
        } label: {
            DevSyncStateBadge(
                icon: "arrow.triangle.branch",
                title: DevSyncFormat.count(driftPaths.count, singular: "file changed on the drive", plural: "files changed on the drive"),
                tint: SamLinearColor.warning
            )
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .contentShape(Rectangle())
        .accessibilityLabel("Choose a version of the files changed on the drive")
        .popover(isPresented: $isShowingDrift, arrowEdge: .bottom) {
            driftPopover.samFocusPolicy().samOpaquePopover()
        }
    }

    private var driftPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            DevSyncSectionHeader(title: "Changed on the drive")
            ForEach(driftPaths, id: \.self) { path in
                VStack(alignment: .leading, spacing: 4) {
                    Text(path)
                        .font(.system(size: SamLinearMetrics.control, design: .monospaced))
                        .foregroundStyle(SamLinearColor.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        // `restoreToExternal` does the same as `overwriteExternal`, so it has no button.
                        ForEach([DevDriftResolution.overwriteExternal, .adoptExternal], id: \.self) { resolution in
                            Button(resolution.displayName) {
                                isShowingDrift = false
                                pendingDrift = (path, resolution)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
    }

    // MARK: Menu

    private var projectMenu: some View {
        SamMenuButton("More actions for \(project.displayName)", variant: .borderedIcon) {
            var items: [SamPopupMenuEntry] = []
            if !project.isRootUnit {
                if project.residency == .mirrored || project.residency == .internalOnlyPendingMirror {
                    items.append(.item(.init("Move to Drive") {
                        Task { await manager.moveToExternal(pairID: pair.id, projectID: project.id) }
                    }))
                } else {
                    items.append(.item(.init("Move to This Mac") {
                        Task { await manager.bringInternal(pairID: pair.id, projectID: project.id) }
                    }))
                }
            }
            items.append(.item(.init(project.explicitlyExcluded ? "Include Project" : "Exclude Project") {
                Task { await manager.setProjectExcluded(pairID: pair.id, projectID: project.id, excluded: !project.explicitlyExcluded) }
            }))
            items.append(.item(.init("Edit Rules") { manager.isShowingPairSettings = true }))
            if linkNeedsRepair {
                items.append(.item(.init("Repair Link") { Task { await manager.repairLink(pairID: pair.id, projectID: project.id) } }))
            }
            if project.state == .conflict {
                items.append(.item(.init("Resolve Conflict") { manager.focusedConflictProjectID = project.id }))
            }
            items.append(.separator())
            items.append(.item(.init("Open Folder") { manager.open(realLocation) }))
            return items
        }
    }

    private var realLocation: URL {
        let side: DevSyncSide = project.residency == .externalResident || project.residency == .externalOnlyPendingLink
            ? .external
            : .internal
        return pair.root(for: side).url.appendingPathComponent(project.relativePath, isDirectory: true)
    }

    // MARK: Many deleted files

    private func deletionDecision(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(DevSyncFormat.count(count, singular: "file is", plural: "files are")) gone from one side. This project waits until you delete the other copies or put the files back.")
                .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
            Button("Delete the Other Copies") { isConfirmingDeletions = true }
                .controlSize(.small)
        }
    }

    // MARK: Missing project

    private var missingDecisions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This project is no longer on this Mac.")
                .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
            HStack(spacing: 8) {
                ForEach(DevMissingProjectDecision.allCases, id: \.self) { decision in
                    Button(decision.displayName) {
                        if decision == .deleteExternalToHistory {
                            isConfirmingExternalDelete = true
                        } else {
                            decideMissingProject(decision)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
