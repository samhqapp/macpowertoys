import SamUI
import SwiftUI

struct RcloneTransferListView: View {
    @Environment(RcloneJobManager.self) private var manager
    @Environment(\.rsyncNewTransfer) private var newTransfer
    /// The filter and the actions on the page, where no sidebar and pane toolbar hold them.
    var showsToolbar = false

    private func openNewTransfer() {
        if let newTransfer { newTransfer.wrappedValue = true } else { manager.isPresentingNewTransfer = true }
    }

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
            if showsToolbar { toolbar }
            RSyncEngineBanner()
            if let message = manager.errorBanner, RSyncEngineProblem(manager.daemon.state) == nil {
                SamLinearBanner(.error, title: message) {
                    Button("Dismiss") { manager.errorBanner = nil }
                }
            }
            if !manager.automaticAllowed, manager.jobs.contains(where: \.continuousSync) {
                // The gate also starts the trial of someone who has such jobs and no trial yet.
                ProPackage.gate("rclone", AnyView(EmptyView()), locked: AnyView(RSyncByHandBanner()))
            }
            if manager.isGloballyPaused {
                SamLinearBanner(.info, title: "All transfers are paused.", message: "Resume a transfer or choose Resume all.")
            }

            if jobs.isEmpty {
                if RcloneTransferPresentation.showsNewTransferAction(for: manager.filter) {
                    SamLinearEmptyState(emptyTitle, systemImage: "tray", message: emptyCaption) {
                        Button("New Transfer", action: openNewTransfer)
                            .buttonStyle(SamLinearButtonStyle(.soft))
                            .disabled(!manager.daemonIsHealthy)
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

    private var toolbar: some View {
        @Bindable var manager = manager
        return RSyncPageToolbar {
            SamLinearSegmented(choices: JobFilter.allCases.map { ($0, $0 == .all ? "All" : $0.displayName) }, selection: $manager.filter,
                               accessibilityLabel: "Transfers to show")
        } trailing: {
            RcloneTransferActions(showsSummary: false)
            Button(action: openNewTransfer) { Label("New Transfer", systemImage: "plus") }
                .buttonStyle(SamLinearButtonStyle(.pushProminent))
                .disabled(!manager.daemonIsHealthy)
                .accessibilityIdentifier("rclone.new-transfer")
        }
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
    @Environment(\.rsyncIsNarrow) private var isNarrow
    var showsSummary = true

    private var subtitle: String {
        RcloneTransferPresentation.subtitle(
            for: manager.filter,
            activeCount: manager.activeJobs.count,
            filteredCount: manager.filteredJobs.count,
            aggregateSpeed: manager.aggregateSpeed
        )
    }

    var body: some View {
        if showsSummary { LinearCaption(subtitle) }
        if manager.jobs.contains(where: { $0.state.isTerminal && !$0.continuousSync }) {
            key("Clear finished", symbol: "xmark.bin") { manager.clearFinished() }
        }
        if manager.isGloballyPaused || !manager.activeJobs.isEmpty {
            key(manager.isGloballyPaused ? "Resume all" : "Pause all", symbol: manager.isGloballyPaused ? "play" : "pause") {
                manager.isGloballyPaused ? manager.resumeAll() : manager.pauseAll()
            }
        }
    }

    /// The main window's page has no room for both words beside the filter and New Transfer.
    @ViewBuilder private func key(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        if isNarrow { SamLinearIconButton(systemImage: symbol, help: title, size: 28, action: action) }
        else { Button(title, action: action).buttonStyle(SamLinearButtonStyle(.soft)) }
    }
}
