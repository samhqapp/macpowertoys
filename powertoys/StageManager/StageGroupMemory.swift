import CoreGraphics
import Foundation

/// One window of a remembered group: enough to find it again after its app or MacPowerToys relaunches.
nonisolated struct StageGroupMember: Codable, Equatable, Sendable {
    var windowID: CGWindowID
    var bundleID: String
    var title: String
    /// Accessibility coordinates (top-left origin), where the window sat the last time the group was seen.
    var frame: CGRect
}

/// A set the user built from more than one app, kept on disk so the grouping and window spots survive relaunches.
nonisolated struct StageGroupRecord: Codable, Equatable, Sendable {
    var members: [StageGroupMember]
    var savedAt: Date
}

/// What a restore pass changed: sets that were joined back together and windows to move to their saved spots.
nonisolated struct StageGroupRestore: Equatable, Sendable {
    var mergedSetIDs: Set<UUID> = []
    var frames: [CGWindowID: CGRect] = [:]
}

nonisolated enum StageGroupMemory {
    static let maxRecords = 24
    static let maxAge: TimeInterval = 30 * 24 * 3600
    /// A saved spot is used only when most of it is on a connected display.
    static let minimumVisibleShare: CGFloat = 0.5
    static let frameTolerance: CGFloat = 2

    /// Pairs each record member with a live window: the same window first (MacPowerToys relaunched), then the
    /// same app and title, then the same app when it has only one window left to pair. Each window pairs once.
    static func match(_ record: StageGroupRecord, windows: [StageWindowInfo]) -> [Int: CGWindowID] {
        var result: [Int: CGWindowID] = [:]
        var used = Set<CGWindowID>()
        let pair = { (index: Int, windowID: CGWindowID) in
            result[index] = windowID
            used.insert(windowID)
        }
        for (index, member) in record.members.enumerated() {
            if let same = windows.first(where: { $0.windowID == member.windowID && $0.bundleID == member.bundleID }),
               !used.contains(same.windowID) {
                pair(index, same.windowID)
            }
        }
        for (index, member) in record.members.enumerated() where result[index] == nil && !member.title.isEmpty {
            if let titled = windows.first(where: {
                !used.contains($0.windowID) && $0.bundleID == member.bundleID && $0.title == member.title
            }) {
                pair(index, titled.windowID)
            }
        }
        for (index, member) in record.members.enumerated() where result[index] == nil {
            let openMembers = record.members.indices.filter {
                result[$0] == nil && record.members[$0].bundleID == member.bundleID
            }
            let openWindows = windows.filter { !used.contains($0.windowID) && $0.bundleID == member.bundleID }
            if openMembers.count == 1, openWindows.count == 1 {
                pair(index, openWindows[0].windowID)
            }
        }
        return result
    }

    /// Joins remembered groups back together on one display. Only groups with a window that just appeared are
    /// touched, so a group the user split while both apps stayed open is never forced back.
    static func restore(
        records: [StageGroupRecord],
        state: inout StageDisplayState,
        windows: [StageWindowInfo],
        newWindowIDs: Set<CGWindowID>,
        groupingMode: StageGroupingMode
    ) -> StageGroupRestore {
        var outcome = StageGroupRestore()
        for record in records.sorted(by: { $0.savedAt > $1.savedAt }) {
            let setWindowIDs = Set(state.sets.flatMap(\.windowIDs))
            let candidates = windows.filter { setWindowIDs.contains($0.windowID) }
            let matched = match(record, windows: candidates)
            let ordered = record.members.indices.compactMap { matched[$0] }
            let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.windowID, $0) })
            guard Set(ordered.compactMap { byID[$0]?.bundleID }).count >= 2,
                  ordered.contains(where: newWindowIDs.contains) else { continue }

            // A window that never closed (only MacPowerToys relaunched) stays where the user has it now.
            for (index, windowID) in matched where newWindowIDs.contains(windowID) && windowID != record.members[index].windowID {
                let saved = record.members[index].frame
                if let current = byID[windowID]?.frame, !current.isClose(to: saved, tolerance: frameTolerance) {
                    outcome.frames[windowID] = saved
                }
            }

            let setIndices = orderedUnique(ordered.compactMap { id in state.sets.firstIndex { $0.contains(windowID: id) } })
            guard setIndices.count >= 2 else { continue }
            let target = state.sets[setIndices[0]].id
            let wasActive = setIndices.contains { state.sets[$0].id == state.activeSetID }
            let joined = groupingMode == .oneAppAtATime
                ? orderedUnique(ordered + setIndices.flatMap { state.sets[$0].windowIDs })
                : ordered
            let latest = setIndices.map { state.sets[$0].lastActiveAt }.max() ?? Date()

            for index in state.sets.indices where state.sets[index].id != target {
                state.sets[index].windowIDs.removeAll { joined.contains($0) }
            }
            guard let targetIndex = state.sets.firstIndex(where: { $0.id == target }) else { continue }
            state.sets[targetIndex].windowIDs = orderedUnique(joined + state.sets[targetIndex].windowIDs)
            state.sets[targetIndex].bundleIDs = orderedUnique(state.sets[targetIndex].windowIDs.compactMap { byID[$0]?.bundleID })
            state.sets[targetIndex].lastActiveAt = latest
            if let lead = joined.first.flatMap({ byID[$0] }) {
                state.sets[targetIndex].primaryBundleID = lead.bundleID
                state.sets[targetIndex].primaryAppName = lead.appName
                state.sets[targetIndex].primaryTitle = lead.title.isEmpty ? lead.appName : lead.title
            }
            state.sets.removeAll { $0.windowIDs.isEmpty }
            for index in state.sets.indices where state.sets[index].id != target {
                state.sets[index].bundleIDs = orderedUnique(state.sets[index].windowIDs.compactMap { byID[$0]?.bundleID })
            }
            if wasActive { state.activeSetID = target }
            outcome.mergedSetIDs.insert(target)
        }
        return outcome
    }

    /// The records to keep after this pass. A live set of more than one app replaces any record it shares a window
    /// with; a record whose windows now sit in different sets was split by the user and goes. A record whose apps are
    /// closed waits, up to `maxAge`, for them to come back.
    static func updated(
        _ records: [StageGroupRecord],
        sets: [StageSet],
        windows: [StageWindowInfo],
        savedFrame: (StageWindowInfo) -> CGRect,
        now: Date = Date()
    ) -> [StageGroupRecord] {
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })
        let live: [StageGroupRecord] = sets.compactMap { set in
            let members = set.windowIDs.compactMap { byID[$0] }
            guard Set(members.map(\.bundleID)).count >= 2 else { return nil }
            return StageGroupRecord(
                members: members.map {
                    StageGroupMember(windowID: $0.windowID, bundleID: $0.bundleID, title: $0.title, frame: savedFrame($0))
                },
                savedAt: now
            )
        }
        let liveWindowIDs = Set(live.flatMap { $0.members.map(\.windowID) })
        let setWindowIDs = Set(sets.flatMap(\.windowIDs))
        let inSets = windows.filter { setWindowIDs.contains($0.windowID) }

        let kept = records.filter { record in
            guard now.timeIntervalSince(record.savedAt) < maxAge else { return false }
            let matched = Set(match(record, windows: inSets).values)
            guard matched.isDisjoint(with: liveWindowIDs) else { return false }
            let hitSets = Set(matched.compactMap { id in sets.first { $0.contains(windowID: id) }?.id })
            return hitSets.count < 2
        }
        return Array((live + kept).prefix(maxRecords))
    }

    /// Whether the records differ enough to write: membership or a spot changed, or a day passed.
    static func needsWrite(_ old: [StageGroupRecord], _ new: [StageGroupRecord]) -> Bool {
        guard old.count == new.count else { return true }
        return zip(old, new).contains { $0.members != $1.members || abs($0.savedAt.timeIntervalSince($1.savedAt)) > 24 * 3600 }
    }

    /// A saved spot to move a window back to, or nil when most of it is off every connected display.
    static func usableFrame(_ frame: CGRect, displayFrames: [CGRect]) -> CGRect? {
        let area = frame.width * frame.height
        guard area > 0 else { return nil }
        let visible = displayFrames.reduce(CGFloat(0)) { total, display in
            let overlap = display.intersection(frame)
            return total + (overlap.isNull ? 0 : overlap.width * overlap.height)
        }
        return visible / area >= minimumVisibleShare ? frame : nil
    }

    private static func orderedUnique<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        return items.filter { seen.insert($0).inserted }
    }
}

nonisolated extension StageWindowInfo {
    func moved(to newFrame: CGRect, on newDisplayID: StageDisplayID? = nil) -> StageWindowInfo {
        StageWindowInfo(windowID: windowID, pid: pid, bundleID: bundleID, appName: appName, title: title, frame: newFrame,
                        displayID: newDisplayID ?? displayID, isMinimized: isMinimized, isStandard: isStandard,
                        isFullScreen: isFullScreen)
    }
}

nonisolated extension CGRect {
    func isClose(to other: CGRect, tolerance: CGFloat) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

/// The remembered groups on disk, next to the parking journal. Reads and writes stay off the main thread.
nonisolated enum StageGroupStore {
    static var url: URL { AppDataLocation.directory.appendingPathComponent("stage-manager-groups.json") }

    @concurrent
    static func load() async -> [StageGroupRecord] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([StageGroupRecord].self, from: data) else { return [] }
        return records
    }

    @concurrent
    static func save(_ records: [StageGroupRecord]) async {
        guard !DemoMode.blocks("stage-manager.groups") else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: url, options: .atomic)
        } catch {
            await LogManager.shared.warning("Failed to save Window Control groups: \(error.localizedDescription)",
                                            source: "Window Control")
        }
    }
}
