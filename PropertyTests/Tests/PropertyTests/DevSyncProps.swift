import Foundation
@testable import MPTLogic
import XCTest

/// Async twin of `forAll` for the scheduler actor; same seeds, fewer runs.
private func forAllAsync(_ name: String, runs: Int = Gen.runs / 4, file: StaticString = #filePath, line: UInt = #line,
                         _ body: (inout Gen) async -> String?) async {
    for run in 0..<runs {
        let runSeed = Gen.seed &+ UInt64(run) &* 0x1_0000_0001
        var gen = Gen(seed: runSeed)
        if let failure = await body(&gen) {
            XCTFail("\(name) broke on \(failure) (seed \(runSeed), run \(run))", file: file, line: line)
            return
        }
    }
}

final class DevSyncSchedulerProps: XCTestCase {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let timing = DevSyncConfiguration.Timing(
        fseventsLatencySeconds: 0, quietPeriodSeconds: 1, minimumProjectIntervalSeconds: 0,
        continuousCheckpointSeconds: 0, largeFileQuietSeconds: 0, fullReconcileSeconds: 0
    )

    /// Drives the engine's turn loop (processNextDue) with a fake planner: every project that was due at the start
    /// must get its turn within one turn per project, whatever mix of unplannable projects sits in front.
    private func everyDueProjectGetsATurn(_ g: inout Gen, requeues: (DevProject?, Bool) -> Bool) async -> String? {
        let scheduler = DevDirtyScheduler(timing: Self.timing, performance: DevSyncConfiguration.Performance(), now: { Self.start })
        let pairID = UUID()
        let projects = (0..<g.int(2...6)).map { index in
            DevProject(pairID: pairID, relativePath: "p\(index)",
                       residency: g.pick(DevProjectResidency.allCases), kind: .nonGit, explicitlyExcluded: g.int(0...4) == 0)
        }
        let rootsAvailable = g.int(0...3) > 0
        let plannable = Set(projects.filter { !$0.explicitlyExcluded && $0.residency != .externalResident && rootsAvailable }.map(\.id))
        for (index, project) in projects.enumerated() {
            await scheduler.noteEvents(side: g.bool() ? .internal : .external, relativePaths: ["\(project.relativePath)/f"],
                                       projectResolver: { _ in project.id }, at: Self.start.addingTimeInterval(Double(index - 60)))
        }
        let initiallyDue = Set(await scheduler.due(at: Self.start).map(\.projectID))
        var served: Set<UUID> = []
        for _ in 0..<projects.count {
            guard let next = await scheduler.due(at: Self.start).first,
                  let generation = await scheduler.begin(projectID: next.projectID) else { break }
            served.insert(generation.projectID)
            let project = projects.first { $0.id == generation.projectID }
            if plannable.contains(generation.projectID) || !requeues(project, rootsAvailable) {
                await scheduler.complete(projectID: generation.projectID, at: Self.start)
            } else {
                await scheduler.requeue(generation)
            }
        }
        let starved = initiallyDue.subtracting(served)
        return starved.isEmpty ? nil : "\(starved.count) of \(initiallyDue.count) due projects never ran; residencies \(projects.map(\.residency.rawValue))"
    }

    /// Locks dcabf66b: an unplannable external-resident generation with the earliest event was requeued every turn and won
    /// every turn, so no other project ever ran again.
    func testDueProjectIsNeverStarved() async {
        await forAllAsync("due project starved") { g in
            await everyDueProjectGetsATurn(&g, requeues: DevSyncRules.requeuesUnplanned)
        }
    }

    /// Hidden rule: whatever paths arrive, a pending generation holds only safe, non-system relative paths (or none, as a full scan).
    func testPendingPathsAreSafe() async {
        let pieces = ["a", "b", "..", ".", "", "/", "~", "é", ".cloudsync-system", ".cloudsync-partial", "x y"]
        await forAllAsync("pending path unsafe") { g in
            let scheduler = DevDirtyScheduler(timing: Self.timing, performance: DevSyncConfiguration.Performance(), now: { Self.start })
            let project = UUID()
            let paths = (0..<g.int(1...6)).map { _ in (0..<g.int(1...4)).map { _ in g.pick(pieces) }.joined(separator: g.bool() ? "/" : "") }
            let owner: UUID? = g.bool() ? project : nil
            await scheduler.noteEvents(side: .internal, relativePaths: paths, projectResolver: { _ in owner }, at: Self.start)
            for generation in await scheduler.due(at: Self.start.addingTimeInterval(5)) {
                for path in generation.paths ?? [] where !DevRelativePath.isSafe(path) || DevRelativePath.isCloudSyncSystemPath(path) {
                    return "kept \(path.debugDescription) from \(paths)"
                }
            }
            return nil
        }
    }
}

final class DevSyncSpaceProps: XCTestCase {
    /// Locks 56747066: external volumes report 0 for important-usage capacity; a known plain capacity must never read as a full disk.
    func testZeroImportantCapacityFallsBack() {
        forAll("capacity read as full") { g in
            let important: Int64? = g.pick([nil, 0, Int64(g.int(1...Int(Int32.max)))])
            let plain: Int? = g.bool() ? nil : g.int(0...Int(Int32.max))
            let read = DevSyncRules.availableCapacity(important: important, plain: plain)
            if let important, important > 0 { return read == important ? nil : "important \(important) read as \(read)" }
            return read == Int64(plain ?? 0) ? nil : "important \(String(describing: important)) plain \(String(describing: plain)) read as \(read)"
        }
    }

    /// Hidden rule (56747066 preflight): the free-space check never passes when the plan needs more than every known
    /// capacity minus the reserve, even when the byte sums overflow; and the setup preview warns exactly when the run refuses.
    func testFreeSpaceNeverPassesWhenShort() {
        forAll("free space passed while short") { g in
            let big = [Int64.max, Int64.max / 2 + 1, 0, -1]
            let amounts = (0..<g.int(0...5)).map { _ in g.bool() ? g.pick(big) : Int64(g.int(-10...1_000)) }
            let measured: Int64? = g.pick([nil, 0, Int64(g.int(1...2_000))])
            let probed: Int64? = g.pick([nil, 0, Int64(g.int(1...2_000))])
            let reserve = Int64(g.int(-50...500))
            let required = DevSyncRules.requiredBytes(amounts)
            let usable = DevSyncRules.usableBytes(measured: measured, probed: probed, reserve: reserve)
            let trueNeed = amounts.reduce(Decimal(0)) { $0 + Decimal(max(0, $1)) }
            let known = [measured, probed].compactMap { $0 }.filter { $0 > 0 }
            let passes = required <= usable
            if passes, trueNeed > 0, known.isEmpty { return "passed \(trueNeed) bytes with no known capacity" }
            if passes, trueNeed > 0, let tightest = known.min(), trueNeed + Decimal(max(0, reserve)) > Decimal(tightest) {
                return "passed \(trueNeed) + reserve \(reserve) on \(tightest) free"
            }
            if known.count == 1, let only = known.first {
                let previewWarns = required > DevSyncRules.usableBytes(measured: only, probed: nil, reserve: reserve)
                if previewWarns == passes { return "preview warns \(previewWarns) but run passes \(passes)" }
            }
            return nil
        }
    }
}

final class DevSyncDriftProps: XCTestCase {
    private func volume(_ resolution: Int64) -> DevVolumeCapabilities {
        DevVolumeCapabilities(
            volumeIdentifier: "v", volumeName: "v", mountPath: "/", fileSystemType: "apfs", isReadOnly: false, isRemovable: false,
            isLocal: true, isEncrypted: nil, availableCapacity: 0, totalCapacity: 0, isCaseSensitive: false, isCasePreserving: true,
            supportsSymbolicLinks: true, supportsHardLinks: true, supportsUnixPermissions: true, supportsExtendedAttributes: true,
            supportsCreationTimes: true, supportsPersistentIdentifiers: true, timestampResolutionNanoseconds: resolution,
            maximumPathComponentLength: 255, probedAt: .distantPast, fidelity: .full, fidelityNotes: []
        )
    }

    private func rsync(_ protocolVersion: Int?) -> DevRsyncCapabilities {
        DevRsyncCapabilities(
            executablePath: "/usr/bin/rsync", versionText: "", protocolVersion: protocolVersion, isOpenrsync: true,
            supportedLongOptions: [], supportsFilesFrom: true, supportsFrom0: true, supportsPartialDir: true, supportsBackupDir: true,
            supportsItemizeChanges: true, supportsExecutability: true, supportsPerms: true, supportsXattrs: true, supportsACLs: true,
            supportsHardLinks: true, supportsCrtimes: true, supportsOmitDirTimes: true, supportsModifyWindow: true,
            supportsDoubleDash: true, selfTestPassed: true, selfTestNotes: [], fingerprint: "", probedAt: .distantPast
        )
    }

    /// Locks 56747066: openrsync (protocol below 30) writes whole-second mtimes, so a just-copied file must still match
    /// its source under the pair tolerance; before the fix every first run showed false drift.
    func testWholeSecondCopyIsNotDrift() {
        forAll("copy read as drift") { g in
            let resolutions: [Int64] = [1, 1_000, 1_000_000, 1_000_000_000, 2_000_000_000]
            let capabilities = DevPairCapabilities(
                internalVolume: g.bool() ? volume(g.pick(resolutions)) : nil,
                externalVolume: g.bool() ? volume(g.pick(resolutions)) : nil,
                rsync: rsync(g.int(27...29))
            )
            let tolerance = capabilities.timestampToleranceNanoseconds
            let source = Int64(g.int(0...4_000_000_000)) * 1_000_000_000 + Int64(g.int(0...999_999_999))
            let copied = source / 1_000_000_000 * 1_000_000_000
            let size = UInt64(g.int(0...1_000_000))
            let original = DevFileSignature(kind: .file, size: size, modificationTimeNanoseconds: source)
            let copy = DevFileSignature(kind: .file, size: size, modificationTimeNanoseconds: copied)
            guard tolerance >= capabilities.internalVolume?.timestampResolutionNanoseconds ?? 0,
                  tolerance >= capabilities.externalVolume?.timestampResolutionNanoseconds ?? 0 else { return "tolerance \(tolerance) below a volume" }
            return original.quickMatches(copy, toleranceNanoseconds: tolerance, compareMode: true) ? nil : "tolerance \(tolerance) flags \(source) vs \(copied)"
        }
    }

    /// Hidden rule: comparing two signatures never traps and stays symmetric, whatever the stored mtimes are. A far-future or
    /// far-past mtime (`touch -t 300001010000`) used to overflow `abs(mine - theirs)` and crash the scan.
    func testSignatureCompareNeverTraps() {
        forAll("signature compare") { g in
            let edges: [Int64] = [.min, .min + 1, -1, 0, 1, .max - 1, .max]
            let pick = { (g: inout Gen) -> Int64 in g.bool() ? g.pick(edges) : Int64(g.int(-1_000_000...1_000_000)) }
            let left = DevFileSignature(kind: .file, size: 1, modificationTimeNanoseconds: pick(&g))
            let right = DevFileSignature(kind: .file, size: 1, modificationTimeNanoseconds: pick(&g))
            let tolerance = pick(&g)
            let there = left.quickMatches(right, toleranceNanoseconds: tolerance, compareMode: false)
            let back = right.quickMatches(left, toleranceNanoseconds: tolerance, compareMode: false)
            guard there == back else { return "not symmetric for \(left.modificationTimeNanoseconds!) vs \(right.modificationTimeNanoseconds!)" }
            let exact = Decimal(left.modificationTimeNanoseconds!) - Decimal(right.modificationTimeNanoseconds!)
            let expected = tolerance >= 0 && (exact < 0 ? -exact : exact) <= Decimal(tolerance)
            return there == expected ? nil : "matched \(there), expected \(expected)"
        }
    }

    /// Hidden rule: a file time converts to nanoseconds without trapping, keeps order, and is exact inside the Int64 range.
    func testFileTimeConvertsWithoutTrap() {
        forAll("file time") { g in
            let seconds = g.bool() ? g.pick([Int.min, -9_300_000_000, -1, 0, 1, 9_300_000_000, 32_503_680_000, Int.max]) : g.int(-5_000_000_000...5_000_000_000)
            let nanos = g.int(0...999_999_999)
            let value = DevSyncRules.nanoseconds(timespec(tv_sec: seconds, tv_nsec: nanos))
            let later = DevSyncRules.nanoseconds(timespec(tv_sec: seconds == .max ? seconds : seconds + 1, tv_nsec: nanos))
            guard later >= value else { return "order broke at \(seconds)" }
            let exact = Decimal(seconds) * 1_000_000_000 + Decimal(nanos)
            if exact <= Decimal(Int64.max), exact >= Decimal(Int64.min), Decimal(value) != exact { return "\(seconds).\(nanos) read as \(value)" }
            return nil
        }
    }
}

final class DevSyncPathProps: XCTestCase {
    /// Hidden rule (validate before every write, 1964e5a7 rejects unsafe mutations): any relative path the runner accepts
    /// resolves strictly below the destination root, never onto the root or outside it.
    /// Counterexample found here: "." passed isSafe and resolved onto the project root itself.
    func testSafePathStaysBelowRoot() {
        XCTAssertFalse(DevRelativePath.isSafe("."))
        XCTAssertFalse(DevRelativePath.isSafe("a/./b"))
        let pieces = ["a", "b", "..", ".", "", "~", "é", "...", "x y", "\u{0}"]
        let root = URL(fileURLWithPath: "/Volumes/Dev/project", isDirectory: true)
        forAll("safe path escapes root") { g in
            let path = (0..<g.int(1...4)).map { _ in g.pick(pieces) }.joined(separator: "/")
            let candidate = g.bool() ? "/" + path : path
            guard DevRelativePath.isSafe(candidate) else { return nil }
            let resolved = root.appendingPathComponent(candidate).standardizedFileURL.path
            return resolved.hasPrefix(root.path + "/") ? nil : "\(candidate.debugDescription) resolves to \(resolved)"
        }
    }
}
