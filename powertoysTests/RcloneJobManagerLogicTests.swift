import XCTest
@testable import powertoys

@MainActor
final class RcloneJobManagerLogicTests: XCTestCase {
    func testPatternParserTrimsBlankLinesButPreservesRules() {
        XCTAssertEqual(
            RcloneDefaults.parsePatterns("  *.tmp  \n\nnode_modules/**\r\n .git/** "),
            ["*.tmp", "node_modules/**", ".git/**"]
        )
    }

    func testRemoteConcurrencyKeysRemainNamespaced() {
        XCTAssertEqual(RcloneDefaults.remoteTransfersKey("archive"), "rclone.remote.archive.transfers")
        XCTAssertEqual(RcloneDefaults.remoteCheckersKey("archive"), "rclone.remote.archive.checkers")
    }

    func testJobUsesVolumeOnlyForLocalDescendants() {
        XCTAssertTrue(RcloneJobManager.jobUsesVolume(makeJob(source: "/Volumes/Drive/photos"), "/Volumes/Drive"))
        XCTAssertTrue(RcloneJobManager.jobUsesVolume(makeJob(destination: "/Volumes/Drive"), "/Volumes/Drive"))
        XCTAssertFalse(RcloneJobManager.jobUsesVolume(makeJob(source: "/Volumes/DriveTwo/photos"), "/Volumes/Drive"))
        XCTAssertFalse(RcloneJobManager.jobUsesVolume(makeJob(source: "remote:Drive/photos"), "/Volumes/Drive"))
    }

    func testReadyQueueExcludesFutureRetriesAndNonReadyStates() {
        let now = Date(timeIntervalSince1970: 1_000)
        let queued = makeJob(createdAt: now.addingTimeInterval(-10))
        let readyRetry = makeJob(createdAt: now.addingTimeInterval(-9))
        readyRetry.state = .retrying
        readyRetry.nextRetryAt = now
        let futureRetry = makeJob(createdAt: now.addingTimeInterval(-8))
        futureRetry.state = .retrying
        futureRetry.nextRetryAt = now.addingTimeInterval(1)
        let paused = makeJob(createdAt: now.addingTimeInterval(-7))
        paused.state = .paused

        XCTAssertEqual(RcloneJobManager.orderedReadyJobs([futureRetry, paused, readyRetry, queued], at: now).map(\.id), [queued.id, readyRetry.id])
    }

    func testFileEndpointComponentsSplitLocalAndRemoteFiles() {
        let local = RcloneJobManager.fileEndpointComponents("/Users/me/photo.jpg")
        XCTAssertEqual(local.fs, "/Users/me")
        XCTAssertEqual(local.remote, "photo.jpg")

        let remote = RcloneJobManager.fileEndpointComponents("archive:folder/photo.jpg")
        XCTAssertEqual(remote.fs, "archive:")
        XCTAssertEqual(remote.remote, "folder/photo.jpg")

        XCTAssertEqual(RcloneJobManager.remoteFolderPath(fromFs: "archive:folder", transferKind: .directory), "folder")
        XCTAssertEqual(RcloneJobManager.remoteFolderPath(fromFs: "archive:folder/photo.jpg", transferKind: .file), "folder")
        XCTAssertNil(RcloneJobManager.remoteFolderPath(fromFs: "/Users/me/photo.jpg", transferKind: .file))
    }

    func testNewTransferAppendsASelectedFileToTheDestinationFolder() {
        let source = EndpointConfig(localPath: "/fixture/photo.txt", localIsFile: true)
        let local = EndpointConfig(localPath: "/fixture/destination")
        XCTAssertEqual(local.transferDestination(for: source), "/fixture/destination/photo.txt")
        let remote = EndpointConfig(kind: .remote, remoteName: "archive", remotePath: "photos")
        XCTAssertEqual(remote.transferDestination(for: source), "archive:photos/photo.txt")
        let root = EndpointConfig(kind: .remote, remoteName: "archive")
        XCTAssertEqual(root.transferDestination(for: source), "archive:photo.txt")
        let folder = EndpointConfig(localPath: "/fixture/source")
        XCTAssertEqual(remote.transferDestination(for: folder), "archive:photos")
    }

    func testSyncRequiresANamedRemoteFolderWithoutParentTraversal() {
        for path in ["", "/", " // ", ".", "/./", "folder/..", "../other", "folder/../../"] {
            XCTAssertFalse(EndpointConfig(kind: .remote, remotePath: path).allowsSyncDestination, path)
        }
        for path in ["photos", "/photos/2026", ".config", "./my folder/"] {
            XCTAssertTrue(EndpointConfig(kind: .remote, remotePath: path).allowsSyncDestination, path)
        }
        XCTAssertTrue(EndpointConfig(localPath: "/fixture").allowsSyncDestination)
    }

    func testAverageSpeedIncludesProgressBeforeResume() {
        let job = makeJob()
        job.startedAt = Date(timeIntervalSince1970: 100)
        job.finishedAt = Date(timeIntervalSince1970: 110)
        job.resumeBaselineBytes = 100
        job.stats.bytes = 50
        job.stats.totalBytes = 50
        job.expectedBytes = 150
        XCTAssertEqual(TransferRecord(job: job).averageSpeed, 15)
        XCTAssertEqual(TransferDetails(job: job).averageSpeed, 15)
    }

    func testPreviewCacheChangesForSameSizeRemoteEdits() {
        let old = RemoteEntry(path: "one.txt", name: "one.txt", size: 10, modTime: Date(timeIntervalSince1970: 100), isDir: false, mimeType: "text/plain")
        let edited = RemoteEntry(path: "one.txt", name: "one.txt", size: 10, modTime: Date(timeIntervalSince1970: 101), isDir: false, mimeType: "text/plain")
        XCTAssertNotEqual(RcloneJobManager.previewCacheKey(remoteName: "fixture", entry: old),
                          RcloneJobManager.previewCacheKey(remoteName: "fixture", entry: edited))
    }

    func testRemoteNameOnlyParsesRcloneFileSystems() {
        XCTAssertEqual(RcloneJobManager.remoteName(fromFs: "archive:folder"), "archive")
        XCTAssertEqual(RcloneJobManager.remoteName(fromFs: "archive:"), "archive")
        XCTAssertNil(RcloneJobManager.remoteName(fromFs: "/Users/me"))
        XCTAssertNil(RcloneJobManager.remoteName(fromFs: "relative/path"))
    }

    func testContinuousSyncRequiresALocalSourceFolder() {
        XCTAssertTrue(RcloneJobManager.supportsContinuousSync(makeJob(source: "/Volumes/NVMe")))
        XCTAssertFalse(RcloneJobManager.supportsContinuousSync(makeJob(source: "drive:folder")))

        let file = TransferJob(
            operation: .copy,
            kind: .file,
            sourceFs: "/source/file.txt",
            destinationFs: "remote:file.txt",
            sourceDisplay: "file.txt",
            destinationDisplay: "file.txt",
            excludePatterns: [],
            maxRetries: 3
        )
        XCTAssertFalse(RcloneJobManager.supportsContinuousSync(file))
    }

    func testDerivedJobCollectionsAndAggregateSpeed() {
        let manager = RcloneJobManager()
        let running = makeJob()
        running.state = .running
        running.stats.speed = 100
        let second = makeJob()
        second.state = .running
        second.stats.speed = 50
        let completed = makeJob()
        completed.state = .completed
        completed.stats.speed = 999
        manager.jobs = [running, second, completed]

        XCTAssertEqual(manager.activeJobs.map(\.id), [running.id, second.id])
        XCTAssertEqual(manager.aggregateSpeed, 150)
        XCTAssertEqual(manager.count(for: .completed), 1)
        manager.filter = .active
        XCTAssertEqual(manager.filteredJobs.map(\.id), [running.id, second.id])
    }

    func testRetryAfterPauseAllLeavesOtherRowsPaused() {
        let manager = RcloneJobManager()
        let failed = makeJob(source: "remote:source")
        failed.state = .failed
        let paused = makeJob()
        paused.state = .paused
        manager.jobs = [failed, paused]
        manager.pauseAll()
        manager.retry(paused)
        XCTAssertTrue(manager.isGloballyPaused)
        manager.retry(failed)
        XCTAssertFalse(manager.isGloballyPaused)
        XCTAssertEqual(failed.state, .queued)
        XCTAssertEqual(paused.state, .paused)
    }

    func testClearFinishedKeepsContinuousSyncJobs() {
        let manager = RcloneJobManager()
        let completed = makeJob()
        completed.state = .completed
        let watching = makeJob()
        watching.state = .completed
        watching.continuousSync = true
        let running = makeJob()
        running.state = .running
        manager.jobs = [completed, watching, running]

        manager.clearFinished()

        XCTAssertEqual(manager.jobs.map(\.id), [watching.id, running.id])
    }

    func testIgnoringAFileKeepsAPausedJobPausedAndSkipsFileJobs() {
        let manager = RcloneJobManager()
        let paused = makeJob()
        paused.state = .paused
        let file = TransferJob(
            operation: .copy, kind: .file, sourceFs: "/source/a.txt", destinationFs: "remote:a.txt",
            sourceDisplay: "a.txt", destinationDisplay: "a.txt", excludePatterns: [], maxRetries: 3
        )
        file.state = .running
        manager.jobs = [paused, file]

        manager.ignoreFile(paused, path: "a.txt", addToGlobalList: false)
        manager.ignoreFile(file, path: "a.txt", addToGlobalList: false)

        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(paused.excludePatterns, ["/a.txt"])
        XCTAssertEqual(file.state, .running)
        XCTAssertEqual(file.excludePatterns, [])
    }

    func testAnIgnoredPathStaysInItsTransferAndSurvivesARetry() {
        let manager = RcloneJobManager()
        let globalRules = UserDefaults.standard.string(forKey: RcloneDefaults.ignorePatternsKey)
        let job = makeJob(source: "remote:source")
        job.state = .failed
        manager.jobs = [job]

        manager.addExclude(job, path: "cache", isDir: true)
        manager.retry(job)

        XCTAssertTrue(job.excludePatterns.contains("/cache/**"))
        XCTAssertEqual(UserDefaults.standard.string(forKey: RcloneDefaults.ignorePatternsKey), globalRules)
    }

    func testContinuousSyncWarnsOnlyWhenFilesCanBeRemoved() {
        func job(_ operation: RcloneOperation) -> TransferJob {
            TransferJob(operation: operation, sourceFs: "/source", destinationFs: "remote:backup", sourceDisplay: "source",
                        destinationDisplay: "backup", excludePatterns: [], maxRetries: 3)
        }
        XCTAssertNil(RcloneJobManager.continuousSyncWarning(for: job(.copy)))
        XCTAssertNotNil(RcloneJobManager.continuousSyncWarning(for: job(.sync)))
        XCTAssertNotNil(RcloneJobManager.continuousSyncWarning(for: job(.move)))
    }

    func testMoveIgnoresTheFilesItRemovedItself() {
        let gone = FileChangeEvent(path: "/source/moved.txt", kind: .removed)
        // A file saved again within one batch still reports its removal.
        let replaced = FileChangeEvent(path: "/source/new.txt", kind: .removed)
        XCTAssertEqual(RcloneJobManager.moveEvents([gone, replaced], exists: { $0 == replaced.path }), [replaced])
    }

    func testReaperStopsOnlyTheDaemonThatWasRegistered() {
        let alive = [10: "10 100", 20: "20 200"]
        func state(_ marker: String) -> RcloneDaemon.MarkerState {
            RcloneDaemon.markerState(marker, daemonPid: 20) { alive[Int($0)] }
        }
        XCTAssertEqual(state("10 100\n20 200"), .inUse)
        XCTAssertEqual(state("10 99\n20 200"), .stray)
        XCTAssertEqual(state("11 100\n20 200"), .stray)
        XCTAssertEqual(state("10 99\n20 150"), .stale, "the pid now belongs to another rclone")
        XCTAssertEqual(state("10 99"), .stale, "a marker from an older version names no start time")
        XCTAssertEqual(state(""), .inUse, "a marker that is being written")
    }

    func testEncryptedConfigIsRecognizedAndNotRetried() {
        XCTAssertTrue(RcloneDaemon.isEncryptedConfigError("CRITICAL: Failed to load config file \"rclone.conf\": unable to decrypt configuration and not allowed to ask for password"))
        XCTAssertTrue(RcloneDaemon.isEncryptedConfigError("Enter configuration password:"))
        XCTAssertFalse(RcloneDaemon.isEncryptedConfigError("NOTICE: Config file \"rclone.conf\" not found - using defaults"))
        XCTAssertFalse(RcloneRCError.engineRetryHelps(RcloneRCError.encryptedConfig))
    }

    func testRcloneStderrPreservesSplitLevelsAndUTF8() {
        var stderr = RcloneStderr()
        XCTAssertEqual(stderr.lines(read: Data("ERR".utf8)), [])
        XCTAssertEqual(stderr.lines(read: Data("OR : café".utf8.dropLast())), [])
        let lines = stderr.lines(read: Data([0xA9]) + Data("\r\n\nNOTICE: ready\nlast".utf8))
        XCTAssertEqual(lines, ["ERROR : café", "NOTICE: ready"])
        XCTAssertEqual(lines.map { RcloneDaemon.logLevel(forStderrLine: $0) }, [.error, .info])
        XCTAssertEqual(stderr.lines(read: Data()), ["last"])
        XCTAssertEqual(stderr.lines(read: Data()), [])
    }

    func testRcloneStderrLevelFollowsRcloneLogPrefix() {
        XCTAssertEqual(RcloneDaemon.logLevel(forStderrLine: "2026/12/13 10:00:00 ERROR : file.txt: Failed to copy"), .error)
        XCTAssertEqual(RcloneDaemon.logLevel(forStderrLine: "2026/12/13 10:00:00 NOTICE: Serving remote control on http://127.0.0.1:5572/"), .info)
        XCTAssertEqual(RcloneDaemon.logLevel(forStderrLine: "2026/12/13 10:00:00 INFO  : file.txt: Copied (new)"), .debug)
    }

    func testRuntimeNeedFollowsWindowTransferContinuousAndBackgroundOwners() {
        let completed = makeJob()
        completed.state = .completed

        XCTAssertFalse(RcloneJobManager.needsRuntime(
            windowVisible: false,
            jobs: [completed],
            backgroundEnabled: false
        ))
        XCTAssertTrue(RcloneJobManager.needsRuntime(
            windowVisible: true,
            jobs: [completed],
            backgroundEnabled: false
        ))

        completed.state = .running
        XCTAssertTrue(RcloneJobManager.needsRuntime(
            windowVisible: false,
            jobs: [completed],
            backgroundEnabled: false
        ))

        completed.state = .completed
        completed.continuousSync = true
        XCTAssertTrue(RcloneJobManager.needsRuntime(
            windowVisible: false,
            jobs: [completed],
            backgroundEnabled: false
        ))
        XCTAssertTrue(RcloneJobManager.needsRuntime(
            windowVisible: false,
            jobs: [],
            backgroundEnabled: true
        ))
        XCTAssertFalse(RcloneJobManager.needsRuntime(
            windowVisible: false,
            jobs: [completed],
            backgroundEnabled: false,
            automaticAllowed: false
        ))
    }

    func testContinuousJobWithoutProStaysAndRunsByHand() {
        let manager = RcloneJobManager()
        let job = makeJob()
        job.state = .completed
        job.continuousSync = true
        manager.jobs = [job]
        XCTAssertFalse(manager.canRunAgain(job))

        manager.setAutomaticAllowed(false)
        XCTAssertTrue(manager.canRunAgain(job))
        manager.clearFinished()
        XCTAssertEqual(manager.jobs.map(\.id), [job.id])
        manager.retry(job)
        XCTAssertNotEqual(job.state, .completed)
        XCTAssertTrue(job.continuousSync)

        let finished = makeJob()
        finished.state = .completed
        XCTAssertFalse(manager.canRunAgain(finished))
    }

    func testVolumeObserversReturnToBaselineAcrossRepeatedLifecycleCycles() async {
        let manager = RcloneJobManager()

        XCTAssertEqual(manager.volumeObserverOwnerCount, 0)
        for _ in 0..<25 {
            manager.startVolumeWatch()
            XCTAssertEqual(manager.volumeObserverOwnerCount, 3)
            manager.startVolumeWatch()
            XCTAssertEqual(manager.volumeObserverOwnerCount, 3)

            await manager.shutdown()
            XCTAssertEqual(manager.volumeObserverOwnerCount, 0)
        }
    }

    private func makeJob(
        source: String = "/source",
        destination: String = "remote:backup",
        createdAt: Date = Date()
    ) -> TransferJob {
        TransferJob(
            operation: .copy,
            sourceFs: source,
            destinationFs: destination,
            sourceDisplay: "source",
            destinationDisplay: "backup",
            excludePatterns: [],
            maxRetries: 3,
            createdAt: createdAt
        )
    }
}
