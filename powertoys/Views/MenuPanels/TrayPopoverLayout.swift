import SamUI
import SwiftUI

enum TrayPopoverLayout {
    /// The combined panel's surface style.
    static let style = SamLinearPanelStyle.fillSteps
    static let width = SamLinearMetrics.panelWidth
    static let bodyWidth = width - 2 * style.bodyInset

    static func width(for applet: AppletHooks?, combined: Bool = false) -> CGFloat {
        combined && applet?.fitsMenu == true ? width : applet?.panelWidth ?? width
    }
    static let minimumBodyHeight: CGFloat = 54
    /// The v15 panel chrome around the body: the top bar plus the body top and bottom padding.
    static let chromeHeight = style.bodyTopUnderBar + SamLinearMetrics.panelBodyBottom + style.bar
    static let heightFraction = SamMenuMetrics.heightFraction
    static let homeToolIDs = ["color-picker", "text-extractor", "awake", "ruler"]
    static let defaultComplexTabs = TrayTab.allCases.filter { $0 != .home }

    /// The tallest body that keeps the whole panel inside its display ceiling.
    static func maximumBodyHeight(panelCeiling: CGFloat) -> CGFloat {
        max(minimumBodyHeight, panelCeiling - chromeHeight)
    }

    static func ids(_ order: String) -> [String] { order.split(separator: ",").map(String.init) }

    /// Home was not in the order before it could move, and then it is first.
    private static func withHome(_ ids: [String]) -> [String] {
        ids.contains(TrayTab.home.rawValue) ? ids : [TrayTab.home.rawValue] + ids
    }

    /// The saved order, and behind it every tab the user never moved.
    static func orderedTabs(_ available: [TrayTab], savedIDs: [String]) -> [TrayTab] {
        var seen = Set<TrayTab>()
        let saved = withHome(savedIDs).compactMap { id in available.first { $0.rawValue == id } }.filter { seen.insert($0).inserted }
        return saved + available.filter { !seen.contains($0) }
    }

    /// The order to save after a move. A tab that does not show now, such as one of an app that is updating, keeps its place
    /// behind the tab it followed.
    static func savedOrder(_ shown: [String], keeping old: [String]) -> [String] {
        var order = shown
        let old = withHome(old)
        for (index, id) in old.enumerated() where !order.contains(id) {
            let before = old[..<index].last { order.contains($0) }.flatMap(order.firstIndex)
            order.insert(id, at: before.map { $0 + 1 } ?? 0)
        }
        return order
    }

    static func visibleTransferJobs(
        _ jobs: [TransferJob],
        activeLimit: Int = 5,
        recentLimit: Int = 3
    ) -> [TransferJob] {
        let active = jobs
            .filter { $0.state.isActive }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(activeLimit)
        let recent = jobs
            .filter { $0.state.isTerminal }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
            .prefix(recentLimit)
        return Array(active) + Array(recent)
    }

    static func latestTransfersByRemote(_ jobs: [TransferJob]) -> [String: TransferJob] {
        var latest: [String: TransferJob] = [:]
        for job in jobs {
            for endpoint in [job.sourceFs, job.destinationFs] {
                guard let colon = endpoint.firstIndex(of: ":") else { continue }
                let name = String(endpoint[..<colon])
                let date = job.finishedAt ?? job.createdAt
                if let previous = latest[name], date < (previous.finishedAt ?? previous.createdAt) { continue }
                latest[name] = job
            }
        }
        return latest
    }

}
