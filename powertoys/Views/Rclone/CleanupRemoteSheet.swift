//
//  CleanupRemoteSheet.swift
//  powertoys
//

import SwiftUI
import SamUI

extension Notification.Name {
    static let remoteCleanupCompleted = Notification.Name("remoteCleanupCompleted")
}

struct CleanupRemoteSheet: View {
    let remote: RcloneRemote
    let startPath: String

    @Environment(RcloneJobManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .scanning
    @State private var groups: [CleanupGroup] = []
    @State private var allMatches: [RemoteEntry] = []
    @State private var fileCounts: [String: Int] = [:]
    @State private var checked: Set<String> = []
    @State private var checkedBytes: Int64 = 0
    @State private var truncatedFrom: Int?
    @State private var isConfirmingDeletion = false
    @State private var scanTask: Task<Void, Never>?

    private static let displayCap = 5000

    private enum Phase: Hashable {
        case scanning
        case empty
        case review
        case deleting(Int)
        case done(deleted: Int, failed: Int)
        case failure(String)
    }

    private var scope: String {
        startPath.isEmpty ? remote.pathPrefix : "\(remote.pathPrefix)\(startPath)"
    }

    private var canClose: Bool {
        if case .deleting = phase { return false }
        return true
    }

    var body: some View {
        SamLinearSheet("Clean Up by Ignore Rules", width: .medium, close: close) {
            Text(scope)
                .font(.system(size: SamLinearMetrics.control, design: .monospaced))
                .foregroundStyle(SamLinearColor.secondary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(scope)
            content
                .frame(minHeight: SamLinearSpace.page * 15)
            if phase == .review {
                Button(checked.count == 1 ? "Delete 1 Item" : "Delete \(checked.count) Items", role: .destructive) {
                    isConfirmingDeletion = true
                }
                .buttonStyle(SamLinearButtonStyle(.destructive))
                .keyboardShortcut(.defaultAction)
                .disabled(checked.isEmpty)
            }
        } footer: {
            if phase == .review {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(SamLinearButtonStyle(.push))
            }
        }
        .confirmationDialog("Delete \(checked.count) selected items?", isPresented: $isConfirmingDeletion) {
            Button("Delete Selected Items", role: .destructive, action: deleteSelected)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionMessage)
        }
        .onAppear(perform: startScan)
        .onDisappear { scanTask?.cancel() }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .scanning:
            stateContainer {
                ProgressView()
                    .controlSize(.small)
                Text("Scanning \(scope) for matches…")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
            }
        case .empty:
            stateContainer {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: SamLinearEditorialMetrics.title, weight: .semibold))
                    .foregroundStyle(SamLinearColor.success)
                Text("Nothing matches your ignore rules.")
                    .linearText(color: SamLinearColor.secondary)
            }
        case .review:
            reviewList
        case .deleting(let count):
            stateContainer {
                ProgressView()
                    .controlSize(.small)
                Text("Deleting \(count) items…")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                    .monospacedDigit()
            }
        case .done(let deleted, let failed):
            doneSummary(deleted: deleted, failed: failed)
        case .failure(let message):
            stateContainer {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: SamLinearEditorialMetrics.title, weight: .semibold))
                    .foregroundStyle(SamLinearColor.secondary)
                Text(message)
                    .linearText(color: SamLinearColor.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                Button("Retry", action: startScan)
                    .buttonStyle(SamLinearButtonStyle(.soft))
            }
        }
    }

    private func stateContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 12) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func doneSummary(deleted: Int, failed: Int) -> some View {
        stateContainer {
            Image(systemName: failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: SamLinearEditorialMetrics.title, weight: .semibold))
                .foregroundStyle(failed > 0 ? SamLinearColor.warning : SamLinearColor.success)
            HStack(spacing: 4) {
                Text(deleted == 1 ? "Deleted 1 item" : "Deleted \(deleted) items")
                    .linearText()
                    .monospacedDigit()
                if failed > 0 {
                    Text("· \(failed) failed")
                        .linearText(color: SamLinearColor.destructiveText)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: Review List

    private var reviewList: some View {
        VStack(spacing: 0) {
            selectionHeader
            QuietDivider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if let truncatedFrom {
                        truncationNote(total: truncatedFrom)
                    }
                    ForEach(groups) { group in
                        groupRow(group)
                        ForEach(group.items) { entry in
                            entryRow(entry)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
            .thinScrollIndicators()
        }
    }

    private var selectionHeader: some View {
        HStack(spacing: 8) {
            CheckboxButton(state: selectAllState, action: toggleAll).accessibilityLabel("Select all matches")
            Text("Select all")
                .linearText()
            Spacer()
            Text("\(checked.count) selected · \(RcloneFormat.bytes(checkedBytes))")
                .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func truncationNote(total: Int) -> some View {
        Text("Showing the first \(Self.displayCap) of \(total) matches. Run the cleanup again to catch the rest.")
            .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
            .padding(.horizontal, 24)
            .padding(.bottom, 6)
    }

    private func groupRow(_ group: CleanupGroup) -> some View {
        HStack(spacing: 8) {
            CheckboxButton(state: groupState(group)) { toggleGroup(group) }.accessibilityLabel("Select \(group.title)")
            Image(systemName: "folder")
                .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                .frame(width: 16)
            Text(group.title)
                .linearText(weight: .semibold)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text("\(group.items.count)")
                .linearText(SamLinearMetrics.control, color: SamLinearColor.muted)
                .monospacedDigit()
        }
        // The row runs from edge to edge of the sheet, and its hover with it.
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .linearGroupRowHover()
    }

    private func entryRow(_ entry: RemoteEntry) -> some View {
        HStack(spacing: 8) {
            CheckboxButton(state: checked.contains(entry.path) ? .on : .off) { toggle(entry) }.accessibilityLabel("Select \(entry.name)")
            Image(systemName: entry.icon)
                .linearText(color: entry.isDir ? SamLinearColor.accent : SamLinearColor.secondary)
                .frame(width: 16)
            Text(entry.name)
                .linearText()
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(entry.isDir ? "folder + contents" : RcloneFormat.bytes(entry.size))
                .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                .monospacedDigit()
        }
        .padding(.leading, 40)
        .padding(.trailing, 24)
        .padding(.vertical, 3)
        .linearGroupRowHover()
    }

    private func close() {
        guard canClose else { return }
        scanTask?.cancel()
        dismiss()
    }

    // MARK: Selection

    private var selectAllState: CleanupCheckState {
        if checked.isEmpty { return .off }
        return checked.count == allMatches.count ? .on : .mixed
    }

    private func groupState(_ group: CleanupGroup) -> CleanupCheckState {
        let count = group.items.count { checked.contains($0.path) }
        if count == 0 { return .off }
        return count == group.items.count ? .on : .mixed
    }

    private func toggleAll() {
        if selectAllState == .on {
            checked.removeAll()
        } else {
            checked = Set(allMatches.map(\.path))
        }
        refreshCheckedBytes()
    }

    private func toggleGroup(_ group: CleanupGroup) {
        let paths = group.items.map(\.path)
        if groupState(group) == .on {
            checked.subtract(paths)
        } else {
            checked.formUnion(paths)
        }
        refreshCheckedBytes()
    }

    private func toggle(_ entry: RemoteEntry) {
        if checked.contains(entry.path) {
            checked.remove(entry.path)
        } else {
            checked.insert(entry.path)
        }
        refreshCheckedBytes()
    }

    private func refreshCheckedBytes() {
        checkedBytes = allMatches.reduce(0) {
            $0 + (!$1.isDir && checked.contains($1.path) ? $1.size : 0)
        }
    }

    // MARK: Actions

    private func startScan() {
        scanTask?.cancel()
        phase = .scanning
        truncatedFrom = nil
        groups = []
        allMatches = []
        checked = []
        checkedBytes = 0
        scanTask = Task {
            do {
                let entries = try await manager.listDirectory(fs: remote.pathPrefix, path: startPath, recurse: true)
                guard !Task.isCancelled else { return }
                let patterns = manager.settings.ignorePatterns, limit = Self.displayCap
                let scan = await Task.detached(priority: .userInitiated) {
                    CleanupScan(entries: entries, patterns: patterns, limit: limit)
                }.value
                guard !Task.isCancelled else { return }
                if scan.total > limit { truncatedFrom = scan.total }
                if scan.matches.isEmpty {
                    phase = .empty
                } else {
                    groups = scan.groups
                    allMatches = scan.matches
                    fileCounts = scan.fileCounts
                    checked = scan.preselected
                    refreshCheckedBytes()
                    phase = .review
                }
            } catch is CancellationError {
            } catch {
                phase = .failure((error as? LocalizedError)?.errorDescription ?? "Could not scan \(scope).")
            }
        }
    }

    private func deleteSelected() {
        let selection = allMatches.filter { checked.contains($0.path) }
        guard !selection.isEmpty else { return }
        phase = .deleting(selection.count)
        Task {
            let result = await manager.deleteRemoteEntries(remote: remote, entries: selection)
            phase = .done(deleted: result.deleted, failed: result.failed)
            NotificationCenter.default.post(name: .remoteCleanupCompleted, object: remote.name)
        }
    }

    private var deletionMessage: String {
        let folders = allMatches.filter { $0.isDir && checked.contains($0.path) }
        return CleanupScan.deletionMessage(scope: scope, folders: folders.map(\.path), fileCounts: fileCounts)
    }
}

// MARK: - Match Processing

nonisolated struct CleanupGroup: Identifiable, Sendable {
    let id: String
    let title: String
    let items: [RemoteEntry]
}

/// What Clean Up offers to delete. A large remote takes seconds to match, so build it off the main actor.
nonisolated struct CleanupScan: Sendable {
    let groups: [CleanupGroup]
    let matches: [RemoteEntry]
    /// The number of files in each matched folder.
    let fileCounts: [String: Int]
    /// Matches before the limit.
    let total: Int

    /// A folder goes with everything in it, so only the user selects one.
    var preselected: Set<String> { Set(matches.lazy.filter { !$0.isDir }.map(\.path)) }

    init(entries: [RemoteEntry], patterns: [String], limit: Int) {
        // A rule that starts with "/" is about the root of a transfer, not of this remote.
        let patterns = patterns.filter { !$0.hasPrefix("/") }
        let found = entries.filter {
            IgnoreMatcher.matches(path: $0.path, name: $0.name, isDir: $0.isDir, patterns: patterns)
        }
        let folders = Set(found.lazy.filter(\.isDir).map(\.path))
        let topMost = found.filter { Self.outermostFolder(of: $0.path, in: folders) == nil }.sorted { $0.path < $1.path }
        var counts: [String: Int] = [:]
        for entry in entries where !entry.isDir {
            if let folder = Self.outermostFolder(of: entry.path, in: folders) { counts[folder, default: 0] += 1 }
        }
        total = topMost.count
        matches = Array(topMost.prefix(limit))
        groups = Self.groupByParent(matches)
        fileCounts = counts
    }

    static func deletionMessage(scope: String, folders: [String], fileCounts: [String: Int], shown: Int = 5) -> String {
        func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count.formatted()) files" }
        var lines = ["This permanently deletes the selected items from \(scope)."]
        lines += folders.prefix(shown).map { "\($0): \(files(fileCounts[$0] ?? 0))" }
        let rest = folders.dropFirst(shown)
        if !rest.isEmpty {
            let count = rest.reduce(0) { $0 + (fileCounts[$1] ?? 0) }
            lines.append("\(rest.count) more \(rest.count == 1 ? "folder" : "folders"): \(files(count))")
        }
        return lines.joined(separator: "\n")
    }

    /// The highest of `folders` that holds `path`.
    private static func outermostFolder(of path: String, in folders: Set<String>) -> String? {
        guard !folders.isEmpty else { return nil }
        var start = path.startIndex
        while let slash = path[start...].firstIndex(of: "/") {
            let parent = String(path[..<slash])
            if folders.contains(parent) { return parent }
            start = path.index(after: slash)
        }
        return nil
    }

    private static func groupByParent(_ matches: [RemoteEntry]) -> [CleanupGroup] {
        var buckets: [String: [RemoteEntry]] = [:]
        for entry in matches {
            let parent = entry.path.contains("/")
                ? entry.path.split(separator: "/").dropLast().joined(separator: "/")
                : ""
            buckets[parent, default: []].append(entry)
        }
        return buckets
            .sorted { $0.key < $1.key }
            .map { key, items in
                CleanupGroup(
                    id: key,
                    title: key.isEmpty ? "Top level" : key,
                    items: items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                )
            }
    }
}

// MARK: - Checkbox

private enum CleanupCheckState {
    case on, off, mixed

    var icon: String {
        switch self {
        case .on: return "checkmark.square.fill"
        case .off: return "square"
        case .mixed: return "minus.square.fill"
        }
    }
}

private struct CheckboxButton: View {
    let state: CleanupCheckState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: state.icon)
                .linearText(color: state == .off ? SamLinearColor.secondary : SamLinearColor.accent)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(SamLinearButtonStyle())
        .accessibilityValue(state == .on ? "Selected" : state == .mixed ? "Partly selected" : "Not selected")
    }
}
