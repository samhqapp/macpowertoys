import XCTest
@testable import powertoys

final class DevSyncOperationRunnerTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("devsync-operation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryRoot)
    }

    func testScenario47SourceChangeAfterPlanningRequeuesWithoutBaselineCommit() async throws {
        let fixture = try await makeFixture()
        let relativePath = "source.swift"
        let stablePath = "stable.swift"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        let stableURL = fixture.internalProject.appendingPathComponent(stablePath)
        try Data("before".utf8).write(to: sourceURL)
        try Data("stable".utf8).write(to: stableURL)
        let plannedSignature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: true)
        let stableSignature = try DevSnapshotScanner.signature(of: stableURL, includeHash: true)
        let plan = DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [
                copyAction(fixture: fixture, relativePath: relativePath, signature: plannedSignature),
                copyAction(fixture: fixture, relativePath: stablePath, signature: stableSignature)
            ],
            manifestToExternal: [relativePath, stablePath]
        )
        let runner = DevOperationRunner(context: fixture.context)
        let changed = LockedFlag()

        let outcome = await runner.run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan)
        ) { _, _ in
            guard changed.take() else { return }
            try? Data("after-transfer".utf8).write(to: sourceURL)
        }

        XCTAssertEqual(outcome.committedPaths, [stablePath])
        XCTAssertEqual(outcome.requeuedPaths, [relativePath])
        let baseline = await fixture.stateStore.loadBaseline(projectID: fixture.project.id, pairID: fixture.pair.id)
        XCTAssertNil(baseline?.entries[relativePath])
        XCTAssertEqual(baseline?.entries[stablePath]?.signature.contentHash, stableSignature.contentHash)
    }

    func testLegacyParentFirstDeleteCommitsOneCompleteHistoryTree() async throws {
        let fixture = try await makeFixture()
        let root = fixture.externalProject.appendingPathComponent("dir/sub")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("saved".utf8).write(to: root.appendingPathComponent("file"))
        var baseline = DevBaseline(projectID: fixture.project.id)
        var plan = DevSyncPlan(pairID: fixture.pair.id, projectID: fixture.project.id)
        for path in ["dir", "dir/sub", "dir/sub/file"] {
            let signature = try DevSnapshotScanner.signature(of: fixture.externalProject.appendingPathComponent(path), includeHash: false)
            baseline.entries[path] = DevBaselineEntry(signature: signature, lastVerifiedAt: Date())
            let stage = stageAction(fixture, relativePath: path, signature: signature)
            plan.actions.append(stage)
            plan.actions.append(DevSyncAction(kind: .deletePath, destinationSide: .external, relativePath: path, preconditions: stage.preconditions, reason: "Delete"))
        }
        let outcome = await DevOperationRunner(context: fixture.context).run(plan: plan, kind: .reconcile, baseline: baseline,
            plannerOutput: plannerOutput(plan: plan), progress: { _, _ in })
        XCTAssertEqual(outcome.operation.state, .committed)
        XCTAssertTrue(outcome.requeuedPaths.isEmpty)
        XCTAssertEqual(outcome.baseline?.entries.count, 0)
        let records = await fixture.stateStore.loadSafetyRecords(pairID: fixture.pair.id)
        XCTAssertEqual(records.count, 1)
        let saved = URL(fileURLWithPath: try XCTUnwrap(records.first).safetyPath).appendingPathComponent("sub/file")
        XCTAssertEqual(try Data(contentsOf: saved), Data("saved".utf8))
    }

    func testScenario31DeletionStagesDeletesAndClearsLegacyTombstone() async throws {
        let fixture = try await makeFixture()
        let relativePath = "old.swift"
        let externalURL = fixture.externalProject.appendingPathComponent(relativePath)
        try Data("old".utf8).write(to: externalURL)
        let signature = try DevSnapshotScanner.signature(of: externalURL, includeHash: true)
        let baseline = DevBaseline(
            projectID: fixture.project.id,
            entries: [relativePath: DevBaselineEntry(signature: signature, lastVerifiedAt: Date())]
        )
        try await fixture.stateStore.saveBaseline(baseline, pairID: fixture.pair.id)
        let preconditions = DevActionPreconditions(
            expectedSourceSignature: signature,
            expectedDestinationSignature: signature,
            expectDestinationAbsent: false,
            expectedVolumeIdentifier: fixture.pair.externalRoot.volumeIdentifier,
            expectedProjectFingerprint: nil,
            expectedParentKind: .directory,
            requiredFreeBytes: 0,
            policySchemaVersion: fixture.pair.configuration.policySchemaVersion
        )
        let plan = DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [
                DevSyncAction(kind: .stageExistingVersion, destinationSide: .external, relativePath: relativePath, preconditions: preconditions, reason: "Retain"),
                DevSyncAction(kind: .deletePath, destinationSide: .external, relativePath: relativePath, preconditions: preconditions, reason: "Delete")
            ]
        )
        let tombstone = DevTombstone(
            projectID: fixture.project.id,
            relativePath: relativePath,
            deletedFromSide: .internal,
            baselineSignature: signature,
            createdAt: Date(),
            observedInternal: true,
            observedExternal: false,
            expiresAt: Date().addingTimeInterval(86_400)
        )
        var output = plannerOutput(plan: plan)
        output.newTombstones = [tombstone]
        try await fixture.stateStore.saveTombstones([tombstone], pairID: fixture.pair.id)

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: baseline,
            plannerOutput: output,
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.committedPaths, [relativePath])
        XCTAssertFalse(FileManager.default.fileExists(atPath: externalURL.path))
        XCTAssertNil(outcome.baseline?.entries[relativePath])
        let storedTombstones = await fixture.stateStore.loadTombstones(pairID: fixture.pair.id)
        XCTAssertTrue(storedTombstones.isEmpty)
        let records = await fixture.stateStore.loadSafetyRecords(pairID: fixture.pair.id)
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: records[0].safetyPath))
    }

    func testScenario77Exit23CommitsNothingUnverified() async throws {
        var fixture = try await makeFixture()
        let relativePath = "partial.swift"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        try Data("partial".utf8).write(to: sourceURL)
        let signature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: true)
        let executable = try makeScript("exit 23")
        fixture.context.rsyncExecutable = executable
        let plan = copyPlan(fixture: fixture, relativePath: relativePath, signature: signature)

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .failed)
        XCTAssertEqual(outcome.committedPaths, [])
        XCTAssertEqual(outcome.requeuedPaths, [relativePath])
        let baseline = await awaitBaseline(fixture)
        XCTAssertNil(baseline)
    }

    func testSymlinkedDestinationParentIsRejectedBeforeAnyWrite() async throws {
        let fixture = try await makeFixture()
        let outside = temporaryRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.internalProject.appendingPathComponent("linked"), withIntermediateDirectories: true)
        let sourceURL = fixture.internalProject.appendingPathComponent("linked/file.txt")
        try Data("payload".utf8).write(to: sourceURL)
        try FileManager.default.createSymbolicLink(atPath: fixture.externalProject.appendingPathComponent("linked").path, withDestinationPath: outside.path)
        let sourceSignature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: false)
        let plan = DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [copyAction(fixture: fixture, relativePath: "linked/file.txt", signature: sourceSignature, destinationSignature: nil)],
            manifestToExternal: ["linked/file.txt"]
        )

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .failed)
        XCTAssertTrue(outcome.error?.contains("unsafe action") == true, outcome.error ?? "nil")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("file.txt").path))
        XCTAssertFalse(DevRelativePath.isSafe("../escape.txt"))
        XCTAssertFalse(DevRelativePath.isSafe("/etc/passwd"))
    }

    func testScenario77DanglingSymlinkPartialCommitsVerifiedLink() async throws {
        let fixture = try await makeFixture()
        let relativePath = "dangling-link"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        let destinationURL = fixture.externalProject.appendingPathComponent(relativePath)
        try FileManager.default.createSymbolicLink(atPath: sourceURL.path, withDestinationPath: "missing-target")
        try FileManager.default.createSymbolicLink(atPath: destinationURL.path, withDestinationPath: "missing-target")
        let sourceSignature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: false)
        let destinationSignature = try DevSnapshotScanner.signature(of: destinationURL, includeHash: false)
        let plan = DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [
                copyAction(
                    fixture: fixture,
                    relativePath: relativePath,
                    signature: sourceSignature,
                    destinationSignature: destinationSignature
                )
            ],
            manifestToExternal: [relativePath]
        )

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.rsyncExitCode, 23)
        XCTAssertEqual(outcome.operation.state, .committed)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.committedPaths, [relativePath])
        XCTAssertEqual(outcome.requeuedPaths, [])
        let baseline = await awaitBaseline(fixture)
        XCTAssertEqual(baseline?.entries[relativePath]?.signature.symlinkTarget, "missing-target")
    }

    func testScenario77MissingSourceAfterValidationStaysPartial() async throws {
        let fixture = try await makeFixture()
        let relativePath = "missing.swift"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        try Data("vanishes".utf8).write(to: sourceURL)
        let signature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: true)
        let plan = copyPlan(fixture: fixture, relativePath: relativePath, signature: signature)
        let runner = DevOperationRunner(context: fixture.context) { step in
            if step == .validatePreconditions {
                try FileManager.default.removeItem(at: sourceURL)
            }
        }

        let outcome = await runner.run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.rsyncExitCode, 23)
        XCTAssertEqual(outcome.operation.state, .failed)
        XCTAssertEqual(outcome.requeuedPaths, [relativePath])
        XCTAssertTrue(outcome.error?.contains("partial") == true)
        let baseline = await awaitBaseline(fixture)
        XCTAssertNil(baseline)
    }

    func testScenario87CancelMidTransferKeepsDirtyState() async throws {
        var fixture = try await makeFixture()
        let relativePath = "slow.swift"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        try Data("slow".utf8).write(to: sourceURL)
        let signature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: true)
        fixture.context.rsyncExecutable = try makeScript("sleep 10\nexit 0")
        let plan = copyPlan(fixture: fixture, relativePath: relativePath, signature: signature)
        let runner = DevOperationRunner(context: fixture.context)
        let task = Task {
            await runner.run(
                plan: plan,
                kind: .reconcile,
                baseline: nil,
                plannerOutput: plannerOutput(plan: plan),
                progress: { _, _ in }
            )
        }
        try await Task.sleep(for: .milliseconds(150))
        await runner.cancel()
        let outcome = await task.value

        XCTAssertEqual(outcome.operation.state, .cancelled)
        XCTAssertEqual(outcome.requeuedPaths, [relativePath])
        let baseline = await awaitBaseline(fixture)
        XCTAssertNil(baseline)
    }

    func testScenario79RecoveryReturnsCommitForVerifiedDestination() async throws {
        let fixture = try await makeFixture()
        let relativePath = "verified.swift"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        let destinationURL = fixture.externalProject.appendingPathComponent(relativePath)
        try Data("verified".utf8).write(to: sourceURL)
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        let signature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: true)
        let plan = copyPlan(fixture: fixture, relativePath: relativePath, signature: signature)
        let operation = DevOperation(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            kind: .reconcile,
            state: .transferComplete,
            plan: plan
        )

        let decision = await DevRecovery.recover(operation: operation, context: fixture.context)

        XCTAssertEqual(decision, .commitVerified([relativePath]))
    }

    func testScenario80RecoveryRollsSafetyMoveBackWhenDestinationIsMissing() async throws {
        let fixture = try await makeFixture()
        let relativePath = "restore.swift"
        let destinationURL = fixture.externalProject.appendingPathComponent(relativePath)
        try Data("restore".utf8).write(to: destinationURL)
        let operationID = UUID()
        let record = try await fixture.context.safetyStore.retainBeforeDelete(
            side: .external,
            fileURL: destinationURL,
            relativePath: "app/\(relativePath)",
            projectID: fixture.project.id,
            operationID: operationID,
            retainDays: 30
        )
        let operation = DevOperation(
            id: operationID,
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            kind: .reconcile,
            state: .safetyPrepared,
            plan: DevSyncPlan(pairID: fixture.pair.id, projectID: fixture.project.id),
            safetyRecords: [record]
        )

        let decision = await DevRecovery.recover(operation: operation, context: fixture.context)

        XCTAssertEqual(decision, .rollbackSafety)
        XCTAssertEqual(try Data(contentsOf: destinationURL), Data("restore".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.safetyPath))
    }

    func testRenamedFolderWithAChangedChildIsMovedBeforeTheChildIsReplaced() async throws {
        let fixture = try await makeFixture()
        let plan = try renamedFolderPlan(fixture)

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .committed, outcome.error ?? "")
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("new/a.txt")), Data("after".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("new/b.txt")), Data("same".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.externalProject.appendingPathComponent("old").path))
        XCTAssertEqual(outcome.operation.safetyRecords.map(\.kind), [.deleted, .overwritten])
    }

    func testFailedTransferPutsRenamedAndReplacedFilesBack() async throws {
        var fixture = try await makeFixture()
        fixture.context.rsyncExecutable = try makeScript("exit 255")
        let plan = try renamedFolderPlan(fixture)

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .recoveryRequired)
        XCTAssertEqual(outcome.operation.safetyRecords, [])
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("old/a.txt")), Data("before".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("old/b.txt")), Data("same".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.externalProject.appendingPathComponent("new").path))
        let decision = await DevRecovery.recover(operation: outcome.operation, context: fixture.context)
        XCTAssertEqual(decision, .replan)
    }

    func testCancelledRunPutsStagedFileBackWithItsPermissions() async throws {
        var fixture = try await makeFixture()
        let relativePath = "slow.sh"
        let externalURL = fixture.externalProject.appendingPathComponent(relativePath)
        try Data("new".utf8).write(to: fixture.internalProject.appendingPathComponent(relativePath))
        try Data("old".utf8).write(to: externalURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: externalURL.path)
        let started = temporaryRoot.appendingPathComponent("started")
        fixture.context.rsyncExecutable = try makeScript("touch '\(started.path)'\nsleep 10")
        let plan = try replacePlan(fixture, relativePath: relativePath)
        let runner = DevOperationRunner(context: fixture.context)
        let output = plannerOutput(plan: plan)
        let task = Task {
            await runner.run(plan: plan, kind: .reconcile, baseline: nil, plannerOutput: output, progress: { _, _ in })
        }
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: started.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: externalURL.path))
        await runner.cancel()
        let outcome = await task.value

        XCTAssertEqual(outcome.operation.state, .cancelled)
        XCTAssertEqual(outcome.operation.safetyRecords, [])
        XCTAssertEqual(try Data(contentsOf: externalURL), Data("old".utf8))
        let attributes = try FileManager.default.attributesOfItem(atPath: externalURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        let records = await fixture.stateStore.loadSafetyRecords(pairID: fixture.pair.id)
        XCTAssertEqual(records, [])
    }

    func testCancelBeforeTheTransferStartsStillStopsTheRun() async throws {
        let fixture = try await makeFixture()
        let relativePath = "file.txt"
        try Data("new".utf8).write(to: fixture.internalProject.appendingPathComponent(relativePath))
        try Data("old".utf8).write(to: fixture.externalProject.appendingPathComponent(relativePath))
        let plan = try replacePlan(fixture, relativePath: relativePath)
        let runner = DevOperationRunner(context: fixture.context)
        await runner.cancel()

        let outcome = await runner.run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .cancelled)
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent(relativePath)), Data("old".utf8))
    }

    func testChangedSymbolicLinkIsReplaced() async throws {
        let fixture = try await makeFixture()
        let relativePath = "current"
        for (project, target) in [(fixture.internalProject, "v2"), (fixture.externalProject, "v1")] {
            for version in ["v1", "v2"] {
                try Data(version.utf8).write(to: project.appendingPathComponent(version))
            }
            try FileManager.default.createSymbolicLink(
                atPath: project.appendingPathComponent(relativePath).path,
                withDestinationPath: target
            )
        }
        let plan = try replacePlan(fixture, relativePath: relativePath)

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .committed, outcome.error ?? "")
        let link = fixture.externalProject.appendingPathComponent(relativePath).path
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), "v2")
        XCTAssertEqual(try Data(contentsOf: fixture.externalProject.appendingPathComponent("v1")), Data("v1".utf8))
    }

    func testOwnWritesAreExpectedUnderTheirPathOnTheDrive() async throws {
        let fixture = try await makeFixture()
        let relativePath = "file.txt"
        let sourceURL = fixture.internalProject.appendingPathComponent(relativePath)
        try Data("content".utf8).write(to: sourceURL)
        let signature = try DevSnapshotScanner.signature(of: sourceURL, includeHash: true)
        let plan = copyPlan(fixture: fixture, relativePath: relativePath, signature: signature)

        let outcome = await DevOperationRunner(context: fixture.context).run(
            plan: plan,
            kind: .reconcile,
            baseline: nil,
            plannerOutput: plannerOutput(plan: plan),
            progress: { _, _ in }
        )

        XCTAssertEqual(outcome.operation.state, .committed)
        let written = try DevSnapshotScanner.signature(of: fixture.externalProject.appendingPathComponent(relativePath), includeHash: false)
        let consumed = await fixture.context.ledger.consume(
            side: .external,
            relativePath: "app/\(relativePath)",
            actual: written,
            toleranceNanoseconds: fixture.context.capabilities.timestampToleranceNanoseconds
        )
        XCTAssertTrue(consumed)
    }

    func testRecoveryKeepsAnOperationOpenOnlyWhileTheCopiesDiffer() async throws {
        let fixture = try await makeFixture()
        let relativePath = "replaced.txt"
        let internalURL = fixture.internalProject.appendingPathComponent(relativePath)
        let externalURL = fixture.externalProject.appendingPathComponent(relativePath)
        try Data("old".utf8).write(to: externalURL)
        let operationID = UUID()
        let record = try await fixture.context.safetyStore.retainBeforeDelete(
            side: .external,
            fileURL: externalURL,
            relativePath: "app/\(relativePath)",
            projectID: fixture.project.id,
            operationID: operationID,
            retainDays: 30
        )
        try Data("unknown".utf8).write(to: externalURL)
        try Data("new".utf8).write(to: internalURL)
        let operation = DevOperation(
            id: operationID,
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            kind: .reconcile,
            state: .transferRunning,
            plan: DevSyncPlan(pairID: fixture.pair.id, projectID: fixture.project.id),
            safetyRecords: [record]
        )

        guard case .leaveForUser = await DevRecovery.recover(operation: operation, context: fixture.context) else {
            return XCTFail("Expected the user to decide")
        }
        let stored = await fixture.stateStore.loadOperation(id: operationID, pairID: fixture.pair.id)
        XCTAssertEqual(stored?.state, .recoveryRequired)
        XCTAssertEqual(stored?.safetyRecords.map(\.id), [record.id])
        XCTAssertEqual(try Data(contentsOf: externalURL), Data("unknown".utf8))

        try FileManager.default.removeItem(at: externalURL)
        try FileManager.default.copyItem(at: internalURL, to: externalURL)
        let decision = await DevRecovery.recover(operation: operation, context: fixture.context)
        XCTAssertEqual(decision, .rollbackSafety)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.safetyPath))
    }

    /// The Mac renamed `old` to `new` and changed `a.txt` inside it; the drive still has the old folder.
    private func renamedFolderPlan(_ fixture: Fixture) throws -> DevSyncPlan {
        let oldFolder = fixture.externalProject.appendingPathComponent("old", isDirectory: true)
        let newFolder = fixture.internalProject.appendingPathComponent("new", isDirectory: true)
        for folder in [oldFolder, newFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("same".utf8).write(to: folder.appendingPathComponent("b.txt"))
        }
        try Data("before".utf8).write(to: oldFolder.appendingPathComponent("a.txt"))
        try Data("after".utf8).write(to: newFolder.appendingPathComponent("a.txt"))
        let folderSignature = try DevSnapshotScanner.signature(of: oldFolder, includeHash: false)
        let before = try DevSnapshotScanner.signature(of: oldFolder.appendingPathComponent("a.txt"), includeHash: true)
        let after = try DevSnapshotScanner.signature(of: newFolder.appendingPathComponent("a.txt"), includeHash: true)
        var move = stageAction(fixture, relativePath: "old", signature: folderSignature)
        move.kind = .movePath
        move.destinationRelativePath = "new"
        return DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [
                stageAction(fixture, relativePath: "old", signature: folderSignature),
                move,
                stageAction(fixture, relativePath: "new/a.txt", signature: before),
                copyAction(fixture: fixture, relativePath: "new/a.txt", signature: after, destinationSignature: before)
            ],
            manifestToExternal: ["new/a.txt"]
        )
    }

    private func replacePlan(_ fixture: Fixture, relativePath: String) throws -> DevSyncPlan {
        let source = try DevSnapshotScanner.signature(of: fixture.internalProject.appendingPathComponent(relativePath), includeHash: true)
        let destination = try DevSnapshotScanner.signature(of: fixture.externalProject.appendingPathComponent(relativePath), includeHash: true)
        return DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [
                stageAction(fixture, relativePath: relativePath, signature: destination),
                copyAction(fixture: fixture, relativePath: relativePath, signature: source, destinationSignature: destination)
            ],
            manifestToExternal: [relativePath]
        )
    }

    private func stageAction(_ fixture: Fixture, relativePath: String, signature: DevFileSignature) -> DevSyncAction {
        DevSyncAction(
            kind: .stageExistingVersion,
            destinationSide: .external,
            relativePath: relativePath,
            preconditions: DevActionPreconditions(
                expectedSourceSignature: signature,
                expectedDestinationSignature: signature,
                expectDestinationAbsent: false,
                expectedVolumeIdentifier: fixture.pair.externalRoot.volumeIdentifier,
                expectedProjectFingerprint: nil,
                expectedParentKind: .directory,
                requiredFreeBytes: 0,
                policySchemaVersion: fixture.pair.configuration.policySchemaVersion
            ),
            reason: "Keep the earlier version"
        )
    }

    private func makeFixture() async throws -> Fixture {
        let internalRoot = temporaryRoot.appendingPathComponent("internal", isDirectory: true)
        let externalRoot = temporaryRoot.appendingPathComponent("external", isDirectory: true)
        let stateRoot = temporaryRoot.appendingPathComponent("state", isDirectory: true)
        let internalProject = internalRoot.appendingPathComponent("app", isDirectory: true)
        let externalProject = externalRoot.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: internalProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalProject, withIntermediateDirectories: true)
        let volumeIdentifier = try XCTUnwrap(DevSyncRoots.volumeIdentifier(for: internalRoot))
        let pair = DevSyncPair(
            displayName: "Test",
            mode: .devOneWay,
            internalRoot: DevSyncRoot(bookmark: nil, path: internalRoot.path, volumeIdentifier: volumeIdentifier, volumeName: "Test", fileSystemType: "apfs"),
            externalRoot: DevSyncRoot(bookmark: nil, path: externalRoot.path, volumeIdentifier: volumeIdentifier, volumeName: "Test", fileSystemType: "apfs"),
            state: .idle
        )
        let project = DevProject(pairID: pair.id, relativePath: "app", residency: .mirrored, kind: .nonGit)
        let stateStore = DevSyncStateStore(rootURL: stateRoot)
        let safetyStore = DevSafetyStore(pair: pair, stateStore: stateStore)
        let linkManager = DevManagedLinkManager(pair: pair, stateStore: stateStore)
        let rsync = URL(fileURLWithPath: "/usr/bin/rsync")
        let rsyncCapabilities = try await DevRsyncProbe.probe(executable: rsync, selfTestDirectory: temporaryRoot)
        let volume = DevVolumeCapabilities(
            volumeIdentifier: volumeIdentifier,
            volumeName: "Test",
            mountPath: temporaryRoot.path,
            fileSystemType: "apfs",
            isReadOnly: false,
            isRemovable: false,
            isLocal: true,
            isEncrypted: true,
            availableCapacity: Int64.max / 4,
            totalCapacity: Int64.max / 2,
            isCaseSensitive: false,
            isCasePreserving: true,
            supportsSymbolicLinks: true,
            supportsHardLinks: true,
            supportsUnixPermissions: true,
            supportsExtendedAttributes: true,
            supportsCreationTimes: true,
            supportsPersistentIdentifiers: true,
            timestampResolutionNanoseconds: 1_000_000_000,
            maximumPathComponentLength: 255,
            probedAt: Date(),
            fidelity: .full,
            fidelityNotes: []
        )
        let capabilities = DevPairCapabilities(internalVolume: volume, externalVolume: volume, rsync: rsyncCapabilities, probedAt: Date())
        let context = DevOperationContext(
            pair: pair,
            project: project,
            internalRoot: internalRoot,
            externalRoot: externalRoot,
            capabilities: capabilities,
            rsyncExecutable: rsync,
            stateStore: stateStore,
            safetyStore: safetyStore,
            linkManager: linkManager,
            ledger: DevSelfEventLedger(),
            policy: nil,
            gitDirectoryRelativePath: nil
        )
        return Fixture(
            pair: pair,
            project: project,
            internalProject: internalProject,
            externalProject: externalProject,
            stateStore: stateStore,
            context: context
        )
    }

    private func copyPlan(fixture: Fixture, relativePath: String, signature: DevFileSignature) -> DevSyncPlan {
        let action = copyAction(fixture: fixture, relativePath: relativePath, signature: signature)
        return DevSyncPlan(
            pairID: fixture.pair.id,
            projectID: fixture.project.id,
            actions: [action],
            manifestToExternal: [relativePath]
        )
    }

    private func copyAction(
        fixture: Fixture,
        relativePath: String,
        signature: DevFileSignature,
        destinationSignature: DevFileSignature? = nil
    ) -> DevSyncAction {
        DevSyncAction(
            kind: .copyPath,
            destinationSide: .external,
            relativePath: relativePath,
            bytes: Int64(signature.size ?? 0),
            preconditions: DevActionPreconditions(
                expectedSourceSignature: signature,
                expectedDestinationSignature: destinationSignature,
                expectDestinationAbsent: destinationSignature == nil,
                expectedVolumeIdentifier: fixture.pair.externalRoot.volumeIdentifier,
                expectedProjectFingerprint: nil,
                expectedParentKind: .directory,
                requiredFreeBytes: Int64(signature.size ?? 0),
                policySchemaVersion: fixture.pair.configuration.policySchemaVersion
            ),
            reason: "Copy test file"
        )
    }

    private func awaitBaseline(_ fixture: Fixture) async -> DevBaseline? {
        await fixture.stateStore.loadBaseline(projectID: fixture.project.id, pairID: fixture.pair.id)
    }

    private func makeScript(_ body: String) throws -> URL {
        let url = temporaryRoot.appendingPathComponent("rsync-\(UUID().uuidString)")
        try Data("#!/bin/zsh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func plannerOutput(plan: DevSyncPlan) -> DevPlannerOutput {
        DevPlannerOutput(
            plan: plan,
            newConflicts: [],
            newTombstones: [],
            driftPaths: [],
            externalOnlyPaths: [],
            needsHashes: [],
            projectState: .clean,
            warnings: []
        )
    }
}

private struct Fixture {
    var pair: DevSyncPair
    var project: DevProject
    var internalProject: URL
    var externalProject: URL
    var stateStore: DevSyncStateStore
    var context: DevOperationContext
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true

    func take() -> Bool {
        lock.withLock {
            defer { value = false }
            return value
        }
    }
}
