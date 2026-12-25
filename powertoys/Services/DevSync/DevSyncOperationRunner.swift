import Darwin
import Foundation

nonisolated struct DevOperationContext: Sendable {
    var pair: DevSyncPair
    var project: DevProject?
    var internalRoot: URL
    var externalRoot: URL
    var capabilities: DevPairCapabilities
    var rsyncExecutable: URL
    var stateStore: DevSyncStateStore
    var safetyStore: DevSafetyStore
    var linkManager: DevManagedLinkManager
    var ledger: DevSelfEventLedger
    var policy: DevFilePolicyEngine?
    var gitDirectoryRelativePath: String?
}

nonisolated struct DevOperationOutcome: Equatable, Sendable {
    var operation: DevOperation
    var committedPaths: [String]
    var requeuedPaths: [String]
    var deferredPaths: [String]
    var baseline: DevBaseline?
    var tombstones: [DevTombstone]
    var conflicts: [DevConflict]
    var bytesWritten: Int64
    var projectState: DevProjectState
    var error: String?
}

nonisolated enum DevRecoveryDecision: Equatable, Sendable {
    case commitVerified([String])
    case rollbackSafety
    case replan
    case leaveForUser(String)
}

nonisolated enum DevOperationRunnerStep: Int, CaseIterable, Sendable {
    case resolveRoots = 1
    case validatePreconditions
    case preflight
    case persistPlan
    case prepareSafety
    case startTransfer
    case monitorEvents
    case readTransferResult
    case verifyDestination
    case verifySourceStability
    case applyNonTransferActions
    case commitBaseline
    case markCommitted
    case clearDirtyGeneration
    case retentionCleanup
}

nonisolated enum DevOperationRunnerError: LocalizedError, Sendable {
    case rootUnavailable
    case identityMismatch
    case invalidAction(String)
    case preconditionChanged(String)
    case notEnoughSpace(required: Int64, available: Int64, reserve: Int64)
    case readOnlyVolume
    case transferFailed(DevRsyncExitClass)
    case verificationFailed
    case keptVersionMissing

    var errorDescription: String? {
        switch self {
        case .keptVersionMissing: "The kept version could not be put back."
        case .rootUnavailable: "A Dev Sync root is unavailable."
        case .identityMismatch: "Wrong drive."
        case .invalidAction(let reason): "The plan contains an unsafe action (\(reason))."
        case .preconditionChanged: "A planned path changed before the operation started."
        case .notEnoughSpace(let required, let available, let reserve):
            "Not enough space. \(ByteCountFormatter.string(fromByteCount: max(0, required - available), countStyle: .file)) more is required after the \(ByteCountFormatter.string(fromByteCount: reserve, countStyle: .file)) reserve."
        case .readOnlyVolume: "The destination volume is read-only."
        case .transferFailed(let exitClass): "rsync ended with \(exitClass.rawValue)."
        case .verificationFailed: "Transferred paths did not verify."
        }
    }
}

actor DevOperationRunner {
    private let context: DevOperationContext
    private let afterStep: @Sendable (DevOperationRunnerStep) throws -> Void
    private var activeTransfer: DevRsyncTransfer?
    private var cancellationRequested = false

    init(
        context: DevOperationContext,
        afterStep: @escaping @Sendable (DevOperationRunnerStep) throws -> Void = { _ in }
    ) {
        self.context = context
        self.afterStep = afterStep
    }

    func run(
        plan: DevSyncPlan,
        kind: DevOperationKind,
        baseline: DevBaseline?,
        plannerOutput: DevPlannerOutput,
        progress: @escaping @Sendable (Double, String?) -> Void
    ) async -> DevOperationOutcome {
        var plan = plan
        plan.collapseFolderDeletes()
        var operation = DevOperation(
            pairID: context.pair.id,
            projectID: context.project?.id ?? plan.projectID,
            kind: kind,
            plan: plan,
            bytesPlanned: plan.actions.reduce(0) { $0 + max(0, $1.bytes) }
        )
        var currentBaseline = baseline
        var conflicts = plannerOutput.newConflicts
        var safetyRecords: [DevSafetyRecord] = []
        var verified: [String: DevFileSignature] = [:]
        var deletedPaths: [String] = []
        var deferredPaths: [String] = []
        var requeuedPaths: [String] = []
        var bytesWritten: Int64 = 0
        var mutationStarted = false

        do {
            try await validateRoots()
            try afterStep(.resolveRoots)
            try await validate(plan: plan)
            try afterStep(.validatePreconditions)
            try await preflight(plan: plan)
            try afterStep(.preflight)
            try await persist(&operation, state: .planned)
            mutationStarted = plan.hasMutations
            try afterStep(.persistPlan)
            progress(0.05, "Preparing safety copies")

            try await prepareSafety(
                plan: plan,
                operation: &operation,
                records: &safetyRecords,
                conflicts: &conflicts
            )
            try await persist(&operation, state: .safetyPrepared)
            try afterStep(.prepareSafety)

            let transferResults = try await runTransfers(
                plan: plan,
                operation: &operation,
                deferredPaths: &deferredPaths,
                progress: progress
            )
            try await persist(&operation, state: .transferComplete)
            try afterStep(.readTransferResult)
            let exitClasses = transferResults.map(\.exitClass)

            if cancellationRequested || exitClasses.contains(.cancelled) {
                requeuedPaths = mutationPaths(in: plan)
                return await finishFailure(
                    operation: &operation,
                    state: .cancelled,
                    baseline: currentBaseline,
                    conflicts: conflicts,
                    requeuedPaths: requeuedPaths,
                    deferredPaths: deferredPaths,
                    projectState: .paused,
                    error: DevOperationRunnerError.transferFailed(.cancelled).localizedDescription
                )
            }

            if exitClasses.contains(.vanished) {
                requeuedPaths = mutationPaths(in: plan)
                return await finishFailure(
                    operation: &operation,
                    state: .failed,
                    baseline: currentBaseline,
                    conflicts: conflicts,
                    requeuedPaths: requeuedPaths,
                    deferredPaths: deferredPaths,
                    projectState: .dirtyBoth,
                    error: DevOperationRunnerError.transferFailed(.vanished).localizedDescription
                )
            }

            let hasPartial = exitClasses.contains(.partial)
            if exitClasses.contains(where: { ![.success, .partial].contains($0) }) {
                throw DevOperationRunnerError.transferFailed(exitClasses.first { ![.success, .partial].contains($0) } ?? .failure)
            }

            try await persist(&operation, state: .verifying)
            progress(0.8, "Verifying")
            let verification = await verifyCopiedPaths(plan: plan)
            try afterStep(.verifyDestination)
            verified = verification.verified
            requeuedPaths.append(contentsOf: verification.requeued)
            try afterStep(.verifySourceStability)
            if plan.conflictResolution != nil, hasPartial || !requeuedPaths.isEmpty {
                throw DevOperationRunnerError.verificationFailed
            }

            if hasPartial && !acceptsDanglingSymlinkPartial(
                transferResults,
                plan: plan,
                verified: verified
            ) {
                // The rollback below undoes renames, so nothing under a new name counts as copied.
                let renamed = plan.actions.compactMap { $0.kind == .movePath ? $0.destinationRelativePath : nil }
                verified = verified.filter { path, _ in !renamed.contains { path == $0 || path.hasPrefix($0 + "/") } }
                let committedPaths = sortedPaths(verified.keys)
                currentBaseline = try await commit(
                    baseline: currentBaseline,
                    verified: verified,
                    deletedPaths: [],
                    resolutionPlan: nil,
                    conflicts: conflicts
                )
                requeuedPaths.append(contentsOf: mutationPaths(in: plan).filter { !verified.keys.contains($0) })
                operation.bytesTransferred = bytes(for: committedPaths, plan: plan)
                operation.filesTransferred = committedPaths.count
                operation.safetyRecords = safetyRecords
                let error = DevOperationRunnerError.transferFailed(.partial).localizedDescription
                return await finishFailure(
                    operation: &operation,
                    state: .failed,
                    baseline: currentBaseline,
                    conflicts: conflicts,
                    committedPaths: committedPaths,
                    requeuedPaths: sortedPaths(requeuedPaths),
                    deferredPaths: deferredPaths,
                    bytesWritten: operation.bytesTransferred,
                    projectState: .dirtyBoth,
                    error: error
                )
            }

            let nonTransfer = try await applyNonTransferActions(
                plan: plan,
                safetyRecords: safetyRecords,
                verified: verified
            )
            try afterStep(.applyNonTransferActions)
            verified.merge(nonTransfer.verified) { _, new in new }
            deletedPaths = nonTransfer.deleted
            requeuedPaths.append(contentsOf: nonTransfer.requeued)
            if plan.conflictResolution != nil, !requeuedPaths.isEmpty {
                throw DevOperationRunnerError.verificationFailed
            }

            let committedTombstones = plannerOutput.newTombstones.filter { deletedPaths.contains($0.relativePath) }
            currentBaseline = try await commit(
                baseline: currentBaseline,
                verified: verified,
                deletedPaths: deletedPaths,
                resolutionPlan: plan.conflictResolution == nil ? nil : plan,
                conflicts: conflicts
            )
            // The baseline now expects the new state, so a later failure must not put the old files back.
            operation.safetyRecords = []
            try afterStep(.commitBaseline)
            let committedPaths = sortedPaths(Array(verified.keys) + deletedPaths)
            bytesWritten = bytes(for: Array(verified.keys), plan: plan)
            operation.bytesTransferred = bytesWritten
            operation.filesTransferred = verified.count
            var committed = operation
            committed.safetyRecords = safetyRecords
            try await persist(&committed, state: .committed, terminal: true)
            try afterStep(.markCommitted)
            progress(1, nil)
            try afterStep(.clearDirtyGeneration)
            try afterStep(.retentionCleanup)
            return DevOperationOutcome(
                operation: committed,
                committedPaths: committedPaths,
                requeuedPaths: sortedPaths(requeuedPaths),
                deferredPaths: sortedPaths(deferredPaths),
                baseline: currentBaseline,
                tombstones: committedTombstones,
                conflicts: conflicts,
                bytesWritten: bytesWritten,
                projectState: requeuedPaths.isEmpty ? plannerOutput.projectStateAfterCommit : .dirtyBoth,
                error: nil
            )
        } catch is CancellationError {
            requeuedPaths = mutationPaths(in: plan)
            return await finishFailure(
                operation: &operation,
                state: .cancelled,
                baseline: currentBaseline,
                conflicts: conflicts,
                requeuedPaths: requeuedPaths,
                deferredPaths: deferredPaths,
                projectState: .paused,
                error: DevOperationRunnerError.transferFailed(.cancelled).localizedDescription
            )
        } catch {
            let state: DevOperationState = mutationStarted ? .recoveryRequired : .failed
            let projectState: DevProjectState = error is DevOperationRunnerError ? .blockedByFileSystem : .error
            return await finishFailure(
                operation: &operation,
                state: state,
                baseline: currentBaseline,
                conflicts: conflicts,
                requeuedPaths: mutationPaths(in: plan),
                deferredPaths: deferredPaths,
                projectState: projectState,
                error: (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            )
        }
    }

    func cancel() {
        cancellationRequested = true
        activeTransfer?.cancel()
    }

    private func validateRoots() async throws {
        let pair = context.pair
        let roots = [(context.internalRoot, pair.internalRoot), (context.externalRoot, pair.externalRoot)]
        try await Task.detached(priority: .utility) {
            for (url, expected) in roots {
                guard let identifier = DevSyncRoots.volumeIdentifier(for: url) else {
                    throw DevOperationRunnerError.rootUnavailable
                }
                guard identifier == expected.volumeIdentifier else {
                    throw DevOperationRunnerError.identityMismatch
                }
            }
        }.value
    }

    private func validate(plan: DevSyncPlan) async throws {
        try await Task.detached(priority: .utility) { [context] in
            let moves = plan.actions.filter { $0.kind == .movePath }
            for action in plan.actions + (plan.coveredDeletes ?? []) {
                try Task.checkCancellation()
                guard DevRelativePath.isSafe(action.relativePath),
                      action.preconditions.policySchemaVersion == context.pair.configuration.policySchemaVersion,
                      action.preconditions.expectedVolumeIdentifier == context.pair.root(for: action.destinationSide).volumeIdentifier
                else { throw DevOperationRunnerError.invalidAction("validate:320") }

                let destinationRoot = Self.projectRoot(context: context, side: action.destinationSide)
                let sourceRoot = Self.projectRoot(context: context, side: action.destinationSide.opposite)
                let destination = destinationRoot.appendingPathComponent(
                    Self.pathBeforeMoves(action.relativePath, side: action.destinationSide, moves: moves)
                )
                let sourcePath = plan.conflictResolution == .keepBoth
                    ? Self.pathBeforeMoves(action.relativePath, side: action.destinationSide.opposite, moves: moves)
                    : action.relativePath
                let source = sourceRoot.appendingPathComponent(sourcePath)
                try Self.validateParents(of: destination, below: destinationRoot)
                if plan.conflictResolution != nil {
                    try Self.validateParents(of: source, below: sourceRoot)
                    if action.kind == .deletePath, Self.entryKind(at: source) != nil {
                        throw DevOperationRunnerError.preconditionChanged(action.relativePath)
                    }
                }
                if let newPath = action.destinationRelativePath {
                    let target = destinationRoot.appendingPathComponent(newPath)
                    try Self.validateParents(of: target, below: destinationRoot)
                    // A rename that only changes case finds itself on a case-insensitive drive.
                    guard Self.entryKind(at: target) == nil || Self.isSameEntry(target, destination) else {
                        throw DevOperationRunnerError.preconditionChanged(newPath)
                    }
                }

                switch action.kind {
                case .copyPath:
                    try Self.requireSignature(action.preconditions.expectedSourceSignature, at: source, label: action.relativePath)
                    try Self.requireDestination(action.preconditions, at: destination, label: action.relativePath)
                case .stageExistingVersion, .deletePath, .movePath:
                    try Self.requireSignature(
                        action.preconditions.expectedDestinationSignature ?? action.preconditions.expectedSourceSignature,
                        at: destination,
                        label: action.relativePath,
                        allowMissingForDeleteAfterStage: action.kind == .deletePath
                    )
                case .createDirectory, .createManagedLink:
                    if action.preconditions.expectDestinationAbsent, Self.entryKind(at: destination) != nil {
                        throw DevOperationRunnerError.preconditionChanged(action.relativePath)
                    }
                default:
                    break
                }
            }
        }.value
    }

    private func preflight(plan: DevSyncPlan) async throws {
        if context.capabilities.externalVolume?.isReadOnly == true,
           plan.actions.contains(where: { $0.destinationSide == .external && $0.kind != .noOp }) {
            throw DevOperationRunnerError.readOnlyVolume
        }
        let requiredBySide = Dictionary(grouping: plan.actions, by: \.destinationSide).mapValues {
            DevSyncRules.requiredBytes($0.map(\.preconditions.requiredFreeBytes))
        }
        for (side, required) in requiredBySide where required > 0 {
            let root = side == .internal ? context.internalRoot : context.externalRoot
            let measured = await Task.detached(priority: .utility) { DevSyncRoots.availableCapacity(at: root) }.value
            let probed = context.capabilitiesVolume(side)?.availableCapacity
            let reserve = max(0, context.pair.configuration.safety.minimumFreeSpaceReserveBytes)
            let usable = DevSyncRules.usableBytes(measured: measured, probed: probed, reserve: reserve)
            guard required <= usable else {
                throw DevOperationRunnerError.notEnoughSpace(required: required, available: usable, reserve: reserve)
            }
        }
    }

    private func prepareSafety(
        plan: DevSyncPlan,
        operation: inout DevOperation,
        records: inout [DevSafetyRecord],
        conflicts: inout [DevConflict]
    ) async throws {
        let safety = context.pair.configuration.safety
        let overwritten = Set(plan.actions.filter { $0.kind == .copyPath }.map { recordKey($0.destinationSide, $0.relativePath) })
        for action in plan.actions where action.kind == .stageExistingVersion || action.kind == .movePath {
            try Task.checkCancellation()
            let root = projectRoot(for: action.destinationSide)
            let safetyPath = safetyRelativePath(action.relativePath)
            if action.kind == .movePath {
                // Later actions work on files below the new path, so the move cannot wait until after the transfer.
                guard let newPath = action.destinationRelativePath,
                      let record = records.last(where: { $0.side == action.destinationSide && $0.originalRelativePath == safetyPath })
                else { throw DevOperationRunnerError.invalidAction("prepareSafety:move") }
                let original = action.preconditions.expectedDestinationSignature ?? action.preconditions.expectedSourceSignature
                try await copyRetainedRecord(record, original: original, to: root.appendingPathComponent(newPath), below: root)
                continue
            }
            try await persist(&operation, state: .planned)
            let isOverwrite = overwritten.contains(recordKey(action.destinationSide, action.relativePath))
            let record = try await context.safetyStore.retainBeforeDelete(
                side: action.destinationSide,
                fileURL: root.appendingPathComponent(action.relativePath),
                relativePath: safetyPath,
                projectID: context.project?.id,
                operationID: operation.id,
                kind: isOverwrite ? .overwritten : .deleted,
                retainDays: isOverwrite ? safety.retainOverwritesDays : safety.retainDeletesDays
            )
            records.append(record)
            operation.safetyRecords = records
            try await context.stateStore.saveOperation(operation)
        }

        for action in plan.actions where action.kind == .createConflict {
            guard let project = context.project,
                  let conflictIndex = conflicts.firstIndex(where: {
                      $0.relativePath == action.relativePath && $0.type == action.conflictType
                  }) else { continue }
            for side in DevSyncSide.allCases {
                let file = projectRoot(for: side).appendingPathComponent(action.relativePath)
                guard Self.entryKind(at: file) != nil else { continue }
                let record = try await context.safetyStore.retainConflictCopy(
                    side: side,
                    fileURL: file,
                    relativePath: safetyRelativePath(action.relativePath),
                    projectID: project.id,
                    conflictID: conflicts[conflictIndex].id
                )
                records.append(record)
                if side == .internal { conflicts[conflictIndex].internalSafetyPath = record.safetyPath }
                else { conflicts[conflictIndex].externalSafetyPath = record.safetyPath }
            }
        }
    }

    private func runTransfers(
        plan: DevSyncPlan,
        operation: inout DevOperation,
        deferredPaths: inout [String],
        progress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [DevRsyncResult] {
        var results: [DevRsyncResult] = []
        let transfers: [(DevSyncSide, [String])] = [(.external, plan.manifestToExternal), (.internal, plan.manifestToInternal)]
        for (destinationSide, manifest) in transfers where !manifest.isEmpty {
            try Task.checkCancellation()
            guard !cancellationRequested else { throw CancellationError() }
            guard let rsyncCapabilities = context.capabilities.rsync else {
                throw DevOperationRunnerError.transferFailed(.failure)
            }
            let sourceRoot = projectRoot(for: destinationSide.opposite)
            let destinationRoot = projectRoot(for: destinationSide)
            try await persist(&operation, state: .transferRunning)
            try await ensureProjectDirectory(destinationRoot, below: destinationSide == .internal ? context.internalRoot : context.externalRoot)
            let backup = try await context.safetyStore.backupDirectory(side: destinationSide, operationID: operation.id)
            let partial = try await context.safetyStore.partialDirectory(side: destinationSide)
            let options = DevRsyncOptions.resolve(
                capabilities: rsyncCapabilities,
                pairCapabilities: context.capabilities,
                metadata: context.pair.configuration.metadata,
                partialDirectory: partial,
                backupDirectory: backup
            )
            let arguments = DevRsyncCommand.arguments(
                capabilities: rsyncCapabilities,
                options: options,
                sourceRoot: sourceRoot,
                destinationRoot: destinationRoot
            )
            for action in plan.actions where action.kind == .copyPath && action.destinationSide == destinationSide {
                if let signature = action.preconditions.expectedSourceSignature {
                    await context.ledger.expect(
                        side: destinationSide,
                        // File events name paths below the drive root, not below the project.
                        relativePath: safetyRelativePath(action.relativePath),
                        signature: signature,
                        operationID: operation.id,
                        until: Date().addingTimeInterval(120)
                    )
                }
            }
            let transfer = DevRsyncTransfer(
                executable: context.rsyncExecutable,
                arguments: arguments,
                manifest: manifest,
                capabilities: rsyncCapabilities
            )
            activeTransfer = transfer
            // cancel() may have come before there was a transfer to stop.
            guard !cancellationRequested else { throw CancellationError() }
            try afterStep(.startTransfer)
            try afterStep(.monitorEvents)
            let result = try await transfer.run { update in
                let fraction = Double(update.itemizedLines) / Double(max(1, manifest.count))
                progress(0.15 + min(0.6, fraction * 0.6), update.lastRelativePath.map(Self.redactedPath))
            }
            activeTransfer = nil
            results.append(result)
            deferredPaths.append(contentsOf: result.deferredPaths)
            operation.rsyncPath = context.rsyncExecutable.path
            operation.rsyncVersion = rsyncCapabilities.versionText
            operation.rsyncExitCode = result.exitCode
            operation.filesTransferred += result.itemizedPaths.count
            try await context.stateStore.saveOperation(operation)
        }
        return results
    }

    private func verifyCopiedPaths(plan: DevSyncPlan) async -> (verified: [String: DevFileSignature], requeued: [String]) {
        var verified: [String: DevFileSignature] = [:]
        var requeued: [String] = []
        for action in plan.actions where action.kind == .copyPath {
            guard let plannedSource = action.preconditions.expectedSourceSignature else {
                requeued.append(action.relativePath)
                continue
            }
            let sourceURL = projectRoot(for: action.destinationSide.opposite).appendingPathComponent(action.relativePath)
            let destinationURL = projectRoot(for: action.destinationSide).appendingPathComponent(action.relativePath)
            let requireHash = plannedSource.kind == .file && plannedSource.contentHash != nil
            do {
                guard try DevSnapshotScanner.verify(
                    plannedSource: plannedSource,
                    destinationURL: destinationURL,
                    toleranceNanoseconds: timestampToleranceNanoseconds,
                    compareMode: compareMode,
                    requireHash: requireHash
                ) else {
                    requeued.append(action.relativePath)
                    continue
                }
                let sourceNow = try DevSnapshotScanner.signature(of: sourceURL, includeHash: requireHash)
                guard Self.signaturesMatch(plannedSource, sourceNow, tolerance: timestampToleranceNanoseconds, compareMode: compareMode) else {
                    requeued.append(action.relativePath)
                    continue
                }
                verified[action.relativePath] = sourceNow
            } catch {
                requeued.append(action.relativePath)
            }
        }
        return (verified, sortedPaths(requeued))
    }

    private func acceptsDanglingSymlinkPartial(
        _ results: [DevRsyncResult],
        plan: DevSyncPlan,
        verified: [String: DevFileSignature]
    ) -> Bool {
        let partialResults = results.filter { $0.exitClass == .partial }
        guard !partialResults.isEmpty else { return false }
        let copyActions = plan.actions.filter { $0.kind == .copyPath }
        return partialResults.allSatisfy { result in
            let failures = result.stderrTail.split(whereSeparator: \Character.isNewline)
            return !failures.isEmpty && failures.allSatisfy { failure in
                copyActions.contains { action in
                    guard failure.hasSuffix("error: \(action.relativePath): stat: No such file or directory"),
                          action.preconditions.expectedSourceSignature?.kind == .symlink,
                          let expectedTarget = action.preconditions.expectedSourceSignature?.symlinkTarget,
                          let verifiedTarget = verified[action.relativePath]?.symlinkTarget
                    else { return false }
                    return expectedTarget == verifiedTarget
                }
            }
        }
    }

    private func applyNonTransferActions(
        plan: DevSyncPlan,
        safetyRecords: [DevSafetyRecord],
        verified initialVerified: [String: DevFileSignature]
    ) async throws -> (verified: [String: DevFileSignature], deleted: [String], requeued: [String]) {
        var verified = initialVerified
        var deleted: [String] = []
        var requeued: [String] = []
        let staged = Set(safetyRecords.filter { $0.kind != .conflictCopy }.map { recordKey($0.side, $0.originalRelativePath) })

        for action in plan.actions {
            try Task.checkCancellation()
            let destinationRoot = projectRoot(for: action.destinationSide)
            let destination = destinationRoot.appendingPathComponent(action.destinationRelativePath ?? action.relativePath)
            switch action.kind {
            case .createDirectory:
                try await ensureProjectDirectory(destination, below: destinationRoot)
                if let signature = try? DevSnapshotScanner.signature(of: destination, includeHash: false) {
                    verified[action.relativePath] = signature
                }
            case .deletePath:
                guard staged.contains(recordKey(action.destinationSide, safetyRelativePath(action.relativePath))), Self.entryKind(at: destinationRoot.appendingPathComponent(action.relativePath)) == nil else {
                    requeued.append(action.relativePath)
                    continue
                }
                deleted.append(action.relativePath)
            case .movePath:
                let newPath = action.destinationRelativePath ?? action.relativePath
                guard let signature = try? DevSnapshotScanner.signature(of: destination, includeHash: false) else {
                    requeued.append(action.relativePath)
                    continue
                }
                deleted.append(action.relativePath)
                // A file that was renamed and changed was already verified against its source.
                if verified[newPath] == nil { verified[newPath] = signature }
            case .createManagedLink:
                guard let project = context.project else { throw DevOperationRunnerError.invalidAction("applyNonTransferActions:586") }
                _ = try await context.linkManager.create(
                    project: project,
                    internalRoot: context.internalRoot,
                    externalRoot: context.externalRoot,
                    externalVolumeIdentifier: context.pair.externalRoot.volumeIdentifier,
                    knownProjectPaths: Set(await context.stateStore.loadProjects(pairID: context.pair.id).map(\.relativePath))
                )
            case .repairManagedLink:
                guard let link = await context.linkManager.links().first(where: { $0.projectID == context.project?.id }) else {
                    throw DevOperationRunnerError.invalidAction("applyNonTransferActions:596")
                }
                _ = try await context.linkManager.repair(
                    link,
                    internalRoot: context.internalRoot,
                    externalRoot: context.externalRoot,
                    externalVolumeIdentifier: context.pair.externalRoot.volumeIdentifier,
                    recreateMissing: false
                )
            case .removeManagedLink:
                guard let link = await context.linkManager.links().first(where: { $0.projectID == context.project?.id }) else {
                    throw DevOperationRunnerError.invalidAction("applyNonTransferActions:607")
                }
                try await context.linkManager.remove(link, internalRoot: context.internalRoot, operationID: UUID())
            case .forgetBaseline:
                deleted.append(action.relativePath)
            case .establishBaseline:
                if plan.conflictResolution == .markSame, let signature = action.preconditions.expectedSourceSignature {
                    let source = projectRoot(for: .internal).appendingPathComponent(action.relativePath)
                    try Self.requireSignature(signature, at: source, label: action.relativePath)
                    try Self.requireDestination(action.preconditions, at: destination, label: action.relativePath)
                    verified[action.relativePath] = signature
                } else if let signature = try? baselineSignature(for: action) {
                    verified[action.relativePath] = signature
                } else {
                    requeued.append(action.relativePath)
                }
            default:
                break
            }
        }
        return (verified, sortedPaths(deleted), sortedPaths(requeued))
    }

    private func baselineSignature(for action: DevSyncAction) throws -> DevFileSignature {
        let internalURL = projectRoot(for: .internal).appendingPathComponent(action.relativePath)
        let externalURL = projectRoot(for: .external).appendingPathComponent(action.relativePath)
        let requireHash = action.preconditions.expectedSourceSignature?.contentHash != nil
            || action.preconditions.expectedDestinationSignature?.contentHash != nil
        let internalSignature = try DevSnapshotScanner.signature(of: internalURL, includeHash: requireHash)
        let externalSignature = try DevSnapshotScanner.signature(of: externalURL, includeHash: requireHash)
        guard Self.signaturesMatch(
            internalSignature,
            externalSignature,
            tolerance: timestampToleranceNanoseconds,
            compareMode: compareMode
        ) else { throw DevOperationRunnerError.verificationFailed }
        return internalSignature
    }

    private func commit(
        baseline: DevBaseline?,
        verified: [String: DevFileSignature],
        deletedPaths: [String],
        resolutionPlan: DevSyncPlan?,
        conflicts: [DevConflict]
    ) async throws -> DevBaseline? {
        guard let projectID = context.project?.id ?? baseline?.projectID else {
            if !conflicts.isEmpty {
                try await context.stateStore.saveConflicts(conflicts, pairID: context.pair.id)
            }
            return baseline
        }
        var updated = baseline ?? DevBaseline(
            projectID: projectID,
            policySchemaVersion: context.pair.configuration.policySchemaVersion,
            timestampToleranceNanoseconds: context.capabilities.timestampToleranceNanoseconds
        )
        let now = Date()
        for path in deletedPaths {
            updated.entries = updated.entries.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        }
        for (path, signature) in verified {
            updated.entries[path] = DevBaselineEntry(signature: signature, lastVerifiedAt: now)
        }
        if let action = resolutionPlan?.actions.first {
            if resolutionPlan?.conflictResolution == .markSame {
                updated.entries[action.relativePath]?.acceptedExternalSignature = action.preconditions.expectedDestinationSignature
            } else if resolutionPlan?.conflictResolution == .excludePath {
                updated.excludedPaths = (updated.excludedPaths ?? []).union([action.relativePath])
            }
        }
        updated.updatedAt = now
        if !verified.isEmpty || !deletedPaths.isEmpty || baseline != nil {
            try await context.stateStore.saveBaseline(updated, pairID: context.pair.id)
        }
        let stored = await context.stateStore.loadTombstones(pairID: context.pair.id)
        let pending = stored.filter {
            $0.expiresAt > now && !($0.observedInternal && $0.observedExternal)
                && ($0.projectID != projectID || (updated.entries[$0.relativePath] != nil && verified[$0.relativePath] == nil))
        }
        if pending.count != stored.count {
            try await context.stateStore.saveTombstones(pending, pairID: context.pair.id)
        }
        if !conflicts.isEmpty {
            var stored = await context.stateStore.loadConflicts(pairID: context.pair.id)
            let ids = Set(conflicts.map(\.id))
            stored.removeAll { ids.contains($0.id) }
            stored.append(contentsOf: conflicts)
            try await context.stateStore.saveConflicts(stored, pairID: context.pair.id)
        }
        return updated
    }

    private func finishFailure(
        operation: inout DevOperation,
        state: DevOperationState,
        baseline: DevBaseline?,
        conflicts: [DevConflict],
        committedPaths: [String] = [],
        requeuedPaths: [String],
        deferredPaths: [String],
        bytesWritten: Int64 = 0,
        projectState: DevProjectState,
        error: String
    ) async -> DevOperationOutcome {
        operation.errorSummary = error
        // A new task, because a cancelled one must still put the staged files back.
        operation.safetyRecords = await Task { [context, operation] in
            await DevRecovery.restoreStaged(operation.safetyRecords, of: operation, context: context)
        }.value
        try? await persist(&operation, state: state, terminal: state == .failed || state == .cancelled)
        return DevOperationOutcome(
            operation: operation,
            committedPaths: sortedPaths(committedPaths),
            requeuedPaths: sortedPaths(requeuedPaths),
            deferredPaths: sortedPaths(deferredPaths),
            baseline: baseline,
            tombstones: [],
            conflicts: conflicts,
            bytesWritten: bytesWritten,
            projectState: projectState,
            error: error
        )
    }

    private func persist(_ operation: inout DevOperation, state: DevOperationState, terminal: Bool = false) async throws {
        operation.state = state
        operation.updatedAt = Date()
        if terminal { operation.completedAt = operation.updatedAt }
        try await context.stateStore.saveOperation(operation)
    }

    private func ensureProjectDirectory(_ directory: URL, below root: URL) async throws {
        try await Task.detached(priority: .utility) {
            try Self.createDirectory(directory, below: root)
        }.value
    }

    private func copyRetainedRecord(_ record: DevSafetyRecord, original: DevFileSignature?, to destination: URL, below root: URL) async throws {
        try await Task.detached(priority: .utility) {
            try Self.createDirectory(destination.deletingLastPathComponent(), below: root)
            guard Self.entryKind(at: destination) == nil else { throw DevOperationRunnerError.preconditionChanged(record.originalRelativePath) }
            try FileManager.default.copyItem(at: URL(fileURLWithPath: record.safetyPath), to: destination)
            // The safety store restricts its copy to the owner. Restore the working file's access bits.
            if original?.kind == .file, let mode = original?.mode,
               fchmodat(AT_FDCWD, destination.path, mode & 0o777, AT_SYMLINK_NOFOLLOW) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }.value
    }

    private func projectRoot(for side: DevSyncSide) -> URL {
        Self.projectRoot(context: context, side: side)
    }

    private func safetyRelativePath(_ path: String) -> String {
        Self.safetyRelativePath(path, context: context)
    }

    fileprivate nonisolated static func safetyRelativePath(_ path: String, context: DevOperationContext) -> String {
        guard let project = context.project else { return path }
        return project.relativePath.isEmpty ? path : "\(project.relativePath)/\(path)"
    }

    private nonisolated func recordKey(_ side: DevSyncSide, _ path: String) -> String {
        "\(side.rawValue)\0\(path)"
    }

    /// Where the entry at `path` lies until the planned renames have run.
    private nonisolated static func pathBeforeMoves(_ path: String, side: DevSyncSide, moves: [DevSyncAction]) -> String {
        for move in moves where move.destinationSide == side {
            guard let newPath = move.destinationRelativePath, path == newPath || path.hasPrefix(newPath + "/") else { continue }
            return move.relativePath + path.dropFirst(newPath.count)
        }
        return path
    }

    private nonisolated static func isSameEntry(_ lhs: URL, _ rhs: URL) -> Bool {
        var left = stat()
        var right = stat()
        return lstat(lhs.path, &left) == 0 && lstat(rhs.path, &right) == 0
            && left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    private var compareMode: Bool {
        context.capabilities.internalVolume?.supportsUnixPermissions == true
            && context.capabilities.externalVolume?.supportsUnixPermissions == true
    }

    private var timestampToleranceNanoseconds: Int64 { context.capabilities.timestampToleranceNanoseconds }

    private func mutationPaths(in plan: DevSyncPlan) -> [String] {
        sortedPaths(plan.actions.filter { $0.kind != .noOp && $0.kind != .createConflict }.map(\.relativePath))
    }

    private func bytes(for paths: [String], plan: DevSyncPlan) -> Int64 {
        let pathSet = Set(paths)
        return plan.actions.filter { $0.kind == .copyPath && pathSet.contains($0.relativePath) }
            .reduce(0) { $0 + max(0, $1.bytes) }
    }

    private func sortedPaths<S: Sequence>(_ paths: S) -> [String] where S.Element == String {
        Array(Set(paths)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    fileprivate nonisolated static func projectRoot(context: DevOperationContext, side: DevSyncSide) -> URL {
        let root = side == .internal ? context.internalRoot : context.externalRoot
        guard let project = context.project else { return root }
        return root.devProjectURL(project.relativePath)
    }

    private nonisolated static func requireDestination(
        _ preconditions: DevActionPreconditions,
        at url: URL,
        label: String
    ) throws {
        if preconditions.expectDestinationAbsent {
            guard entryKind(at: url) == nil else { throw DevOperationRunnerError.preconditionChanged(label) }
        } else {
            try requireSignature(preconditions.expectedDestinationSignature, at: url, label: label)
        }
    }

    private nonisolated static func requireSignature(
        _ expected: DevFileSignature?,
        at url: URL,
        label: String,
        allowMissingForDeleteAfterStage: Bool = false
    ) throws {
        guard let expected else { return }
        guard let actual = try? DevSnapshotScanner.signature(of: url, includeHash: expected.contentHash != nil) else {
            if allowMissingForDeleteAfterStage { return }
            throw DevOperationRunnerError.preconditionChanged(label)
        }
        guard signaturesMatch(expected, actual, tolerance: 0, compareMode: true) else {
            throw DevOperationRunnerError.preconditionChanged(label)
        }
    }

    fileprivate nonisolated static func signaturesMatch(
        _ expected: DevFileSignature,
        _ actual: DevFileSignature,
        tolerance: Int64,
        compareMode: Bool
    ) -> Bool {
        guard expected.quickMatches(actual, toleranceNanoseconds: tolerance, compareMode: compareMode) else { return false }
        return expected.contentHash == nil || expected.contentHash == actual.contentHash
    }

    private nonisolated static func validateParents(of url: URL, below root: URL) throws {
        let rootPath = root.path
        let parentPath = url.deletingLastPathComponent().path
        guard parentPath == rootPath || parentPath.hasPrefix(rootPath + "/") else {
            throw DevOperationRunnerError.invalidAction("parent \(parentPath) is outside \(rootPath)")
        }
        var current = root
        let relative = String(parentPath.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if entryKind(at: root) == .symlink { throw DevOperationRunnerError.invalidAction("validateParents:817") }
        for component in relative.split(separator: "/") {
            current.appendPathComponent(String(component), isDirectory: true)
            if entryKind(at: current) == .symlink { throw DevOperationRunnerError.invalidAction("validateParents:820") }
        }
    }

    nonisolated static func createDirectory(_ directory: URL, below root: URL) throws {
        guard directory.path == root.path || directory.path.hasPrefix(root.path + "/"), entryKind(at: root) == .directory else {
            throw DevOperationRunnerError.invalidAction("createDirectory:828")
        }
        var current = root
        let relative = String(directory.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        for component in relative.split(separator: "/") {
            current.appendPathComponent(String(component), isDirectory: true)
            if let kind = entryKind(at: current) {
                guard kind == .directory else { throw DevOperationRunnerError.invalidAction("createDirectory:835") }
            } else {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            }
        }
    }

    fileprivate nonisolated static func entryKind(at url: URL) -> DevEntryKind? {
        var value = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return lstat(path, &value) == 0
        }) else { return nil }
        switch value.st_mode & S_IFMT {
        case S_IFREG: return DevEntryKind.file
        case S_IFDIR: return DevEntryKind.directory
        case S_IFLNK: return DevEntryKind.symlink
        default: return DevEntryKind.unsupported
        }
    }

    private nonisolated static func redactedPath(_ path: String) -> String {
        let components = DevRelativePath.components(path)
        guard !components.contains(where: { component in
            DevSyncDefaults.sensitivePatterns.contains { DevRelativePath.matchesGlob($0, name: component) }
        }) else {
            return "<sensitive>"
        }
        return components.suffix(2).joined(separator: "/")
    }
}

nonisolated enum DevRecovery {
    static func recover(operation: DevOperation, context: DevOperationContext) async -> DevRecoveryDecision {
        guard !operation.state.isTerminal else { return .replan }
        let rootsValid = await Task.detached(priority: .utility) {
            DevSyncRoots.volumeIdentifier(for: context.internalRoot) == context.pair.internalRoot.volumeIdentifier
                && DevSyncRoots.volumeIdentifier(for: context.externalRoot) == context.pair.externalRoot.volumeIdentifier
        }.value
        guard rootsValid else { return .leaveForUser("A Dev Sync root or drive identity does not match.") }

        let copyActions = operation.plan.actions.filter { $0.kind == .copyPath }
        if operation.state == .transferComplete || operation.state == .verifying || operation.state == .recoveryRequired {
            var verified: [String] = []
            for action in copyActions {
                guard let signature = action.preconditions.expectedSourceSignature else { continue }
                let sourceRoot = DevOperationRunner.projectRoot(context: context, side: action.destinationSide.opposite)
                let destinationRoot = DevOperationRunner.projectRoot(context: context, side: action.destinationSide)
                let requireHash = signature.contentHash != nil
                guard (try? DevSnapshotScanner.verify(
                    plannedSource: signature,
                    destinationURL: destinationRoot.appendingPathComponent(action.relativePath),
                    toleranceNanoseconds: timestampTolerance(context),
                    compareMode: true,
                    requireHash: requireHash
                )) == true,
                let currentSource = try? DevSnapshotScanner.signature(
                    of: sourceRoot.appendingPathComponent(action.relativePath),
                    includeHash: requireHash
                ),
                DevOperationRunner.signaturesMatch(
                    signature,
                    currentSource,
                    tolerance: timestampTolerance(context),
                    compareMode: true
                ) else { continue }
                verified.append(action.relativePath)
            }
            if !verified.isEmpty, verified.count == copyActions.count {
                return .commitVerified(verified.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) })
            }
        }

        var safetyRecords = operation.safetyRecords
        if operation.state != .recoveryRequired {
            // A crash can come after a file was moved but before the operation was saved.
            let known = Set(safetyRecords.map(\.id))
            safetyRecords += await context.stateStore.loadSafetyRecords(pairID: context.pair.id)
                .filter { $0.operationID == operation.id && !known.contains($0.id) }
        }
        safetyRecords.removeAll { $0.kind == .conflictCopy }
        guard !safetyRecords.isEmpty else { return .replan }
        // Where both copies already agree, the new version arrived and there is nothing to decide.
        let remaining = await restoreStaged(safetyRecords, of: operation, context: context)
            .filter { !copiesMatch($0.originalRelativePath, context: context) }
        guard !remaining.isEmpty else { return .rollbackSafety }
        var open = operation
        open.state = .recoveryRequired
        open.safetyRecords = remaining
        try? await context.stateStore.saveOperation(open)
        return .leaveForUser("Some earlier versions could not be put back automatically.")
    }

    /// Moves staged entries back where their place is still free. Returns the records whose files stay in the Safety Store.
    static func restoreStaged(
        _ records: [DevSafetyRecord],
        of operation: DevOperation,
        context: DevOperationContext
    ) async -> [DevSafetyRecord] {
        var restored = Set<UUID>()
        var remaining: [DevSafetyRecord] = []
        // Newest first: a file staged below a renamed folder goes back before the rename is undone.
        for record in records.reversed() where record.kind != .conflictCopy {
            let root = record.side == .internal ? context.internalRoot : context.externalRoot
            let saved = URL(fileURLWithPath: record.safetyPath)
            let destination = root.appendingPathComponent(record.originalRelativePath)
            let actions = operation.plan.actions.filter {
                $0.destinationSide == record.side
                    && DevOperationRunner.safetyRelativePath($0.relativePath, context: context) == record.originalRelativePath
            }
            guard DevOperationRunner.entryKind(at: saved) != nil else {
                // On an unplugged drive the copy is only out of reach.
                if DevOperationRunner.entryKind(at: root) == nil { remaining.append(record) }
                continue
            }
            do {
                if let newPath = actions.first(where: { $0.kind == .movePath })?.destinationRelativePath {
                    let moved = DevOperationRunner.safetyRelativePath(newPath, context: context)
                    let movedURL = root.appendingPathComponent(moved)
                    if DevOperationRunner.entryKind(at: movedURL) != nil {
                        _ = try await context.safetyStore.retainBeforeDelete(
                            side: record.side,
                            fileURL: movedURL,
                            relativePath: moved,
                            projectID: record.projectID,
                            operationID: UUID(),
                            retainDays: context.pair.configuration.safety.retainDeletesDays
                        )
                    }
                    // The old folder below still holds its own copy of these files.
                    remaining.removeAll { $0.side == record.side && $0.originalRelativePath.hasPrefix(moved + "/") }
                }
                guard DevOperationRunner.entryKind(at: destination) == nil else {
                    remaining.append(record)
                    continue
                }
                try DevOperationRunner.createDirectory(destination.deletingLastPathComponent(), below: root)
                try FileManager.default.moveItem(at: saved, to: destination)
                restored.insert(record.id)
            } catch {
                remaining.append(record)
                continue
            }
            if DevOperationRunner.entryKind(at: destination) != .symlink,
               let mode = actions.lazy.compactMap({ $0.preconditions.expectedDestinationSignature?.mode }).first {
                try? FileManager.default.setAttributes([.posixPermissions: Int(mode)], ofItemAtPath: destination.path)
            }
        }
        if !restored.isEmpty {
            try? await context.stateStore.applySafetyRecordChanges(pairID: context.pair.id, removing: restored, expirations: [:])
        }
        return remaining.reversed()
    }

    /// Puts one kept version back because the user asked for it. The file it replaces goes to the Safety Store first.
    static func restore(_ record: DevSafetyRecord, of operation: DevOperation, context: DevOperationContext) async throws {
        guard DevOperationRunner.entryKind(at: URL(fileURLWithPath: record.safetyPath)) != nil else { throw DevOperationRunnerError.keptVersionMissing }
        let root = record.side == .internal ? context.internalRoot : context.externalRoot
        let current = root.appendingPathComponent(record.originalRelativePath)
        var replaced: DevSafetyRecord?
        if DevOperationRunner.entryKind(at: current) != nil {
            replaced = try await context.safetyStore.retainBeforeDelete(
                side: record.side,
                fileURL: current,
                relativePath: record.originalRelativePath,
                projectID: record.projectID,
                operationID: UUID(),
                kind: .overwritten,
                retainDays: context.pair.configuration.safety.retainOverwritesDays
            )
        }
        guard await !restoreStaged([record], of: operation, context: context).isEmpty else { return }
        if let replaced { _ = await restoreStaged([replaced], of: operation, context: context) }
        throw DevOperationRunnerError.keptVersionMissing
    }

    private static func copiesMatch(_ relativePath: String, context: DevOperationContext) -> Bool {
        guard let mine = try? DevSnapshotScanner.signature(of: context.internalRoot.appendingPathComponent(relativePath), includeHash: true),
              let theirs = try? DevSnapshotScanner.signature(of: context.externalRoot.appendingPathComponent(relativePath), includeHash: true)
        else { return false }
        return DevOperationRunner.signaturesMatch(mine, theirs, tolerance: timestampTolerance(context), compareMode: true)
    }

    private static func timestampTolerance(_ context: DevOperationContext) -> Int64 { context.capabilities.timestampToleranceNanoseconds }
}

private extension DevOperationContext {
    nonisolated func capabilitiesVolume(_ side: DevSyncSide) -> DevVolumeCapabilities? {
        side == .internal ? capabilities.internalVolume : capabilities.externalVolume
    }
}

private extension DevPlannerOutput {
    nonisolated var projectStateAfterCommit: DevProjectState {
        switch projectState {
        case .syncing, .dirtyInternal, .dirtyExternal, .dirtyBoth, .waitingForQuiet, .waitingForGit: .clean
        default: projectState
        }
    }
}
