import Foundation
import XCTest
@testable import MPTLogic

private let folderNames = ["Backup", "My Drive", "a:b", "Photos 2026", "x", "Ünïcødé", "space end "]

private func pathPart(_ g: inout Gen) -> String {
    (0..<g.int(1...3)).map { _ in g.pick(folderNames) }.joined(separator: "/")
}

/// A Cloud Sync job in the middle of a run: a resume baseline, this attempt's plan, and rclone's live stats,
/// which may be empty (rclone has not answered yet) or replanned smaller than the plan.
private func midRunJob(_ g: inout Gen, state: TransferState = .running) -> TransferJob {
    let job = TransferJob(operation: g.pick(RcloneOperation.allCases), kind: g.bool() ? .directory : .file,
                          sourceFs: "/Volumes/" + pathPart(&g), destinationFs: "remote:" + pathPart(&g),
                          sourceDisplay: "src", destinationDisplay: "dst", excludePatterns: [], maxRetries: 3)
    job.state = state
    job.resumeBaselineBytes = Int64(g.int(0...1_000_000))
    job.resumeBaselineFiles = g.int(0...3_000)
    let planBytes = Int64(g.int(0...1_000_000))
    let planFiles = g.int(0...1_000)
    if g.bool() {
        job.attemptPlannedBytes = planBytes
        job.attemptPlannedFiles = planFiles
        job.expectedBytes = job.resumeBaselineBytes + planBytes
        job.expectedFiles = job.resumeBaselineFiles + planFiles
    } else if job.resumeBaselineBytes > 0 || job.resumeBaselineFiles > 0 {
        // A baseline only exists after a commit, and every commit captures the expected totals first.
        job.expectedBytes = job.resumeBaselineBytes + planBytes
        job.expectedFiles = job.resumeBaselineFiles + planFiles
    }
    if g.int(0...3) > 0 {
        let totalBytes = Int64(g.int(0...Int(planBytes) * 2 + 1))
        let totalFiles = g.int(0...planFiles * 2 + 1)
        job.stats.totalBytes = totalBytes
        job.stats.bytes = Int64(g.int(0...Int(totalBytes)))
        job.stats.totalTransfers = totalFiles
        job.stats.transfers = g.int(0...totalFiles)
        var left = job.stats.bytes
        job.stats.transferring = (0..<g.int(0...3)).map { index in
            let bytes = Int64(g.int(0...Int(left)))
            left -= bytes
            return FileProgress(name: "f\(index)", size: bytes * 2, bytes: bytes, percentage: 50, speed: 1, speedAvg: 1, eta: nil)
        }
        job.captureAttemptPlan()  // what every stats poll does (RcloneJobManager.applyProbe)
    }
    return job
}

private func describe(_ job: TransferJob) -> String {
    "base \(job.resumeBaselineBytes)B/\(job.resumeBaselineFiles)f plan \(String(describing: job.attemptPlannedBytes))B/"
        + "\(String(describing: job.attemptPlannedFiles))f stats \(job.stats.bytes)/\(job.stats.totalBytes)B "
        + "\(job.stats.transfers)/\(job.stats.totalTransfers)f inflight \(job.stats.transferring.reduce(0) { $0 + $1.bytes })"
}

@MainActor
final class SyncProgressProps: XCTestCase {
    /// Hidden rule: progress stays 0-1, and shown bytes and files never pass the job's total.
    func testProgressStaysInRange() {
        forAll("progress in range") { g in
            let job = midRunJob(&g, state: g.pick([.running, .paused, .completed, .failed]))
            let fraction = job.progressFraction
            guard (0...1).contains(fraction), job.displayBytes >= 0, job.displayFiles >= 0 else { return describe(job) }
            if job.effectiveTotalFiles > 0, job.displayFiles > job.effectiveTotalFiles { return "files " + describe(job) }
            return nil
        }
    }

    /// Hidden rule: inside one run, rclone's byte and file counters only grow, so the shown bytes and files never go
    /// back, and the bar never goes back once rclone's plan is known (the first answer may grow the total).
    func testProgressNeverGoesBackInsideOneRun() {
        forAll("progress monotonic in one run") { g in
            let job = midRunJob(&g)
            job.stats = .empty
            let totalBytes = Int64(g.int(1...1_000_000))
            let totalFiles = g.int(1...1_000)
            var last = (bytes: job.displayBytes, files: job.displayFiles, fraction: -1.0)
            for _ in 0..<g.int(1...12) {
                job.stats.totalBytes = totalBytes
                job.stats.totalTransfers = totalFiles
                job.stats.bytes = min(totalBytes, job.stats.bytes + Int64(g.int(0...200_000)))
                job.stats.transfers = min(totalFiles, job.stats.transfers + g.int(0...200))
                job.captureAttemptPlan()
                let now = (bytes: job.displayBytes, files: job.displayFiles, fraction: job.progressFraction)
                if now.bytes < last.bytes || now.files < last.files || now.fraction < last.fraction {
                    return "\(last) -> \(now) at " + describe(job)
                }
                last = (now.bytes, now.files, job.attemptPlannedBytes == nil ? -1 : now.fraction)
            }
            return nil
        }
    }

    /// dd0525f9 "fix transfer audit": after a replan rclone counts only the files still to copy, so the files left
    /// on screen must equal rclone's own count, and before rclone answers nothing of this attempt counts as done.
    func testReplannedAttemptShowsRcloneRemainder() {
        forAll("replanned remainder") { g in
            let job = midRunJob(&g)
            let plan = g.int(1...1_000)
            job.attemptPlannedFiles = plan
            job.expectedFiles = job.resumeBaselineFiles + plan
            job.attemptPlannedBytes = Int64(g.int(1...1_000_000))
            job.expectedBytes = job.resumeBaselineBytes + job.attemptPlannedBytes!
            job.stats = .empty
            if job.displayBytes != job.resumeBaselineBytes { return "empty stats claim bytes: " + describe(job) }
            job.stats.totalTransfers = g.int(1...plan)
            job.stats.transfers = g.int(0...job.stats.totalTransfers)
            let shownLeft = job.effectiveTotalFiles - job.displayFiles
            let rcloneLeft = job.stats.totalTransfers - job.stats.transfers
            return shownLeft == rcloneLeft ? nil : "shows \(shownLeft) left, rclone \(rcloneLeft): " + describe(job)
        }
        let job = TransferJob(operation: .sync, sourceFs: "/a", destinationFs: "r:b", sourceDisplay: "", destinationDisplay: "",
                              excludePatterns: [], maxRetries: 1)
        job.resumeBaselineFiles = 1_979
        job.attemptPlannedFiles = 838
        job.expectedFiles = 2_817
        job.stats.totalTransfers = 3
        XCTAssertEqual(job.displayFiles, 2_814)
    }

    /// Hidden rule behind pause and resume (release.md "Pause and restart preserve completed files"): committing an
    /// attempt keeps the shown files and drops at most the in-flight bytes; it never claims bytes rclone did not report.
    /// Broke (seed 104381129560582, run 2): a restored paused job, paused or crash-killed again before rclone's first
    /// stats, counted its whole remaining plan as copied. Fixed in TransferJob.completedAttemptBytes.
    func testPauseKeepsCompletedWork() {
        forAll("commit keeps shown progress") { g in
            let job = midRunJob(&g)
            let before = (bytes: job.displayBytes, files: job.displayFiles)
            let inFlight = job.stats.transferring.reduce(0) { $0 + $1.bytes }
            let text = describe(job)
            job.commitAttemptProgress()
            guard job.displayFiles == before.files else { return "files \(before.files) -> \(job.displayFiles): " + text }
            guard job.displayBytes <= before.bytes, job.displayBytes >= before.bytes - inFlight else {
                return "bytes \(before.bytes) -> \(job.displayBytes): " + text
            }
            return nil
        }
        let job = TransferJob(operation: .copy, sourceFs: "/a", destinationFs: "r:b", sourceDisplay: "", destinationDisplay: "",
                              excludePatterns: [], maxRetries: 1)
        job.resumeBaselineBytes = 653
        job.attemptPlannedBytes = 62
        job.expectedBytes = 715
        job.commitAttemptProgress()
        XCTAssertEqual(job.resumeBaselineBytes, 653)
    }

    /// e204c48a "crash-killed transfers restore paused with auto-resume": a restored job is never running, an active
    /// one comes back paused with auto-resume, and it keeps the same shown files and at most loses in-flight bytes.
    func testRestoreNeverRunsAndKeepsProgress() {
        forAll("restore paused") { g in
            let state = g.pick([TransferState.queued, .running, .retrying, .paused, .completed, .failed, .cancelled])
            let job = midRunJob(&g, state: state)
            if state == .paused || state.isTerminal { job.commitAttemptProgress() }
            let before = (bytes: job.displayBytes, files: job.displayFiles)
            let inFlight = job.stats.transferring.reduce(0) { $0 + $1.bytes }
            let restored = TransferJob(snapshot: job.snapshot)
            let wasMoving = [.queued, .running, .retrying].contains(state)
            guard restored.state == (wasMoving ? .paused : state), restored.autoResumeOnLaunch == wasMoving else {
                return "\(state) restored as \(restored.state) autoResume \(restored.autoResumeOnLaunch)"
            }
            guard restored.displayFiles == before.files,
                  restored.displayBytes <= before.bytes, restored.displayBytes >= before.bytes - inFlight else {
                return "\(state) \(before) -> \(restored.displayBytes)B/\(restored.displayFiles)f: " + describe(job)
            }
            return nil
        }
    }

    /// Restoring is idempotent: a second app relaunch with no work in between changes nothing the user sees.
    func testRestoreTwiceEqualsOnce() {
        forAll("restore idempotent") { g in
            let job = midRunJob(&g, state: g.pick([.queued, .running, .paused, .completed, .failed]))
            let once = TransferJob(snapshot: job.terminationSnapshot)
            let twice = TransferJob(snapshot: once.terminationSnapshot)
            func seen(_ j: TransferJob) -> [String] {
                ["\(j.state)", "\(j.autoResumeOnLaunch)", "\(j.displayBytes)", "\(j.displayFiles)",
                 "\(j.effectiveTotalBytes)", "\(j.effectiveTotalFiles)", "\(j.progressFraction)"]
            }
            return seen(once) == seen(twice) ? nil : "\(seen(once)) vs \(seen(twice)): " + describe(job)
        }
    }

    /// 6f1650c2 and 2249aa81: per-job transfers and checkers overrides and both drive fingerprints survive a save.
    func testSnapshotKeepsJobSettings() {
        forAll("snapshot keeps settings") { g in
            let job = midRunJob(&g, state: .paused)
            job.transfersOverride = g.int(0...64)
            job.checkersOverride = g.int(0...64)
            job.sourceVolumeFingerprint = g.bool() ? "uuid:\(g.int(0...9_999))" : nil
            job.destinationVolumeFingerprint = g.bool() ? "vol:My Drive:\(g.int(0...9_999))" : nil
            job.transferOrder = g.pick(TransferOrder.allCases)
            job.updateOlderOnly = g.bool()
            job.ignoreExisting = g.bool()
            job.compareChecksums = g.bool()
            job.continuousSync = g.bool()
            let back = TransferJob(snapshot: job.snapshot)
            let same = back.transfersOverride == job.transfersOverride && back.checkersOverride == job.checkersOverride
                && back.sourceVolumeFingerprint == job.sourceVolumeFingerprint
                && back.destinationVolumeFingerprint == job.destinationVolumeFingerprint
                && back.transferOrder == job.transferOrder && back.updateOlderOnly == job.updateOlderOnly
                && back.ignoreExisting == job.ignoreExisting && back.compareChecksums == job.compareChecksums
                && back.continuousSync == job.continuousSync && back.sourceFs == job.sourceFs
                && back.destinationFs == job.destinationFs
            return same ? nil : describe(job)
        }
    }
}

@MainActor
final class SyncEndpointProps: XCTestCase {
    /// 2249aa81 "detect wrong drive at same mount point": an endpoint whose drive is missing is offline, and a drive
    /// whose fingerprint differs from the saved one is the wrong drive, so the job pauses and never syncs onto it.
    func testFingerprintMismatchAlwaysStops() {
        forAll("fingerprint gate") { g in
            let names = ["Backup", "My Drive", "Photos 2026"]
            func endpoint(_ g: inout Gen) -> String {
                g.bool() ? "/Volumes/\(g.pick(names))/\(pathPart(&g))" : g.pick(["/Users/me/\(pathPart(&g))", "remote:\(pathPart(&g))"])
            }
            let job = TransferJob(operation: .sync, sourceFs: endpoint(&g), destinationFs: endpoint(&g), sourceDisplay: "",
                                  destinationDisplay: "", excludePatterns: [], maxRetries: 1)
            let prints = ["uuid:A", "uuid:B", nil]
            job.sourceVolumeFingerprint = g.pick(prints)
            job.destinationVolumeFingerprint = g.pick(prints)
            var mounted: [String: Bool] = [:]
            var current: [String: String?] = [:]
            for name in names {
                mounted["/Volumes/\(name)"] = g.int(0...3) > 0
                current["/Volumes/\(name)"] = g.pick(prints)
            }
            let issue = RcloneJobManager.localEndpointIssue(for: job, mountExists: { mounted[$0] ?? false },
                                                            fingerprint: { current[$0] ?? nil })
            var expected: RcloneJobManager.LocalEndpointIssue?
            for (fs, saved) in [(job.sourceFs, job.sourceVolumeFingerprint), (job.destinationFs, job.destinationVolumeFingerprint)] {
                guard expected == nil, fs.hasPrefix("/Volumes/") else { continue }
                let mount = "/Volumes/" + fs.dropFirst(9).prefix { $0 != "/" }
                if mounted[mount] != true { expected = .offline(volume: mount) }
                else if let saved, let now = current[mount] ?? nil, now != saved { expected = .wrongDrive(volume: mount) }
            }
            return issue == expected ? nil : "\(job.sourceFs) -> \(job.destinationFs): got \(String(describing: issue)), want \(String(describing: expected))"
        }
    }

    /// Remote and local endpoints split and join back exactly, including spaces and colons in the path, so a file
    /// job never sends rclone a cut path.
    func testFileEndpointSplitsWithoutLoss() {
        forAll("file endpoint split") { g in
            if g.bool() {
                let remote = g.pick(["archive", "My-Drive_2", "b2.backup"])
                let full = "\(remote):\(pathPart(&g))"
                let parts = RcloneJobManager.fileEndpointComponents(full)
                guard parts.fs + parts.remote == full, RcloneJobManager.remoteName(fromFs: full) == remote else { return full }
            } else {
                let full = "/Users/me/\(pathPart(&g))"
                let parts = RcloneJobManager.fileEndpointComponents(full)
                guard (parts.fs as NSString).appendingPathComponent(parts.remote) == full,
                      RcloneJobManager.remoteName(fromFs: full) == nil else { return full }
            }
            return nil
        }
    }

    /// Hidden rule: an exclude list survives its saved text form (one pattern per line, any line ending, blank lines).
    func testExcludeListRoundTrips() {
        forAll("exclude list round trip") { g in
            let patterns = (0..<g.int(0...6)).map { _ in g.pick(["*.tmp", "node_modules/**", ".git/**", "My Folder/**", "a b*", "*.c:d"]) }
            var text = ""
            for pattern in patterns {
                text += String(repeating: " ", count: g.int(0...2)) + pattern + String(repeating: "\t", count: g.int(0...1))
                text += g.pick(["\n", "\r\n", "\n\n", "\n  \n"])
            }
            let back = RcloneDefaults.parsePatterns(text)
            return back == patterns ? nil : "\(patterns) -> \(back)"
        }
    }

    /// 5b4e1d82 "Fix Cloud Sync file transfers": a remote file edited in place (new size or date) gets a new preview
    /// cache key, so a stale preview is never shown; the same file always maps to the same key.
    func testPreviewCacheKeyFollowsFileVersion() {
        forAll("preview cache key") { g in
            let path = pathPart(&g)
            let size = Int64(g.int(0...1_000_000))
            let date = Date(timeIntervalSince1970: Double(g.int(0...2_000_000_000)))
            func entry(_ size: Int64, _ date: Date?) -> RemoteEntry {
                RemoteEntry(path: path, name: "n", size: size, modTime: date, isDir: false, mimeType: "")
            }
            let key = RcloneJobManager.previewCacheKey(remoteName: "r", entry: entry(size, date))
            guard key == RcloneJobManager.previewCacheKey(remoteName: "r", entry: entry(size, date)), key.count == 24 else { return path }
            let edited = g.bool() ? entry(size + Int64(g.int(1...9)), date) : entry(size, date.addingTimeInterval(Double(g.int(1...99))))
            return key != RcloneJobManager.previewCacheKey(remoteName: "r", entry: edited) ? nil : "same key after edit: \(path)"
        }
    }

    /// Hidden rule: rclone's stats JSON is outside input; any numbers in it (huge, negative, fractional, wrong type)
    /// parse without a crash.
    func testStatsParseNeverCrashesOnJunk() {
        forAll("stats junk") { g in
            func junk(_ g: inout Gen) -> Any {
                g.pick([Double(g.int(-1_000...1_000)) * 1e17, 1e300, -1e300, 12.5, Double(g.int(0...10)), "7", NSNull(), true] as [Any])
            }
            let keys = ["bytes", "totalBytes", "speed", "eta", "errors", "checks", "totalChecks", "transfers", "totalTransfers", "elapsedTime"]
            var json: [String: Any] = [:]
            for key in keys where g.bool() { json[key] = junk(&g) }
            json["transferring"] = [["name": "f", "size": junk(&g), "bytes": junk(&g), "percentage": junk(&g), "eta": junk(&g)]]
            guard let data = try? JSONSerialization.data(withJSONObject: json),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            _ = RcloneRCClient.parseStats(parsed)
            return nil
        }
        // Minimal counterexample: it trapped converting -1e300 to Int.
        XCTAssertEqual(RcloneRCClient.parseStats(["bytes": -1e300, "transfers": 1e300, "totalBytes": 12.9]).totalBytes, 12)
    }
}
