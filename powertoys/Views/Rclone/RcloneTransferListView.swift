import SamUI
import SwiftUI

struct RcloneTransferListView: View {
    @Environment(RcloneJobManager.self) private var manager

    private var emptyTitle: String {
        switch manager.filter {
        case .all: "No transfers yet"
        case .active: "No active transfers"
        case .completed: "No completed transfers"
        case .failed: "No failed transfers"
        }
    }

    var body: some View {
        let jobs = manager.filteredJobs
        RSyncFixedPane {
            if let message = manager.errorBanner {
                SamLinearBanner(.error, title: message) {
                    if manager.rcloneIsMissing {
                        Button("Open Settings") { ToolPageRouter.shared.post(tool: "rclone", page: "settings") }
                    }
                    Button("Dismiss") { manager.errorBanner = nil }
                }
            }
            if manager.isGloballyPaused {
                SamLinearBanner(.info, title: "All transfers are paused.", message: "Resume a transfer or choose Resume all.")
            }

            if jobs.isEmpty {
                if RcloneTransferPresentation.showsNewTransferAction(for: manager.filter) {
                    SamLinearEmptyState(emptyTitle, systemImage: "tray", message: emptyCaption) {
                        Button("New Transfer") { manager.isPresentingNewTransfer = true }
                            .buttonStyle(SamLinearButtonStyle(.soft))
                            .disabled(manager.rcloneIsMissing)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SamLinearEmptyState(emptyTitle, systemImage: "tray", message: emptyCaption)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
                        if RcloneTransferPresentation.showsNewTransferAction(for: manager.filter) {
                            CloudSyncTiles(active: manager.activeJobs)
                                .environment(\.samLinearPanelStyle, .fillSteps)
                        }
                        SamLinearList {
                            ForEach(jobs) { TransferJobRow(job: $0) }
                        }
                    }
                }
                .samScrollIndicators()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityIdentifier("rclone.transfers.\(manager.filter.rawValue)")
    }

    private var emptyCaption: String {
        RcloneTransferPresentation.emptyCaption(for: manager.filter)
    }
}

enum RcloneTransferPresentation {
    static func title(for filter: JobFilter) -> String {
        switch filter {
        case .all: "All transfers"
        case .active: "Active transfers"
        case .completed: "Completed transfers"
        case .failed: "Failed transfers"
        }
    }

    static func subtitle(
        for filter: JobFilter,
        activeCount: Int,
        filteredCount: Int,
        aggregateSpeed: Double
    ) -> String {
        switch filter {
        case .all, .active:
            let active = "\(activeCount) active"
            return aggregateSpeed > 0 ? "\(active) · \(RcloneFormat.speed(aggregateSpeed))" : active
        case .completed:
            return "\(filteredCount) completed"
        case .failed:
            return "\(filteredCount) failed"
        }
    }

    static func emptyCaption(for filter: JobFilter) -> String {
        switch filter {
        case .all, .active:
            return "Create a transfer between a local folder and a remote."
        case .completed:
            return "Completed transfers stay here until you clear them."
        case .failed:
            return "Failed and cancelled transfers stay here until you clear them."
        }
    }

    static func showsNewTransferAction(for filter: JobFilter) -> Bool {
        filter == .all || filter == .active
    }
}

/// The transfer page's pane toolbar actions: the summary, Clear finished, and Pause or Resume all.
struct RcloneTransferActions: View {
    @Environment(RcloneJobManager.self) private var manager

    private var subtitle: String {
        RcloneTransferPresentation.subtitle(
            for: manager.filter,
            activeCount: manager.activeJobs.count,
            filteredCount: manager.filteredJobs.count,
            aggregateSpeed: manager.aggregateSpeed
        )
    }

    var body: some View {
        LinearCaption(subtitle)
        if manager.jobs.contains(where: { $0.state.isTerminal && !$0.continuousSync }) {
            Button("Clear finished") { manager.clearFinished() }
                .buttonStyle(SamLinearButtonStyle(.soft))
        }
        if manager.isGloballyPaused || !manager.activeJobs.isEmpty {
            Button(manager.isGloballyPaused ? "Resume all" : "Pause all") {
                manager.isGloballyPaused ? manager.resumeAll() : manager.pauseAll()
            }
            .buttonStyle(SamLinearButtonStyle(.soft))
        }
    }
}
