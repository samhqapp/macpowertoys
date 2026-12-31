import XCTest
@testable import powertoys

final class DevSyncPairEngineTests: XCTestCase {
    private var temporaryRoot: URL!
    private var engines: [DevSyncPairEngine] = []

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("devsync-pair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for engine in engines { await engine.stop() }
        try? FileManager.default.removeItem(at: temporaryRoot)
    }

    func testScenario2ExternalOnlyProjectGetsManagedLinkAndExistingInternalFolderIsKept() async throws {
        let fixture = try await makeFixture()
        let externalRoot = fixture.externalProject.deletingLastPathComponent()
        let internalRoot = fixture.internalProject.deletingLastPathComponent()
        let linked = externalRoot.appendingPathComponent("linked", isDirectory: true)
        let occupied = externalRoot.appendingPathComponent("occupied", isDirectory: true)
        for project in [linked, occupied] {
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try Data("source".utf8).write(to: project.appendingPathComponent("source.swift"))
            try runGit(["init", "-q"], at: project)
        }
        let keep = internalRoot.appendingPathComponent("occupied/keep.txt")
        try FileManager.default.createDirectory(at: keep.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: keep)

        await fixture.engine.start()
        try await waitUntil {
            let projects = await fixture.engine.projects()
            return projects.contains { $0.relativePath == "linked" && $0.residency == .externalResident }
                && projects.contains { $0.relativePath == "occupied" && $0.state == .linkMissing }
        }

        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: internalRoot.appendingPathComponent("linked").path),
            linked.standardizedFileURL.path
        )
        XCTAssertEqual(try Data(contentsOf: keep), Data("mine".utf8))
        let projects = await fixture.engine.projects()
        XCTAssertTrue(projects.first { $0.relativePath == "occupied" }?.lastError?.contains("already exists") == true)
        let healthyLinks = await fixture.engine.links().filter { $0.state == .healthy }.map(\.linkRelativePath)
        XCTAssertEqual(healthyLinks, ["linked"])
    }

    func testPairWithoutAutomaticSyncCopiesOnlyOnSyncNow() async throws {
        let fixture = try await makeFixture()
        let changed = Data("changed content".utf8)
        let copy = fixture.externalProject.appendingPathComponent("source.swift")
        await fixture.engine.setAutomatic(false)
        await fixture.engine.start()
        try changed.write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNotEqual(try Data(contentsOf: copy), changed)

        await fixture.engine.syncNow()
        try await waitUntil { (try? Data(contentsOf: copy)) == changed }
    }

    func testExternalResidentGenerationNeverStarvesMirroredProjects() async throws {
        let fixture = try await makeFixture()
        let linked = fixture.externalProject.deletingLastPathComponent().appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try Data("source".utf8).write(to: linked.appendingPathComponent("source.swift"))
        try runGit(["init", "-q"], at: linked)
        await fixture.engine.start()
        try await waitUntil {
            await fixture.engine.projects().contains { $0.relativePath == "linked" && $0.residency == .externalResident }
        }

        await fixture.engine.syncNow()
        try Data("changed content".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])

        try await waitUntil {
            (try? Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift"))) == Data("changed content".utf8)
        }
        try await waitUntil { await fixture.engine.status().pendingProjectCount == 0 }
    }

    func testOwnDestinationWritesDoNotQueueWork() async throws {
        let fixture = try await makeFixture()
        await fixture.engine.start()
        try Data("changed content".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        try await waitUntil {
            let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
            return operations.count == 1 && operations[0].state.isTerminal
        }

        await fixture.engine.noteEvents(side: .external, relativePaths: ["app/source.swift"])
        try await Task.sleep(for: .milliseconds(400))

        let status = await fixture.engine.status()
        XCTAssertEqual(status.pendingProjectCount, 0)
        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertEqual(operations.count, 1)

        try Data("user edit".utf8).write(to: fixture.externalProject.appendingPathComponent("source.swift"))
        await fixture.engine.noteEvents(side: .external, relativePaths: ["app/source.swift"])
        try await waitUntil {
            await fixture.engine.projects().first { $0.relativePath == "app" }?.state == .destinationDrift
        }
        let driftStatus = await fixture.engine.status()
        XCTAssertEqual(driftStatus.driftCount, 1)
    }

    func testEventsMarkProjectsPendingAndEjectMarksLinkedProjectsOffline() async throws {
        let fixture = try await makeFixture(configure: { $0.timing.quietPeriodSeconds = 2 })
        let externalRoot = fixture.externalProject.deletingLastPathComponent()
        let linked = externalRoot.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try Data("source".utf8).write(to: linked.appendingPathComponent("source.swift"))
        try runGit(["init", "-q"], at: linked)
        await fixture.engine.start()
        try await waitUntil {
            await fixture.engine.projects().contains { $0.relativePath == "linked" && $0.state == .clean }
        }

        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        let pending = await fixture.engine.projects().first { $0.relativePath == "app" }?.state
        XCTAssertEqual(pending, .dirtyInternal)

        await fixture.engine.volumeWillUnmount(externalRoot)
        await fixture.engine.volumeDidUnmount(externalRoot)
        let offline = await fixture.engine.projects().first { $0.relativePath == "linked" }?.state
        XCTAssertEqual(offline, .linkOffline)
        let offlineStatus = await fixture.engine.status()
        XCTAssertEqual(offlineStatus.state, .volumeOffline)

        await fixture.engine.volumeDidMount(externalRoot)
        try await waitUntil {
            await fixture.engine.projects().first { $0.relativePath == "linked" }?.state == .clean
        }
    }

    func testRootUnitSyncsLooseContentAndLinksDriveOnlyFolders() async throws {
        let fixture = try await makeFixture()
        let internalRoot = fixture.internalProject.deletingLastPathComponent()
        let externalRoot = fixture.externalProject.deletingLastPathComponent()
        try Data("notes".utf8).write(to: internalRoot.appendingPathComponent("notes.md"))
        try FileManager.default.createDirectory(at: internalRoot.appendingPathComponent("_docs"), withIntermediateDirectories: true)
        try Data("guide".utf8).write(to: internalRoot.appendingPathComponent("_docs/guide.md"))
        try FileManager.default.createDirectory(at: internalRoot.appendingPathComponent("node_modules/pkg"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: internalRoot.appendingPathComponent("node_modules/pkg/index.js"))
        try FileManager.default.createDirectory(at: externalRoot.appendingPathComponent("data/deep"), withIntermediateDirectories: true)
        try Data("blob".utf8).write(to: externalRoot.appendingPathComponent("data/deep/blob.bin"))

        await fixture.engine.start()
        try await waitUntil {
            let projects = await fixture.engine.projects()
            return projects.contains { $0.isRootUnit } && projects.contains { $0.relativePath == "data" && $0.residency == .externalResident }
        }
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: internalRoot.appendingPathComponent("data").path),
            externalRoot.appendingPathComponent("data").standardizedFileURL.path
        )

        await fixture.engine.syncNow()
        try await waitUntil(timeout: 5) {
            FileManager.default.fileExists(atPath: externalRoot.appendingPathComponent("_docs/guide.md").path)
                && FileManager.default.fileExists(atPath: externalRoot.appendingPathComponent("notes.md").path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: externalRoot.appendingPathComponent("node_modules").path))
        let rootUnit = await fixture.engine.projects().first { $0.isRootUnit }
        XCTAssertEqual(rootUnit?.displayName, "Everything else")
        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertFalse(operations.contains { $0.plan.actions.contains { $0.relativePath.hasPrefix("app/") } }, "the root unit must carve out the nested repository")
    }

    func testLinkedPlainFolderReturnsToExternalAfterRemount() async throws {
        let fixture = try await makeFixture()
        let externalRoot = fixture.externalProject.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: externalRoot.appendingPathComponent("data"), withIntermediateDirectories: true)
        try Data("blob".utf8).write(to: externalRoot.appendingPathComponent("data/blob.bin"))
        await fixture.engine.start()
        try await waitUntil {
            await fixture.engine.projects().contains { $0.relativePath == "data" && $0.residency == .externalResident && $0.state == .clean }
        }

        await fixture.engine.volumeWillUnmount(externalRoot)
        await fixture.engine.volumeDidUnmount(externalRoot)
        let offline = await fixture.engine.projects().first { $0.relativePath == "data" }
        XCTAssertEqual(offline?.state, .linkOffline)
        XCTAssertEqual(offline?.residency, .externalResident)

        await fixture.engine.volumeDidMount(externalRoot)
        try await waitUntil {
            await fixture.engine.projects().contains { $0.relativePath == "data" && $0.residency == .externalResident && $0.state == .clean }
        }
        await fixture.engine.syncNow()
        try await waitUntil {
            let status = await fixture.engine.status()
            return status.state == .idle
        }
        let after = await fixture.engine.projects().first { $0.relativePath == "data" }
        XCTAssertEqual(after?.state, .clean, "a remount must not turn a linked plain folder into Missing")
        XCTAssertEqual(after?.residency, .externalResident)
    }

    func testUnderscoreArchiveNestedRepositoryAndPackageSyncWithTheirContainer() async throws {
        let fixture = try await makeFixture(gitRepository: true)
        let internalRoot = fixture.internalProject.deletingLastPathComponent()
        let externalRoot = fixture.externalProject.deletingLastPathComponent()
        let nestedRepository = fixture.internalProject.appendingPathComponent("_ARCHIVE/_mubi-af-quiz", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedRepository, withIntermediateDirectories: true)
        try Data("quiz".utf8).write(to: nestedRepository.appendingPathComponent("quiz.js"))
        try runGit(["init", "-q"], at: nestedRepository)
        let package = internalRoot.appendingPathComponent("organization/_archive/ArtFervor/af-jigsaw", isDirectory: true)
        try FileManager.default.createDirectory(at: package.appendingPathComponent("public/puzzle"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: package.appendingPathComponent("package.json"))
        try Data("{}".utf8).write(to: package.appendingPathComponent("public/puzzle/package.json"))

        await fixture.engine.start()
        try await waitUntil { await fixture.engine.projects().contains { $0.isRootUnit } }
        await fixture.engine.syncNow()
        try await waitUntil(timeout: 10) {
            FileManager.default.fileExists(atPath: externalRoot.appendingPathComponent("app/_ARCHIVE/_mubi-af-quiz/quiz.js").path)
                && FileManager.default.fileExists(atPath: externalRoot.appendingPathComponent("app/_ARCHIVE/_mubi-af-quiz/.git/HEAD").path)
                && FileManager.default.fileExists(atPath: externalRoot.appendingPathComponent("organization/_archive/ArtFervor/af-jigsaw/public/puzzle/package.json").path)
        }
        let paths = await fixture.engine.projects().map(\.relativePath)
        XCTAssertFalse(paths.contains { $0.contains("_mubi-af-quiz") || $0.contains("af-jigsaw") }, "candidates never become units: \(paths)")
    }

    func testScenario22EditorSavesFiftyTimesProducesOneBatch() async throws {
        let fixture = try await makeFixture()
        await fixture.engine.start()
        try Data("changed content".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))

        for _ in 0..<50 {
            await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        }

        try await waitUntil {
            let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
            return operations.count == 1 && operations[0].state.isTerminal
        }
        XCTAssertEqual(
            try Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift")),
            Data("changed content".utf8)
        )
    }

    func testScenario24IgnoredStormCopiesNothing() async throws {
        let fixture = try await makeFixture()
        await fixture.engine.start()
        let ignored = fixture.internalProject.appendingPathComponent("node_modules/cache.bin")
        try FileManager.default.createDirectory(at: ignored.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: ignored)

        for _ in 0..<1_100 {
            await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/node_modules/cache.bin"])
        }
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.externalProject.appendingPathComponent("node_modules/cache.bin").path))
        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertEqual(operations.count, 0)
    }

    func testMirrorDropCountCountsMirroredFilesANewRuleSkips() async throws {
        let fixture = try await makeFixture()
        await fixture.engine.start()
        var policy = fixture.pair.configuration.policy
        let unchanged = await fixture.engine.mirrorDropCount(policy: policy)
        policy.explicitExcludes = ["source.swift"]
        let dropped = await fixture.engine.mirrorDropCount(policy: policy)

        XCTAssertEqual(unchanged, 0)
        XCTAssertEqual(dropped, 1)
    }

    func testSkipPreviewUsesSavedMirrorWhenDriveIsUnavailableAtStartup() async throws {
        let fixture = try await makeFixture(externalVolumeIdentifier: "uuid:wrong-drive")
        await fixture.engine.start()
        var policy = fixture.pair.configuration.policy
        policy.explicitExcludes = ["*"]
        let dropped = await fixture.engine.mirrorDropCount(policy: policy)
        XCTAssertEqual(dropped, 2)
    }

    func testScenario24GitManifestFiltersPairEnginePlan() async throws {
        let fixture = try await makeFixture(
            gitRepository: true,
            configure: { $0.policy.includeGitMetadata = false; $0.policy.followGitIgnore = true }
        )
        try commitTrackedFixture(at: fixture.internalProject)
        try replaceExternalRepositoryWithClone(fixture)
        try addIgnoredFixtureFiles(at: fixture.internalProject)
        await fixture.engine.start()

        let preview = await fixture.engine.previewProject(fixture.project.id)
        let plan = try XCTUnwrap(preview)

        XCTAssertEqual(Set(plan.manifestToExternal), ["tracked.swift", "untracked.swift", ".env.local"])
        XCTAssertGreaterThanOrEqual(plan.summary.ignoredBytes, try entrySize(fixture.internalProject.appendingPathComponent("secrets")))
    }

    func testScenario24ServicePreviewUsesSameGitManifest() async throws {
        let internalRoot = temporaryRoot.appendingPathComponent("preview-internal", isDirectory: true)
        let externalRoot = temporaryRoot.appendingPathComponent("preview-external", isDirectory: true)
        let internalProject = internalRoot.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: internalProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        try runGit(["init", "-q"], at: internalProject)
        try commitTrackedFixture(at: internalProject)
        let externalProject = externalRoot.appendingPathComponent("app", isDirectory: true)
        try runGit(["clone", "-q", internalProject.path, externalProject.path], at: externalRoot)
        try runGit(["remote", "remove", "origin"], at: externalProject)
        try FileManager.default.removeItem(at: externalProject.appendingPathComponent("tracked.swift"))
        try addIgnoredFixtureFiles(at: internalProject)
        var configuration = DevSyncConfiguration.default
        configuration.policy.includeGitMetadata = false
        configuration.policy.followGitIgnore = true
        configuration.safety.minimumFreeSpaceReserveBytes = 0
        let service = DevSyncService(
            stateStore: DevSyncStateStore(rootURL: temporaryRoot.appendingPathComponent("preview-state")),
            rsyncPreferredPath: "/usr/bin/rsync"
        )
        let draft = DevSetupDraft(
            displayName: "Preview",
            internalURL: internalRoot,
            externalURL: externalRoot,
            configuration: configuration
        )

        let preview = await service.preview(draft: draft)

        XCTAssertEqual(
            Set(preview.plan.manifestToExternal),
            ["app/tracked.swift", "app/untracked.swift", "app/.env.local"]
        )
    }

    func testScenario26GitLockDefersOnlyGitMetadata() async throws {
        let fixture = try await makeFixture(gitRepository: true)
        await fixture.engine.start()
        let lock = fixture.internalProject.appendingPathComponent(".git/index.lock")
        try Data().write(to: lock)
        let source = fixture.internalProject.appendingPathComponent("source.swift")
        try Data("locked change".utf8).write(to: source)

        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        try await waitUntil { await fixture.engine.projects().first?.state == .waitingForGit }

        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift")), Data("locked change".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.externalProject.appendingPathComponent(".git/index.lock").path))
        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertEqual(operations.first?.state, .committed)
    }

    func testScenario29OneWayDriftNeverOverwritesAutomatically() async throws {
        let fixture = try await makeFixture()
        await fixture.engine.start()
        let destination = fixture.externalProject.appendingPathComponent("source.swift")
        try Data("external drift".utf8).write(to: destination)

        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil { await fixture.engine.projects().first?.state == .destinationDrift }

        XCTAssertEqual(try Data(contentsOf: destination), Data("external drift".utf8))
        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertEqual(operations.count, 0)
    }

    func testVerifyNowFindsSilentSameSizeSameTimeDifference() async throws {
        let fixture = try await makeFixture(configure: { $0.timing.quietPeriodSeconds = 2 })
        await fixture.engine.start()
        let internalFile = fixture.internalProject.appendingPathComponent("source.swift")
        let externalFile = fixture.externalProject.appendingPathComponent("source.swift")
        let modificationDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: internalFile.path)[.modificationDate] as? Date
        )
        try Data("change".utf8).write(to: externalFile)
        try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: externalFile.path)

        await fixture.engine.verifyNow()

        let projectState = await fixture.engine.projects().first?.state
        XCTAssertEqual(projectState, .destinationDrift)

        await fixture.engine.noteEvents(side: .external, relativePaths: ["app/source.swift"])
        let stateAfterDelayedEvent = await fixture.engine.projects().first?.state
        XCTAssertEqual(stateAfterDelayedEvent, .destinationDrift)
    }

    func testScenario30AllDriftResolutionsConverge() async throws {
        let overwrite = try await makeFixture(name: "overwrite")
        await overwrite.engine.start()
        let overwriteDestination = overwrite.externalProject.appendingPathComponent("source.swift")
        try Data("drift".utf8).write(to: overwriteDestination)
        try await overwrite.engine.resolveDrift(projectID: overwrite.project.id, relativePath: "source.swift", resolution: .overwriteExternal)
        XCTAssertEqual(try Data(contentsOf: overwriteDestination), Data("source".utf8))

        let adopt = try await makeFixture(name: "adopt")
        await adopt.engine.start()
        let adoptSource = adopt.externalProject.appendingPathComponent("source.swift")
        try Data("adopted external".utf8).write(to: adoptSource)
        try await adopt.engine.resolveDrift(projectID: adopt.project.id, relativePath: "source.swift", resolution: .adoptExternal)
        XCTAssertEqual(try Data(contentsOf: adopt.internalProject.appendingPathComponent("source.swift")), Data("adopted external".utf8))

        let restore = try await makeFixture(name: "restore")
        await restore.engine.start()
        let restoreDestination = restore.externalProject.appendingPathComponent("source.swift")
        try Data("drift again".utf8).write(to: restoreDestination)
        try await restore.engine.resolveDrift(projectID: restore.project.id, relativePath: "source.swift", resolution: .restoreToExternal)
        XCTAssertEqual(try Data(contentsOf: restoreDestination), Data("source".utf8))
    }

    func testScenario53UnmountDuringTransferRecoversAfterMount() async throws {
        // The transfer waits for this file, so it can never finish before the disconnect.
        let release = temporaryRoot.appendingPathComponent("release-rsync")
        let executable = try makeRsyncWrapper(waitingFor: release)
        let fixture = try await makeFixture(executable: executable)
        await fixture.engine.start()
        try Data("change before disconnect".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            await fixture.store.loadOpenOperations(pairID: fixture.pair.id).contains { $0.state == .transferRunning }
        }

        await fixture.engine.volumeWillUnmount(fixture.externalRoot)
        await fixture.engine.volumeDidUnmount(fixture.externalRoot)

        let offlineStatus = await fixture.engine.status()
        XCTAssertEqual(offlineStatus.state, .volumeOffline)
        let baseline = await fixture.store.loadBaseline(projectID: fixture.project.id, pairID: fixture.pair.id)
        XCTAssertEqual(baseline?.entries["source.swift"]?.signature.size, UInt64(Data("source".utf8).count))
        try Data().write(to: release)
        await fixture.engine.volumeDidMount(fixture.externalRoot)
        try await waitUntil(timeout: 5) {
            let copied = (try? Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift"))) == Data("change before disconnect".utf8)
            let state = await fixture.engine.status().state
            return copied && state == .idle
        }
        let recoveredStatus = await fixture.engine.status()
        let recoveredOperations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        let recoveredProjects = await fixture.engine.projects()
        let recoveredDirty = await fixture.store.loadDirty(pairID: fixture.pair.id)
        let detail = recoveredOperations.map { "\($0.state.rawValue):\($0.errorSummary ?? "none")" }.joined(separator: ", ")
            + "; projects=\(recoveredProjects.map { "\($0.residency.rawValue):\($0.state.rawValue)" })"
            + "; dirty=\(recoveredDirty.map { $0.reason.rawValue })"
        XCTAssertEqual(recoveredStatus.state, .idle, detail)
        XCTAssertEqual(try? Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift")), Data("change before disconnect".utf8), detail)
    }

    func testScenario54WrongVolumeIdentityBlocksPair() async throws {
        let fixture = try await makeFixture(externalVolumeIdentifier: "wrong-volume")

        await fixture.engine.start()

        let status = await fixture.engine.status()
        XCTAssertEqual(status.state, .blocked)
        XCTAssertEqual(status.phaseDetail, "Wrong drive")
    }

    func testScenario57FreeSpacePreflightBlocksPair() async throws {
        let fixture = try await makeFixture(availableCapacity: 1)
        await fixture.engine.start()
        try Data(repeating: 2, count: 4_096).write(to: fixture.internalProject.appendingPathComponent("source.swift"))

        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil { await fixture.engine.status().state == .blocked }

        let status = await fixture.engine.status()
        XCTAssertTrue(status.phaseDetail?.contains("Not enough space") == true)
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift")), Data("source".utf8))
    }

    func testScenario65RetentionRunsAfterSuccess() async throws {
        let fixture = try await makeFixture()
        await fixture.engine.start()
        let retired = fixture.externalRoot.appendingPathComponent("retired.txt")
        try Data("retired".utf8).write(to: retired)
        let safety = DevSafetyStore(pair: fixture.pair, stateStore: fixture.store)
        let expired = try await safety.retainBeforeDelete(side: .external, fileURL: retired, relativePath: "retired.txt", projectID: nil, operationID: UUID(), retainDays: 0)
        try Data("retention trigger".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))

        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            let records = await fixture.store.loadSafetyRecords(pairID: fixture.pair.id)
            return !records.contains { $0.id == expired.id }
        }

        let records = await fixture.store.loadSafetyRecords(pairID: fixture.pair.id)
        XCTAssertFalse(records.contains { $0.id == expired.id })
    }

    func testScenario44VolatileFileWaitsForStableWindow() async throws {
        let fixture = try await makeFixture(configure: { $0.timing.largeFileQuietSeconds = 0.2 })
        await fixture.engine.start()
        let source = fixture.internalProject.appendingPathComponent("active.sqlite")
        try Data("first".utf8).write(to: source)

        let unstablePreview = Task { await fixture.engine.previewProject(fixture.project.id) }
        try await Task.sleep(for: .milliseconds(50))
        let handle = try FileHandle(forWritingTo: source)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" second".utf8))
        try handle.close()
        let deferredPlan = await unstablePreview.value

        XCTAssertFalse(deferredPlan?.manifestToExternal.contains("active.sqlite") == true)
        let settledPlan = await fixture.engine.previewProject(fixture.project.id)
        XCTAssertTrue(settledPlan?.manifestToExternal.contains("active.sqlite") == true)
    }

    func testScenario84VolumeGateSerializesSameDriveAndParallelizesDistinctDrives() async {
        let same = ConcurrencyMeter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<2 { group.addTask { await self.measureGate("same", meter: same) } }
        }
        let sameMaximum = await same.maximum()
        XCTAssertEqual(sameMaximum, 1)

        let distinct = ConcurrencyMeter()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.measureGate("drive-a", meter: distinct) }
            group.addTask { await self.measureGate("drive-b", meter: distinct) }
        }
        let distinctMaximum = await distinct.maximum()
        XCTAssertEqual(distinctMaximum, 2)
    }

    func testScenario85LowPowerModePausesAutomaticWork() async throws {
        let fixture = try await makeFixture(
            lowPowerModeEnabled: { true },
            configure: { $0.power.pauseOnLowPowerMode = true }
        )
        await fixture.engine.start()
        try Data("automatic change".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))

        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        try await waitUntil { await fixture.engine.status().state == .paused }

        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertTrue(operations.isEmpty)
    }

    func testIdleSleepAssertionIsPairedAroundMutation() async throws {
        let meter = ActivityMeter()
        let fixture = try await makeFixture(withMutationActivity: DevMutationActivity { operation in
            await meter.begin()
            let outcome = await operation()
            await meter.end()
            return outcome
        })
        await fixture.engine.start()
        try Data("mutation".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))

        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20).first?.state == .committed
        }

        let counts = await meter.counts()
        XCTAssertEqual(counts.begun, 1)
        XCTAssertEqual(counts.ended, 1)
        XCTAssertEqual(counts.active, 0)
    }

    func testScenario86SyncNowDuringRunMergesIntoNextGeneration() async throws {
        let fixture = try await makeFixture(executable: makeRsyncWrapper(delay: 0.4))
        await fixture.engine.start()
        let source = fixture.internalProject.appendingPathComponent("source.swift")
        try Data("first running change".utf8).write(to: source)
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            await fixture.store.loadOpenOperations(pairID: fixture.pair.id).contains { $0.state == .transferRunning }
        }

        await fixture.engine.syncNow()
        try Data("second generation change".utf8).write(to: source)

        try await waitUntil(timeout: 5) {
            let copied = (try? Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift"))) == Data("second generation change".utf8)
            let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
            return copied && operations.count >= 2
        }
    }

    @MainActor
    func testScenario88RcloneTransferJobIsUntouched() async throws {
        let manager = RcloneJobManager()
        let job = TransferJob(operation: .copy, sourceFs: temporaryRoot.path, destinationFs: "remote:", sourceDisplay: "Local", destinationDisplay: "Remote", excludePatterns: [], maxRetries: 1)
        manager.jobs = [job]
        let fixture = try await makeFixture()

        await fixture.engine.start()
        await fixture.engine.syncNow()

        XCTAssertEqual(manager.jobs.map(\.id), [job.id])
        XCTAssertEqual(manager.jobs[0].state, .queued)
    }

    func testPendingPreviewIncludesManualChangesBeforeTheyAreDue() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tmp/redesign/audit-cloudsync/preview-\(UUID().uuidString)")
        let fixture = try await makeFixture(fixtureRoot: root, configure: {
            $0.activityPreset = .manualOnly
            $0.timing = DevActivityPreset.manualOnly.timing
        })
        addTeardownBlock {
            await fixture.engine.stop()
            try? FileManager.default.removeItem(at: root)
        }
        await fixture.engine.start()
        try Data("changed manual content".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        let preview = await fixture.engine.previewPending()
        XCTAssertTrue(preview?.actions.contains { $0.kind == .copyPath && $0.relativePath == "app/source.swift" } == true)
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift")), Data("source".utf8))
    }

    func testRestoreFromHistoryWithOriginalTimestampCopiesBack() async throws {
        let fixture = try await makeFixture(mode: .devBidirectional, configure: Self.ignoreFileEvents)
        await fixture.engine.start()
        let local = fixture.internalProject.appendingPathComponent("source.swift")
        let drive = fixture.externalProject.appendingPathComponent("source.swift")
        let original = try DevSnapshotScanner.signature(of: drive, includeHash: true)
        try FileManager.default.removeItem(at: local)
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            let status = await fixture.engine.status()
            return status.state == .idle && !FileManager.default.fileExists(atPath: drive.path)
        }
        let records = await fixture.store.loadSafetyRecords(pairID: fixture.pair.id)
        let saved = try XCTUnwrap(records.first { $0.kind == .deleted })
        try FileManager.default.copyItem(at: URL(fileURLWithPath: saved.safetyPath), to: drive)
        let restored = try DevSnapshotScanner.signature(of: drive, includeHash: true)
        XCTAssertEqual(restored.modificationTimeNanoseconds, original.modificationTimeNanoseconds)
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil { FileManager.default.fileExists(atPath: local.path) }
        XCTAssertEqual(try Data(contentsOf: local), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: drive), Data("source".utf8))
    }

    func testGitFailureBlocksDeletionOfTrackedVendor() async throws {
        let fixture = try await makeFixture(gitRepository: true, configure: Self.ignoreFileEvents)
        let vendor = fixture.internalProject.appendingPathComponent("vendor")
        try FileManager.default.createDirectory(at: vendor, withIntermediateDirectories: true)
        try Data("tracked".utf8).write(to: vendor.appendingPathComponent("file"))
        try runGit(["add", "vendor/file"], at: fixture.internalProject)
        await fixture.engine.start()
        await fixture.engine.syncProject(fixture.project.id)
        let copy = fixture.externalProject.appendingPathComponent("vendor/file")
        try await waitUntil { FileManager.default.fileExists(atPath: copy.path) }
        try Data("broken".utf8).write(to: fixture.internalProject.appendingPathComponent(".git/index"))
        let preview = await fixture.engine.previewProject(fixture.project.id)
        XCTAssertEqual(preview?.deletionsAllowed, false)
        XCTAssertEqual(preview?.actions.count, 0)
        XCTAssertEqual(try Data(contentsOf: copy), Data("tracked".utf8))
    }

    /// The stage a resolution test is in. The hosted Mac's log gives a `CancellationError` no file or line (#404).
    private var stage = "make the folders"

    private func conflictingFiles(
        missing: DevSyncSide? = nil,
        executable: URL = URL(fileURLWithPath: "/usr/bin/rsync")
    ) async throws -> (PairFixture, DevConflict) {
        let fixture = try await makeFixture(executable: executable, mode: .devBidirectional, configure: Self.ignoreFileEvents)
        stage = "start the engine"
        await fixture.engine.start()
        stage = "change the files"
        for side in DevSyncSide.allCases {
            let file = (side == .internal ? fixture.internalProject : fixture.externalProject).appendingPathComponent("source.swift")
            if side == missing {
                try FileManager.default.removeItem(at: file)
            } else {
                try Data((side == .internal ? "local edit" : "drive version").utf8).write(to: file)
            }
        }
        stage = "first sync"
        await fixture.engine.syncProject(fixture.project.id)
        stage = "wait for the conflict"
        try await waitUntil {
            let status = await fixture.engine.status()
            return status.state == .idle && status.conflictCount == 1
        }
        let conflicts = await fixture.engine.conflicts()
        return (fixture, try XCTUnwrap(conflicts.first))
    }

    private func checkResolution(_ choice: DevConflictResolution, missing: DevSyncSide? = nil) async throws {
        await withTaskCancellationHandler {
            do {
                try await resolveAndCheck(choice, missing: missing)
            } catch {
                XCTFail("Failed at: \(stage). Test task cancelled: \(Task.isCancelled). \(error)")
            }
        } onCancel: {
            // Runs on the thread that cancels, so these frames name the canceller (#404).
            print("Resolution test task cancelled by:\n\(Thread.callStackSymbols.joined(separator: "\n"))")
        }
    }

    private func resolveAndCheck(_ choice: DevConflictResolution, missing: DevSyncSide?) async throws {
        let (fixture, conflict) = try await conflictingFiles(missing: missing)
        stage = "resolve the conflict"
        try await fixture.engine.resolveConflict(conflict.id, resolution: choice)
        stage = "read the result"
        let stored = await fixture.store.loadConflicts(pairID: fixture.pair.id)
        XCTAssertTrue(stored.isEmpty)
        let saved = await fixture.store.loadBaseline(projectID: fixture.project.id, pairID: fixture.pair.id)
        let baseline = try XCTUnwrap(saved)
        let path = "source.swift"
        let copy = "source (external conflict).swift"
        for side in DevSyncSide.allCases {
            let root = side == .internal ? fixture.internalProject : fixture.externalProject
            let file = root.appendingPathComponent(path)
            if missing != nil {
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                XCTAssertNil(baseline.entries[path])
                continue
            }
            let unchanged = choice == .markSame || choice == .excludePath
            let driveWins = choice == .keepExternal || (unchanged && side == .external)
            XCTAssertEqual(try Data(contentsOf: file), Data((driveWins ? "drive version" : "local edit").utf8))
            if choice == .keepBoth {
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(copy)), Data("drive version".utf8))
                XCTAssertNotNil(baseline.entries[copy])
            }
            if choice == .excludePath {
                XCTAssertNil(baseline.entries[path])
                XCTAssertEqual(baseline.excludedPaths, [path])
            } else {
                let entry = try XCTUnwrap(baseline.entries[path])
                let expected = side == .external ? entry.acceptedExternalSignature ?? entry.signature : entry.signature
                XCTAssertEqual(expected.contentHash, try DevSnapshotScanner.hash(url: file))
            }
        }
        if missing != nil || choice == .keepInternal || choice == .keepExternal || choice == .keepBoth {
            let records = await fixture.store.loadSafetyRecords(pairID: fixture.pair.id)
            XCTAssertTrue(records.contains { $0.kind == .overwritten || $0.kind == .deleted })
        }
        let next = await fixture.engine.previewProject(fixture.project.id)
        XCTAssertEqual(next?.actions.filter { $0.relativePath == path || $0.relativePath == copy }.count, 0)
    }

    func testKeepInternal() async throws { try await checkResolution(.keepInternal) }
    func testKeepExternal() async throws { try await checkResolution(.keepExternal) }
    func testKeepBoth() async throws { try await checkResolution(.keepBoth) }
    func testMarkSame() async throws { try await checkResolution(.markSame) }
    func testExcludePath() async throws { try await checkResolution(.excludePath) }
    func testKeepInternalDeletion() async throws { try await checkResolution(.keepInternal, missing: .internal) }
    func testKeepExternalDeletion() async throws { try await checkResolution(.keepExternal, missing: .external) }

    func testDeferralAndStaleResolutionKeepConflictOpen() async throws {
        let (fixture, conflict) = try await conflictingFiles()
        try await fixture.engine.resolveConflict(conflict.id, resolution: .deferred)
        let file = fixture.externalProject.appendingPathComponent("source.swift")
        let latest = Data("changed again before resolution".utf8)
        try latest.write(to: file)
        do {
            try await fixture.engine.resolveConflict(conflict.id, resolution: .keepInternal)
            XCTFail("A stale choice must not overwrite the later edit")
        } catch DevOperationRunnerError.preconditionChanged(_) {}
        let stored = await fixture.store.loadConflicts(pairID: fixture.pair.id)
        XCTAssertEqual(stored.filter { !$0.isResolved }.map(\.id), [conflict.id])
        XCTAssertEqual(try Data(contentsOf: file), latest)
    }

    func testChoiceMadeDuringASyncWaitsForIt() async throws {
        let (fixture, conflict) = try await conflictingFiles(executable: makeRsyncWrapper(delay: 0.4))
        try Data("new".utf8).write(to: fixture.internalProject.appendingPathComponent("other.swift"))
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            await fixture.store.loadOpenOperations(pairID: fixture.pair.id).contains { $0.state == .transferRunning }
        }

        try await fixture.engine.resolveConflict(conflict.id, resolution: .keepInternal)

        let stored = await fixture.store.loadConflicts(pairID: fixture.pair.id)
        XCTAssertTrue(stored.isEmpty)
    }

    func testDriftChoiceMadeDuringASyncWaitsForIt() async throws {
        let fixture = try await makeFixture(executable: makeRsyncWrapper(delay: 0.4))
        await fixture.engine.start()
        try Data("new".utf8).write(to: fixture.internalProject.appendingPathComponent("other.swift"))
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil {
            await fixture.store.loadOpenOperations(pairID: fixture.pair.id).contains { $0.state == .transferRunning }
        }
        let destination = fixture.externalProject.appendingPathComponent("source.swift")
        try Data("drift".utf8).write(to: destination)

        try await fixture.engine.resolveDrift(projectID: fixture.project.id, relativePath: "source.swift",
                                              resolution: .overwriteExternal)

        XCTAssertEqual(try Data(contentsOf: destination), Data("source".utf8))
    }

    func testPlanWithOnlyAConflictShowsAConflictCard() async throws {
        let fixture = try await makeFixture(mode: .devBidirectional)
        await fixture.engine.start()
        try Data("changed on the Mac".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        try Data("changed on the external drive".utf8).write(to: fixture.externalProject.appendingPathComponent("source.swift"))

        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil { await fixture.engine.conflicts().contains { $0.relativePath == "source.swift" && !$0.isResolved } }
        try await waitUntil { await fixture.engine.status().conflictCount == 1 }

        let stored = await fixture.store.loadConflicts(pairID: fixture.pair.id)
        XCTAssertEqual(stored.map(\.relativePath), ["source.swift"])
    }

    func testManyDeletedFilesWaitUntilTheUserConfirms() async throws {
        let fixture = try await makeFixture(mode: .devBidirectional)
        await fixture.engine.start()
        let names = ["Package.swift", "source.swift"]
        for name in names { try FileManager.default.removeItem(at: fixture.internalProject.appendingPathComponent(name)) }

        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil { await fixture.engine.projects().first { $0.relativePath == "app" }?.pendingDeletionCount == 2 }
        // A second run must keep waiting and not lose the question.
        await fixture.engine.syncProject(fixture.project.id)
        try await waitUntil { await fixture.engine.status().pendingProjectCount == 0 }
        try await waitUntil { await fixture.engine.status().state == .idle }
        let waiting = await fixture.engine.projects().first { $0.relativePath == "app" }
        XCTAssertEqual(waiting?.pendingDeletionCount, 2)
        for name in names {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.externalProject.appendingPathComponent(name).path))
        }

        await fixture.engine.approveDeletions(fixture.project.id)
        try await waitUntil {
            let project = await fixture.engine.projects().first { $0.relativePath == "app" }
            return project?.pendingDeletionCount == nil
                && !names.contains { FileManager.default.fileExists(atPath: fixture.externalProject.appendingPathComponent($0).path) }
        }
    }

    func testTwoSyncRequestsRunOneAfterTheOther() async throws {
        let states = StateRecorder()
        let fixture = try await makeFixture(executable: makeRsyncWrapper(delay: 0.2), emit: { update in
            if case .status(let status) = update { states.append(status.state) }
        })
        await fixture.engine.start()
        try Data("changed content".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))
        try Data("notes".utf8).write(to: fixture.internalRoot.appendingPathComponent("notes.md"))

        await fixture.engine.syncNow()
        await fixture.engine.syncNow()
        try await waitUntil(timeout: 8) {
            let status = await fixture.engine.status()
            return status.state == .idle && status.pendingProjectCount == 0
                && FileManager.default.fileExists(atPath: fixture.externalRoot.appendingPathComponent("notes.md").path)
                && (try? Data(contentsOf: fixture.externalProject.appendingPathComponent("source.swift"))) == Data("changed content".utf8)
        }

        // With two runs at once, the second transfer follows the end of the first instead of its own planning.
        let seen = states.changes()
        let transfers = seen.indices.filter { seen[$0] == .transferring }
        XCTAssertGreaterThanOrEqual(transfers.count, 2)
        XCTAssertTrue(transfers.allSatisfy { $0 > 0 && seen[$0 - 1] == .planning }, "\(seen)")
    }

    func testFolderThatBecomesAProjectKeepsItsDriveCopy() async throws {
        let fixture = try await makeFixture()
        let tools = fixture.internalRoot.appendingPathComponent("tools", isDirectory: true)
        let driveCopy = fixture.externalRoot.appendingPathComponent("tools/run.sh")
        try writeFixture("run", to: tools.appendingPathComponent("run.sh"))
        await fixture.engine.start()
        await fixture.engine.syncNow()
        try await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: driveCopy.path) }
        try await waitUntil { await fixture.engine.status().state == .idle }

        try runGit(["init", "-q"], at: tools)
        await fixture.engine.noteEvents(side: .internal, relativePaths: ["tools/.git/HEAD"])
        try await waitUntil(timeout: 8) {
            await fixture.engine.projects().contains { $0.relativePath == "tools" && $0.state == .clean }
                && FileManager.default.fileExists(atPath: fixture.externalRoot.appendingPathComponent("tools/.git/HEAD").path)
        }

        XCTAssertEqual(try Data(contentsOf: driveCopy), Data("run".utf8))
        let retained = await fixture.store.loadSafetyRecords(pairID: fixture.pair.id).filter { $0.originalRelativePath.hasPrefix("tools") }
        XCTAssertEqual(retained, [])
    }

    func testBaselineSplitsAtTheNewProject() throws {
        let entry = DevBaselineEntry(signature: DevFileSignature(kind: .file, size: 1), lastVerifiedAt: Date(timeIntervalSince1970: 1))
        var baseline = DevBaseline(projectID: UUID(), entries: ["notes.md": entry, "tools": entry, "tools/run.sh": entry, "tools-old/run.sh": entry])
        baseline.excludedPaths = ["tools/local", "tools-old/local"]
        let childID = UUID()

        let split = try XCTUnwrap(DevSyncPairEngine.splitBaseline(baseline, at: "tools", for: childID))
        XCTAssertEqual(split.parent.projectID, baseline.projectID)
        XCTAssertEqual(Set(split.parent.entries.keys), ["notes.md", "tools-old/run.sh"])
        XCTAssertEqual(split.child.projectID, childID)
        XCTAssertEqual(Set(split.child.entries.keys), ["run.sh"])
        XCTAssertEqual(split.parent.excludedPaths, ["tools-old/local"])
        XCTAssertEqual(split.child.excludedPaths, ["local"])
        XCTAssertNil(DevSyncPairEngine.splitBaseline(baseline, at: "elsewhere", for: childID))
    }

    func testProjectFoundAfterSetupGetsADriveFolder() async throws {
        let fixture = try await makeFixture()
        let fresh = fixture.internalRoot.appendingPathComponent("fresh", isDirectory: true)
        try writeFixture("fresh", to: fresh.appendingPathComponent("main.swift"))
        try runGit(["init", "-q"], at: fresh)

        await fixture.engine.start()
        let found = await fixture.engine.projects().first { $0.relativePath == "fresh" }
        await fixture.engine.syncProject(try XCTUnwrap(found).id)

        try await waitUntil(timeout: 5) {
            (try? Data(contentsOf: fixture.externalRoot.appendingPathComponent("fresh/main.swift"))) == Data("fresh".utf8)
        }
    }

    func testKeptVersionCanBeRestoredAfterAnInterruptedRun() async throws {
        let fixture = try await makeFixture(configure: Self.ignoreFileEvents)
        let destination = fixture.externalProject.appendingPathComponent("source.swift")
        let safety = DevSafetyStore(pair: fixture.pair, stateStore: fixture.store)
        var operation = DevOperation(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            kind: .reconcile,
            state: .recoveryRequired,
            plan: DevSyncPlan(pairID: fixture.pair.id, projectID: fixture.project.id)
        )
        operation.safetyRecords = [try await safety.retainBeforeDelete(
            side: .external,
            fileURL: destination,
            relativePath: "app/source.swift",
            projectID: fixture.project.id,
            operationID: operation.id,
            retainDays: 30
        )]
        try await fixture.store.saveOperation(operation)
        try Data("half finished run".utf8).write(to: destination)

        await fixture.engine.start()
        let waiting = await fixture.engine.status().recoveryRecords
        XCTAssertEqual(waiting.map(\.originalRelativePath), ["app/source.swift"])

        try await waitUntil { await fixture.engine.status().state == .idle }
        try await fixture.engine.resolveRecovery(recordID: try XCTUnwrap(waiting.first).id, restore: true)

        XCTAssertEqual(try Data(contentsOf: destination), Data("source".utf8))
        let left = await fixture.engine.status().recoveryRecords
        XCTAssertEqual(left, [])
        let stored = await fixture.store.loadOperation(id: operation.id, pairID: fixture.pair.id)
        XCTAssertEqual(stored?.state, .failed)
        let replaced = await fixture.store.loadSafetyRecords(pairID: fixture.pair.id).first { $0.kind == .overwritten }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(replaced).safetyPath)), Data("half finished run".utf8))
    }

    func testUnchangedDatabaseFileIsNotWaitedForAndAPreviewKeepsThePairState() async throws {
        let fixture = try await makeFixture(configure: {
            Self.ignoreFileEvents(&$0)
            $0.timing.largeFileQuietSeconds = 5
        })
        let database = fixture.internalProject.appendingPathComponent("data.sqlite")
        try Data("rows".utf8).write(to: database)
        try FileManager.default.copyItem(at: database, to: fixture.externalProject.appendingPathComponent("data.sqlite"))
        let loaded = await fixture.store.loadBaseline(projectID: fixture.project.id, pairID: fixture.pair.id)
        var baseline = try XCTUnwrap(loaded)
        baseline.entries["data.sqlite"] = DevBaselineEntry(signature: try DevSnapshotScanner.signature(of: database, includeHash: true), lastVerifiedAt: Date())
        try await fixture.store.saveBaseline(baseline, pairID: fixture.pair.id)
        await fixture.engine.start()

        let started = Date()
        let preview = await fixture.engine.previewProject(fixture.project.id)

        XCTAssertNotNil(preview)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        let state = await fixture.engine.status().state
        XCTAssertEqual(state, .idle)
    }

    func testLargeTransferWaitsForPower() async throws {
        let fixture = try await makeFixture(onBattery: { true }, configure: {
            $0.power.largeTransfersRequirePower = true
            $0.performance.largeFileWarningBytes = 4
        })
        await fixture.engine.start()
        try Data("a large change".utf8).write(to: fixture.internalProject.appendingPathComponent("source.swift"))

        await fixture.engine.noteEvents(side: .internal, relativePaths: ["app/source.swift"])
        try await waitUntil { await fixture.engine.status().phaseDetail == "Waiting for power" }

        let operations = await fixture.store.loadOperations(pairID: fixture.pair.id, limit: 20)
        XCTAssertTrue(operations.isEmpty)
    }

    func testProgressIsThinnedOutOnlyDuringTheCopy() {
        let throttle = DevProgressThrottle()
        let start = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(throttle.passes(0.05, now: start))
        XCTAssertFalse(throttle.passes(0.3, now: start.addingTimeInterval(0.05)))
        XCTAssertTrue(throttle.passes(0.4, now: start.addingTimeInterval(0.2)))
        XCTAssertFalse(throttle.passes(0.5, now: start.addingTimeInterval(0.25)))
        XCTAssertTrue(throttle.passes(0.8, now: start.addingTimeInterval(0.26)))
        XCTAssertTrue(throttle.passes(1, now: start.addingTimeInterval(0.27)))
    }

    private func makeFixture(
        fixtureRoot: URL? = nil,
        name: String = UUID().uuidString,
        executable: URL = URL(fileURLWithPath: "/usr/bin/rsync"),
        gitRepository: Bool = false,
        externalVolumeIdentifier: String? = nil,
        availableCapacity: Int64? = nil,
        mode: DevSyncMode = .devOneWay,
        emit: @escaping @Sendable (DevSyncUpdate) -> Void = { _ in },
        lowPowerModeEnabled: @escaping @Sendable () -> Bool = { false },
        onBattery: @escaping @Sendable () -> Bool = { false },
        withMutationActivity: DevMutationActivity = .live,
        configure: (inout DevSyncConfiguration) -> Void = { _ in }
    ) async throws -> PairFixture {
        let root = fixtureRoot ?? temporaryRoot.appendingPathComponent(name, isDirectory: true)
        let internalRoot = root.appendingPathComponent("internal", isDirectory: true)
        let externalRoot = root.appendingPathComponent("external", isDirectory: true)
        let internalProject = internalRoot.appendingPathComponent("app", isDirectory: true)
        let externalProject = externalRoot.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: internalProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalProject, withIntermediateDirectories: true)
        try Data("// marker".utf8).write(to: internalProject.appendingPathComponent("Package.swift"))
        try Data("source".utf8).write(to: internalProject.appendingPathComponent("source.swift"))
        try FileManager.default.copyItem(at: internalProject.appendingPathComponent("Package.swift"), to: externalProject.appendingPathComponent("Package.swift"))
        try FileManager.default.copyItem(at: internalProject.appendingPathComponent("source.swift"), to: externalProject.appendingPathComponent("source.swift"))
        if gitRepository {
            try runGit(["init", "-q"], at: internalProject)
            try runGit(["init", "-q"], at: externalProject)
        }
        let identifier = try XCTUnwrap(DevSyncRoots.volumeIdentifier(for: internalRoot))
        var configuration = DevSyncConfiguration.default
        configuration.timing = .init(fseventsLatencySeconds: 0.01, quietPeriodSeconds: 0.05, minimumProjectIntervalSeconds: 0, continuousCheckpointSeconds: 0.1, largeFileQuietSeconds: 0, fullReconcileSeconds: 86_400)
        configuration.safety.minimumFreeSpaceReserveBytes = 0
        configure(&configuration)
        let pair = DevSyncPair(
            displayName: name,
            mode: mode,
            internalRoot: DevSyncRoot(bookmark: nil, path: internalRoot.path, volumeIdentifier: identifier, volumeName: "Test", fileSystemType: "apfs"),
            externalRoot: DevSyncRoot(bookmark: nil, path: externalRoot.path, volumeIdentifier: externalVolumeIdentifier ?? identifier, volumeName: "Test", fileSystemType: "apfs"),
            configuration: configuration,
            state: .idle,
            lastFullReconcileAt: Date(),
            lastSuccessAt: Date(),
            hasCompletedFirstRun: true
        )
        let kind: DevProjectKind = gitRepository ? .gitRepository : .nonGit
        let project = DevProject(pairID: pair.id, relativePath: "app", residency: .mirrored, kind: kind, explicitlyIncluded: true)
        let store = DevSyncStateStore(rootURL: root.appendingPathComponent("state", isDirectory: true))
        try await store.savePairs([pair])
        try await store.saveProjects([project], pairID: pair.id)
        let packageSignature = try DevSnapshotScanner.signature(of: internalProject.appendingPathComponent("Package.swift"), includeHash: true)
        let sourceSignature = try DevSnapshotScanner.signature(of: internalProject.appendingPathComponent("source.swift"), includeHash: true)
        let baseline = DevBaseline(projectID: project.id, timestampToleranceNanoseconds: 1_000_000_000, entries: [
            "Package.swift": DevBaselineEntry(signature: packageSignature, lastVerifiedAt: Date()),
            "source.swift": DevBaselineEntry(signature: sourceSignature, lastVerifiedAt: Date())
        ])
        try await store.saveBaseline(baseline, pairID: pair.id)
        let rsyncCapabilities = try await DevRsyncProbe.probe(executable: URL(fileURLWithPath: "/usr/bin/rsync"), selfTestDirectory: root)
        var internalVolume = DevVolumeProbe.probe(rootURL: internalRoot, probeDirectory: internalRoot)
        var externalVolume = DevVolumeProbe.probe(rootURL: externalRoot, probeDirectory: externalRoot)
        if let availableCapacity {
            internalVolume.availableCapacity = availableCapacity
            externalVolume.availableCapacity = availableCapacity
        }
        let capabilities = DevPairCapabilities(internalVolume: internalVolume, externalVolume: externalVolume, rsync: rsyncCapabilities, probedAt: Date())
        try await store.saveCapabilities(capabilities, pairID: pair.id)
        let engine = DevSyncPairEngine(
            pair: pair,
            stateStore: store,
            rsyncExecutable: executable,
            emit: emit,
            lowPowerModeEnabled: lowPowerModeEnabled,
            onBattery: onBattery,
            withMutationActivity: withMutationActivity
        )
        engines.append(engine)
        return PairFixture(pair: pair, project: project, internalRoot: internalRoot, externalRoot: externalRoot, internalProject: internalProject, externalProject: externalProject, store: store, engine: engine)
    }

    /// Real file events stay pending, so only what the test asks for runs.
    private static func ignoreFileEvents(_ configuration: inout DevSyncConfiguration) {
        configuration.timing.quietPeriodSeconds = 600
        configuration.timing.continuousCheckpointSeconds = 600
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for condition")
    }

    private func makeRsyncWrapper(delay: Double) throws -> URL {
        try makeRsyncWrapper(before: "sleep \(delay)")
    }

    private func makeRsyncWrapper(waitingFor file: URL) throws -> URL {
        try makeRsyncWrapper(before: "while [[ ! -e '\(file.path)' ]]; do sleep 0.02; done")
    }

    private func makeRsyncWrapper(before command: String) throws -> URL {
        let url = temporaryRoot.appendingPathComponent("rsync-\(UUID().uuidString)")
        try Data("#!/bin/zsh\n\(command)\nexec /usr/bin/rsync \"$@\"\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func commitTrackedFixture(at project: URL) throws {
        try Data("tracked".utf8).write(to: project.appendingPathComponent("tracked.swift"))
        try runGit(["add", "tracked.swift"], at: project)
        try runGit([
            "-c", "user.name=Dev Sync",
            "-c", "user.email=devsync@example.com",
            "commit", "-q", "-m", "tracked"
        ], at: project)
    }

    private func replaceExternalRepositoryWithClone(_ fixture: PairFixture) throws {
        try FileManager.default.removeItem(at: fixture.externalProject)
        try runGit(["clone", "-q", fixture.internalProject.path, fixture.externalProject.path], at: fixture.externalRoot)
        try runGit(["remote", "remove", "origin"], at: fixture.externalProject)
        try FileManager.default.removeItem(at: fixture.externalProject.appendingPathComponent("tracked.swift"))
        try FileManager.default.copyItem(
            at: fixture.internalProject.appendingPathComponent("Package.swift"),
            to: fixture.externalProject.appendingPathComponent("Package.swift")
        )
        try FileManager.default.copyItem(
            at: fixture.internalProject.appendingPathComponent("source.swift"),
            to: fixture.externalProject.appendingPathComponent("source.swift")
        )
    }

    private func addIgnoredFixtureFiles(at project: URL) throws {
        try Data(".gitignore\nsecrets/\n*.log\n.env.local\nnode_modules/\n".utf8)
            .write(to: project.appendingPathComponent(".gitignore"))
        try Data("untracked".utf8).write(to: project.appendingPathComponent("untracked.swift"))
        try Data("local".utf8).write(to: project.appendingPathComponent(".env.local"))
        try writeFixture("token", to: project.appendingPathComponent("secrets/token.txt"))
        try writeFixture("nested local", to: project.appendingPathComponent("secrets/.env.local"))
        try writeFixture("log", to: project.appendingPathComponent("app.log"))
        try writeFixture("module", to: project.appendingPathComponent("node_modules/x"))
    }

    private func writeFixture(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func entrySize(_ url: URL) throws -> Int64 {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        return value?.int64Value ?? 0
    }

    private func runGit(_ arguments: [String], at directory: URL) throws {
        let process = Process()
        process.executableURL = try XCTUnwrap(DevGit.executable)
        process.arguments = ["-C", directory.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func measureGate(_ key: String, meter: ConcurrencyMeter) async {
        await DevVolumeMutationGate.shared.acquire(key)
        await meter.enter()
        try? await Task.sleep(for: .milliseconds(100))
        await meter.leave()
        await DevVolumeMutationGate.shared.release(key)
    }
}

private struct PairFixture {
    var pair: DevSyncPair
    var project: DevProject
    var internalRoot: URL
    var externalRoot: URL
    var internalProject: URL
    var externalProject: URL
    var store: DevSyncStateStore
    var engine: DevSyncPairEngine
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DevSyncPairState] = []

    func append(_ state: DevSyncPairState) {
        lock.withLock { if values.last != state { values.append(state) } }
    }

    func changes() -> [DevSyncPairState] { lock.withLock { values } }
}

private actor ConcurrencyMeter {
    private var current = 0
    private var maximumValue = 0

    func enter() {
        current += 1
        maximumValue = max(maximumValue, current)
    }

    func leave() {
        current -= 1
    }

    func maximum() -> Int { maximumValue }
}

private actor ActivityMeter {
    private var begun = 0
    private var ended = 0
    private var active = 0

    func begin() {
        begun += 1
        active += 1
    }

    func end() {
        ended += 1
        active -= 1
    }

    func counts() -> (begun: Int, ended: Int, active: Int) {
        (begun, ended, active)
    }
}
