import SamUI
import SwiftUI

extension AppRemovalPlan: Identifiable {
    var id: String { app.id }
}

extension AppRemover {
    /// Reads what belongs to the app off the main thread.
    static func plan(for app: InstalledApp) async -> AppRemovalPlan {
        await MarketplaceInventory.shared.load()
        let others = MarketplaceInventory.shared.apps, store = MarketplaceManager.shared.store.root
        return await Task.detached(priority: .userInitiated) { AppRemovalPlan.make(for: app, others: others, store: store) }.value
    }
}

/// The app that the trash on its own page asked to remove. `HomeView` shows the sheet: it stays when that page goes.
@Observable
@MainActor
final class AppRemovalRequest {
    static let shared = AppRemovalRequest()
    var plan: AppRemovalPlan?
}

extension View {
    /// The one Remove sheet, for Marketplace and for the trash on an app's own page. It must hang on a view that outlives
    /// the app's row, or its last message would go with the row.
    func appRemovalSheet(_ plan: Binding<AppRemovalPlan?>) -> some View {
        sheet(item: plan, onDismiss: {
            Task {
                await SeparateApps.shared.scan()
                await MarketplaceInventory.shared.refresh()
            }
        }) { AppRemovalSheet(plan: $0) }
    }
}

/// Says what goes and what stays before anything happens.
struct AppRemovalSheet: View {
    let plan: AppRemovalPlan
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false
    @State private var failure: String?
    /// What was still here after the removal. Nil before it.
    @State private var left: [String]?
    @State private var showsFiles = false
    @State private var showsJobs = false

    private var name: String { plan.app.name }
    private var parts: [InstalledApp] { MarketplaceInventory.shared.apps.filter { $0.partOf == plan.app.id } }

    var body: some View {
        SamLinearSheet(left == nil ? "Remove \(name)" : "\(name) is removed", width: .medium) {
            VStack(alignment: .leading, spacing: SamLinearMetrics.sectionGap) {
                if let failure { SamBanner(failure, tone: .error).textSelection(.enabled) }
                if let left {
                    section("Still on this Mac", left.map { Line($0) })
                } else {
                    section("Goes to the Trash", trashed)
                    if !deleted.isEmpty { section("Deleted at once", deleted) }
                    if !broken.isEmpty { section("Stops working", broken) }
                    section("Stays on this Mac", stays)
                    VStack(alignment: .leading, spacing: 6) {
                        if !plan.brokenJobs.isEmpty {
                            list("Jobs that stop", systemImage: "clock", plan.brokenJobs, isExpanded: $showsJobs)
                        }
                        if !plan.data.isEmpty { list("Files that go", systemImage: "doc", files, isExpanded: $showsFiles) }
                    }
                }
            }
        } footer: {
            if left == nil {
                Button("Cancel") { dismiss() }.buttonStyle(SamLinearButtonStyle(.push)).keyboardShortcut(.cancelAction).disabled(isBusy)
                Button(isBusy ? "Removing…" : "Remove", action: remove).buttonStyle(SamLinearButtonStyle(.filled)).disabled(isBusy)
                    .accessibilityIdentifier("marketplace.remove.confirm")
            } else {
                Button("Done") { dismiss() }.buttonStyle(SamLinearButtonStyle(.filled)).keyboardShortcut(.defaultAction)
            }
        }
        .focusEffectDisabled()
        .interactiveDismissDisabled(isBusy)
    }

    // MARK: Lines

    private struct Line: Hashable {
        let title: String
        var detail: String?
        var size: Int64?
        init(_ title: String, _ detail: String? = nil, size: Int64? = nil) { self.title = title; self.detail = detail; self.size = size }
    }

    private var trashed: [Line] {
        var lines = [Line("The \(name) app", parts.isEmpty ? nil : "With " + parts.map(\.name).formatted(), size: plan.appBytes)]
        if !plan.data.isEmpty { lines.append(Line("Its settings, saved data, caches and logs", size: plan.dataBytes)) }
        if !plan.jobs.isEmpty { lines.append(Line("Its background jobs", plan.jobs.keys.sorted().formatted())) }
        return lines
    }

    private var deleted: [Line] {
        var lines: [Line] = []
        if SeparateApps.shared.tool(plan.app.id)?.page?.opensAtLogin == true { lines.append(Line("Its login item")) }
        if plan.helper == .goes { lines.append(Line("Its helper tool", SeparateAppLeftovers.helperPath)) }
        if !plan.systemExtensions.isEmpty {
            lines.append(Line("Its system extension", plan.systemExtensions.formatted() + ". macOS can keep it until the Mac restarts."))
        }
        return lines
    }

    private var stays: [Line] {
        var lines = [Line("Your documents", "Every file you saved or exported with \(name).")]
        switch plan.helper {
        case .usedBy(let other): lines.append(Line("The helper tool", "\(other) uses it too."))
        case .needsAdministrator:
            lines.append(Line("The helper tool", "This version cannot delete itself. An administrator can delete \(SeparateAppLeftovers.helperPath)."))
        case .none, .goes: break
        }
        lines.append(Line("Settings of macOS and other apps", "What \(name) changed there stays changed. To undo it, use \(name) before you remove it."))
        lines.append(Line("Its rows in Privacy & Security", "You can remove them in System Settings."))
        return lines
    }

    private var broken: [Line] {
        var lines = MarketplaceInventory.shared.addOns(of: plan.app).map { Line($0.name, "An add-on of \(name). It stays on this Mac until you remove it too.") }
        let count = plan.brokenJobs.count
        if count > 0 {
            lines.append(Line(count == 1 ? "1 background job that runs through \(name)" : "\(count) background jobs that run through \(name)",
                              "The job files stay on this Mac."))
        }
        return lines
    }

    private func section(_ title: String, _ lines: [Line]) -> some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            SamLinearSectionCaption(title)
            SamCard {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.title).linearText().fixedSize(horizontal: false, vertical: true)
                            if let detail = line.detail {
                                Text(detail).linearText(SamLinearMetrics.caption, color: SamLinearColor.muted)
                                    .lineLimit(3).help(detail)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if let size = line.size { Text(size.formatted(.byteCount(style: .file))).linearText(color: SamLinearColor.secondary) }
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, SamMetrics.compactCardPadding).padding(.vertical, 8)
                    .overlay(alignment: .bottom) { if line != lines.last { SamLinearColor.lineSoft.frame(height: 1) } }
                }
            }
        }
    }

    private var files: [String] {
        (plan.data + plan.jobs.values.sorted { $0.path < $1.path }).map { ($0.path as NSString).abbreviatingWithTildeInPath }
    }

    private func list(_ title: String, systemImage: String, _ items: [String], isExpanded: Binding<Bool>) -> some View {
        SamLinearSlimDisclosure(title, systemImage: systemImage, isExpanded: isExpanded) {
            Text(items.joined(separator: "\n")).samText(.mono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func remove() {
        guard !isBusy else { return }
        isBusy = true
        failure = nil
        Task {
            defer { isBusy = false }
            do {
                let left = try await AppRemover.remove(plan)
                if left.isEmpty { dismiss() } else { self.left = left }
            } catch { failure = MarketplaceSettingsView.describe(error) }
        }
    }
}
