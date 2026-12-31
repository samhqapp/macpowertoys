import Foundation
import IOKit.ps
import os

nonisolated struct DevMutationActivity: Sendable {
    let perform: @Sendable (@escaping @Sendable () async -> DevOperationOutcome) async -> DevOperationOutcome

    func callAsFunction(
        _ operation: @escaping @Sendable () async -> DevOperationOutcome
    ) async -> DevOperationOutcome {
        await perform(operation)
    }

    static let live = DevMutationActivity { operation in
        let activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Dev Sync")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        return await operation()
    }
}

/// rsync reports every file; the window only needs a few updates a second.
nonisolated final class DevProgressThrottle: Sendable {
    private let last = OSAllocatedUnfairLock(initialState: Date.distantPast)

    /// The stages before and after the copy always pass, only the copy itself is thinned out.
    func passes(_ progress: Double, now: Date = Date()) -> Bool {
        last.withLock { last in
            guard progress <= 0.15 || progress >= 0.8 || now.timeIntervalSince(last) >= 0.1 else { return false }
            last = now
            return true
        }
    }
}

actor DevVolumeMutationGate {
    static let shared = DevVolumeMutationGate()

    private var active: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func acquire(_ volumeIdentifier: String) async {
        if active.insert(volumeIdentifier).inserted { return }
        await withCheckedContinuation { continuation in
            waiters[volumeIdentifier, default: []].append(continuation)
        }
    }

    func release(_ volumeIdentifier: String) {
        guard var queued = waiters[volumeIdentifier], !queued.isEmpty else {
            active.remove(volumeIdentifier)
            waiters[volumeIdentifier] = nil
            return
        }
        let next = queued.removeFirst()
        waiters[volumeIdentifier] = queued.isEmpty ? nil : queued
        next.resume()
    }
}

actor DevSyncPairEngine {
    private var pair: DevSyncPair
    private let stateStore: DevSyncStateStore
    private let rsyncExecutable: URL
    private let emit: @Sendable (DevSyncUpdate) -> Void
    private let now: @Sendable () -> Date
    private let lowPowerModeEnabled: @Sendable () -> Bool
    private let onBattery: @Sendable () -> Bool
    private let withMutationActivity: DevMutationActivity
    private var statusValue: DevPairStatus
    private var projectValues: [DevProject] = []
    private var conflictValues: [DevConflict] = []
    private var linkValues: [DevManagedLink] = []
    private var capabilityValue = DevPairCapabilities()
    private var internalRoot: URL?
    private var externalRoot: URL?
    private var scheduler: DevDirtyScheduler
    private var internalStream: DevEventStream?
    private var externalStream: DevEventStream?
    private var eventContinuation: AsyncStream<(DevSyncSide, DevEventBatch)>.Continuation?
    private var eventConsumer: Task<Void, Never>?
    private var unsavedCursors: [DevSyncSide: DevEventCursor] = [:]
    private var cursorsSavedAt = Date.distantPast
    private static let cursorSaveIntervalSeconds: TimeInterval = 5
    private var schedulerLoop: Task<Void, Never>?
    private var schedulerSleepTask: Task<Void, Never>?
    private var schedulerWakeVersion = 0
    private var activeRunner: DevOperationRunner?
    private var driftByProject: [UUID: [String]] = [:]
    private var activeGeneration: DevDirtyGeneration?
    private var isProcessing = false
    private var projectSave: Task<Void, Never>?
    /// How many deletions the user confirmed, per project, until the next run commits.
    private var approvedDeletions: [UUID: Int] = [:]
    private var running = false
    private var paused = false
    /// False without Pro: the pair keeps everything and copies only on Sync Now.
    private var automatic: Bool
    private var volumeOnline = false
    private var unmounting = false
    private var notifiedKinds: Set<String> = []
    private var lastRetentionAt: Date?
    private var bytesDay = Calendar.current.startOfDay(for: Date())
    private let ledger = DevSelfEventLedger()
    private var safetyStore: DevSafetyStore
    private var linkManager: DevManagedLinkManager

    init(
        pair: DevSyncPair,
        stateStore: DevSyncStateStore,
        rsyncExecutable: URL,
        automatic: Bool = true,
        emit: @escaping @Sendable (DevSyncUpdate) -> Void,
        now: @escaping @Sendable () -> Date = Date.init,
        lowPowerModeEnabled: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        onBattery: @escaping @Sendable () -> Bool = { DevSyncPairEngine.isOnBattery() },
        withMutationActivity: DevMutationActivity = .live
    ) {
        self.pair = pair
        self.stateStore = stateStore
        self.rsyncExecutable = rsyncExecutable
        self.automatic = automatic
        self.emit = emit
        self.now = now
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.onBattery = onBattery
        self.withMutationActivity = withMutationActivity
        statusValue = DevPairStatus(pairID: pair.id, state: pair.state)
        scheduler = DevDirtyScheduler(timing: pair.configuration.timing, performance: pair.configuration.performance, now: now)
        safetyStore = DevSafetyStore(pair: pair, stateStore: stateStore)
        linkManager = DevManagedLinkManager(pair: pair, stateStore: stateStore)
    }

    private static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }

    func start() async {
        guard !running else { return }
        running = true
        paused = false
        let previousState = pair.state
        setPairState(.initializing, detail: "Resolving roots")
        projectValues = await stateStore.loadProjects(pairID: pair.id)
        conflictValues = await stateStore.loadConflicts(pairID: pair.id)
        linkValues = await stateStore.loadLinks(pairID: pair.id)
        await scheduler.importEntries(await stateStore.loadDirty(pairID: pair.id))
        guard await resolveRootsAndCapabilities(forceProbe: false) else { return }
        await recoverOpenOperations()
        await refreshLinks()
        await refreshCatalog()
        let requiresFull = pair.lastFullReconcileAt.map {
            now().timeIntervalSince($0) >= pair.configuration.timing.fullReconcileSeconds
        } ?? true
        if requiresFull || previousState != .idle {
            for project in projectValues where !project.explicitlyExcluded {
                await scheduler.requestNow(projectID: project.id, reason: .periodic)
            }
            await processNextDue()
        }
        startEventStreams()
        startSchedulerLoop()
        if statusValue.state == .initializing || statusValue.state == .planning {
            setPairState(.idle)
        }
    }

    func stop() async {
        running = false
        schedulerLoop?.cancel()
        schedulerSleepTask?.cancel()
        schedulerLoop = nil
        schedulerSleepTask = nil
        stopEventStreams()
        await activeRunner?.cancel()
        await waitForActiveRun()
        try? await persistSchedulerState()
        await projectSave?.value
        setPairState(.disabled)
    }

    private func waitForActiveRun() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while activeRunner != nil || isProcessing, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    func pause() async {
        paused = true
        await activeRunner?.cancel()
        setPairState(.paused)
        try? await persistSchedulerState()
    }

    func resume() async {
        paused = false
        guard volumeOnline else {
            setPairState(.volumeOffline)
            return
        }
        setPairState(.idle)
        startSchedulerLoop()
        await processNextDue()
    }

    func volumeDidMount(_ url: URL) async {
        guard !volumeOnline || url.path == pair.externalRoot.url.path || pair.externalRoot.url.path.hasPrefix(url.path + "/") else { return }
        switch DevSyncRoots.resolve(pair.externalRoot) {
        case .identityMismatch:
            volumeOnline = false
            setPairState(.blocked, detail: "Wrong drive", error: "Wrong drive")
            return
        case .offline, .staleBookmark:
            return
        case .available:
            break
        }
        guard await resolveRootsAndCapabilities(forceProbe: true) else { return }
        await refreshLinks()
        await recoverOpenOperations()
        unmounting = false
        await refreshCatalog()
        for project in projectValues where !project.explicitlyExcluded {
            await scheduler.requestNow(projectID: project.id, reason: .mount)
        }
        startEventStreams()
        await processNextDue()
        startSchedulerLoop()
    }

    func volumeWillUnmount(_ url: URL) async {
        guard isExternalVolume(url) else { return }
        unmounting = true
        // Clearing the streams lets volumeDidMount start fresh ones when the drive returns.
        stopEventStreams()
        await activeRunner?.cancel()
        await waitForActiveRun()
        try? await persistSchedulerState()
    }

    func volumeDidUnmount(_ url: URL) async {
        guard isExternalVolume(url) else { return }
        volumeOnline = false
        if var operation = await stateStore.loadOpenOperations(pairID: pair.id).first {
            operation.state = .recoveryRequired
            operation.updatedAt = now()
            operation.errorSummary = "External volume was disconnected during an operation."
            try? await stateStore.saveOperation(operation)
        }
        setPairState(.volumeOffline, detail: "Drive disconnected")
        await refreshLinks()
        scheduleDriveMissingNotification()
    }

    /// Turned on, every project is checked once for what changed meanwhile. Turned off, a running copy still finishes.
    func setAutomatic(_ value: Bool) async {
        guard automatic != value else { return }
        automatic = value
        guard running else { return }
        if value {
            for project in projectValues where !project.explicitlyExcluded {
                await scheduler.requestNow(projectID: project.id, reason: .periodic)
            }
            startEventStreams()
        } else {
            stopEventStreams()
        }
        startSchedulerLoop()
    }

    func syncNow() async {
        // No file events arrive then, so new folders are looked for here.
        if !automatic { await refreshCatalog() }
        for project in projectValues where !project.explicitlyExcluded {
            await scheduler.requestNow(projectID: project.id, reason: .userRequested)
        }
        try? await persistSchedulerState()
        Task {
            await self.processNextDue()
            self.startSchedulerLoop()
        }
    }

    func syncProject(_ projectID: UUID) async {
        await scheduler.requestNow(projectID: projectID, reason: .userRequested)
        try? await persistSchedulerState()
        Task {
            await self.processNextDue()
            self.startSchedulerLoop()
        }
    }

    func verifyNow() async {
        guard let internalRoot, let externalRoot else { return }
        setPairState(.verifying, detail: "Reading both copies")
        let verifier = DevDeepVerifier(
            pair: pair,
            projects: projectValues,
            internalRoot: internalRoot,
            externalRoot: externalRoot,
            capabilities: capabilityValue,
            links: linkValues
        )
        for project in projectValues where !project.explicitlyExcluded && project.residency != .externalResident {
            do {
                let report = try await verifier.verify(pairID: pair.id, projectID: project.id)
                updateProject(project.id, state: report.differences.isEmpty && report.complete ? .clean : .destinationDrift, output: nil, error: nil)
            } catch is CancellationError {
                break
            } catch {
                updateProject(project.id, state: .error, output: nil, error: error.localizedDescription)
            }
        }
        setPairState(.idle)
    }

    func repairLinks() async {
        guard let internalRoot, let externalRoot else { return }
        for link in linkValues where link.state != .healthy {
            _ = try? await linkManager.repair(
                link,
                internalRoot: internalRoot,
                externalRoot: externalRoot,
                externalVolumeIdentifier: pair.externalRoot.volumeIdentifier,
                recreateMissing: pair.configuration.safety.autoRepairMissingLinks
            )
        }
        await refreshLinks()
    }

    func previewPending() async -> DevSyncPlan? {
        guard internalRoot != nil, externalRoot != nil else { return nil }
        let pendingIDs = Set(await scheduler.exportEntries().compactMap(\.projectID))
        var combined = DevSyncPlan(pairID: pair.id)
        for project in projectValues where pendingIDs.contains(project.id) && !project.explicitlyExcluded
            && project.residency != .externalResident && project.residency != .externalOnlyPendingLink {
            guard let output = await plan(for: project.id, paths: nil, fullScan: true, isPreview: true) else {
                combined.scanComplete = false
                combined.deletionsAllowed = false
                continue
            }
            let prefix = project.relativePath.isEmpty ? "" : project.relativePath + "/"
            combined.actions.append(contentsOf: output.plan.actions.map { action in
                var action = action
                action.relativePath = prefix + action.relativePath
                return action
            })
            combined.manifestToExternal.append(contentsOf: output.plan.manifestToExternal.map { prefix + $0 })
            combined.manifestToInternal.append(contentsOf: output.plan.manifestToInternal.map { prefix + $0 })
            combined.summary.add(output.plan.summary)
            combined.scanComplete = combined.scanComplete && output.plan.scanComplete
            combined.deletionsAllowed = combined.deletionsAllowed && output.plan.deletionsAllowed
        }
        return combined
    }

    func previewProject(_ projectID: UUID) async -> DevSyncPlan? {
        await plan(for: projectID, paths: nil, fullScan: true, isPreview: true)?.plan
    }

    func moveToExternal(_ projectID: UUID) async throws {
        guard let project = projectValues.first(where: { $0.id == projectID }) else { throw DevOperationRunnerError.rootUnavailable }
        let result = try await withResidencyMutation(project: project) { context in
            try await DevResidencyConversion.moveToExternal(context, progress: { _ in })
        }
        replaceProject(result.project)
    }

    func bringInternal(_ projectID: UUID) async throws {
        guard let project = projectValues.first(where: { $0.id == projectID }) else { throw DevOperationRunnerError.rootUnavailable }
        let result = try await withResidencyMutation(project: project) { context in
            try await DevResidencyConversion.bringInternal(context, progress: { _ in })
        }
        replaceProject(result.project)
    }

    func setProjectExcluded(_ projectID: UUID, excluded: Bool) async {
        guard let index = projectValues.firstIndex(where: { $0.id == projectID }) else { return }
        projectValues[index].explicitlyExcluded = excluded
        projectValues[index].state = excluded ? .paused : .dirtyBoth
        await saveProjects()
        emitProjects()
        if !excluded { await syncProject(projectID) }
    }

    func includeCandidate(relativePath: String) async {
        guard DevRelativePath.isSafe(relativePath), !projectValues.contains(where: { $0.relativePath == relativePath }) else { return }
        let project = DevProject(pairID: pair.id, relativePath: relativePath, residency: .mirrored, kind: .nonGit, explicitlyIncluded: true)
        let known = projectValues
        projectValues.append(project)
        await saveProjects()
        emitProjects()
        await handOverBaselines(to: [project], from: known)
        await syncProject(project.id)
    }

    /// Runs the deletions that `processNextDue` held back, once.
    func approveDeletions(_ projectID: UUID) async {
        guard let index = projectValues.firstIndex(where: { $0.id == projectID }),
              let count = projectValues[index].pendingDeletionCount else { return }
        approvedDeletions[projectID] = count
        await syncProject(projectID)
    }

    /// Puts one kept version back, or leaves the current file in place. The kept version stays until its retention ends.
    func resolveRecovery(recordID: UUID, restore: Bool) async throws {
        guard let internalRoot, let externalRoot, volumeOnline,
              var operation = await stateStore.loadOpenOperations(pairID: pair.id).first(where: { $0.safetyRecords.contains { $0.id == recordID } }),
              let record = operation.safetyRecords.first(where: { $0.id == recordID }) else { throw DevOperationRunnerError.rootUnavailable }
        guard activeRunner == nil, !isProcessing else { throw syncIsRunningError() }
        isProcessing = true
        defer { isProcessing = false }
        let project = projectValues.first { $0.id == operation.projectID }
        if restore {
            let context = operationContext(project: project, internalRoot: internalRoot, externalRoot: externalRoot)
            let gateKey = pair.externalRoot.volumeIdentifier
            await DevVolumeMutationGate.shared.acquire(gateKey)
            defer { Task { await DevVolumeMutationGate.shared.release(gateKey) } }
            try await DevRecovery.restore(record, of: operation, context: context)
            if let project { try await keepRestoredVersion(record, project: project, internalRoot: internalRoot, externalRoot: externalRoot) }
        }
        operation.safetyRecords.removeAll { $0.id == recordID }
        operation.updatedAt = now()
        if operation.safetyRecords.isEmpty {
            operation.state = .failed
            operation.completedAt = operation.updatedAt
        }
        try await stateStore.saveOperation(operation)
        await refreshRecoveryRecords()
        if let project { await syncProject(project.id) }
    }

    private func syncIsRunningError() -> NSError {
        NSError(domain: "DevSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "A sync is running. Try again when it ends."])
    }

    /// Without this the restored file still matches the last sync, so the next run would replace it again.
    private func keepRestoredVersion(_ record: DevSafetyRecord, project: DevProject, internalRoot: URL, externalRoot: URL) async throws {
        guard var baseline = await stateStore.loadBaseline(projectID: project.id, pairID: pair.id) else { return }
        let prefix = project.relativePath.isEmpty ? "" : project.relativePath + "/"
        guard record.originalRelativePath.hasPrefix(prefix) else { return }
        let path = String(record.originalRelativePath.dropFirst(prefix.count))
        baseline.entries = baseline.entries.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        let otherRoot = record.side == .internal ? externalRoot : internalRoot
        if let other = try? DevSnapshotScanner.signature(of: otherRoot.appendingPathComponent(record.originalRelativePath), includeHash: true),
           other.kind == .file {
            baseline.entries[path] = DevBaselineEntry(signature: other, lastVerifiedAt: now())
        }
        try await stateStore.saveBaseline(baseline, pairID: pair.id)
    }

    private func refreshRecoveryRecords() async {
        statusValue.recoveryRecords = await stateStore.loadOpenOperations(pairID: pair.id)
            .filter { $0.state == .recoveryRequired }
            .flatMap(\.safetyRecords)
        emitStatus()
    }

    /// A folder that becomes its own project keeps its drive copy, so it also takes over what was last synced there.
    private func handOverBaselines(to projects: [DevProject], from known: [DevProject]) async {
        guard let externalRoot else { return }
        let adopted = projects.filter {
            !$0.isRootUnit && ($0.residency == .mirrored || $0.residency == .internalOnlyPendingMirror)
                && Self.isDirectory(externalRoot.devProjectURL($0.relativePath, isDirectory: false))
        }
        guard !adopted.isEmpty else { return }
        let gateKey = pair.externalRoot.volumeIdentifier
        await DevVolumeMutationGate.shared.acquire(gateKey)
        defer { Task { await DevVolumeMutationGate.shared.release(gateKey) } }
        // Deepest first, so a nested new project takes its files before the project around it does.
        for project in adopted.sorted(by: { $0.relativePath.count > $1.relativePath.count }) {
            let parent = known
                .filter { $0.isRootUnit || project.relativePath.hasPrefix($0.relativePath + "/") }
                .max { $0.relativePath.count < $1.relativePath.count }
            guard let parent, let baseline = await stateStore.loadBaseline(projectID: parent.id, pairID: pair.id) else { continue }
            let path = parent.isRootUnit ? project.relativePath : String(project.relativePath.dropFirst(parent.relativePath.count + 1))
            guard let split = Self.splitBaseline(baseline, at: path, for: project.id),
                  (try? await stateStore.saveBaseline(split.child, pairID: pair.id)) != nil else { continue }
            try? await stateStore.saveBaseline(split.parent, pairID: pair.id)
        }
    }

    static func splitBaseline(_ baseline: DevBaseline, at path: String, for projectID: UUID) -> (parent: DevBaseline, child: DevBaseline)? {
        let prefix = path + "/"
        var parent = baseline
        parent.excludedPaths = baseline.excludedPaths?.filter { !$0.hasPrefix(prefix) }
        parent.entries = baseline.entries.filter { $0.key != path && !$0.key.hasPrefix(prefix) }
        guard parent.entries.count < baseline.entries.count || parent.excludedPaths != baseline.excludedPaths else { return nil }
        var child = baseline
        child.excludedPaths = baseline.excludedPaths.map { paths in
            Set(paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
        }
        child.projectID = projectID
        child.entries = [:]
        for (key, entry) in baseline.entries where key.hasPrefix(prefix) {
            child.entries[String(key.dropFirst(prefix.count))] = entry
        }
        return (parent, child)
    }

    /// Setup creates the drive folder for the projects it knows. A project found later needs one as well.
    private func createMirrorFolders(for projects: [DevProject], externalRoot: URL) async {
        for project in projects where !project.isRootUnit && DevRelativePath.isSafe(project.relativePath) {
            let folder = externalRoot.devProjectURL(project.relativePath)
            guard !FileManager.default.fileExists(atPath: folder.path) else { continue }
            // An old record next to an empty folder would read as "everything was deleted on the drive".
            guard (try? await stateStore.deleteBaseline(projectID: project.id, pairID: pair.id)) != nil else { continue }
            do {
                try DevOperationRunner.createDirectory(folder, below: externalRoot)
            } catch {
                updateProject(project.id, state: .error, output: nil, error: error.localizedDescription)
            }
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? DevSnapshotScanner.signature(of: url, includeHash: false))?.kind == .directory
    }

    func repairLink(_ projectID: UUID) async throws {
        guard let internalRoot, let externalRoot,
              let link = linkValues.first(where: { $0.projectID == projectID }) else { throw DevOperationRunnerError.rootUnavailable }
        _ = try await linkManager.repair(
            link,
            internalRoot: internalRoot,
            externalRoot: externalRoot,
            externalVolumeIdentifier: pair.externalRoot.volumeIdentifier,
            recreateMissing: true
        )
        await refreshLinks()
    }

    func adoptLink(relativePath: String) async throws {
        guard let internalRoot, let externalRoot,
              let project = projectValues.first(where: { $0.relativePath == relativePath }) else { throw DevOperationRunnerError.rootUnavailable }
        _ = try await linkManager.adopt(
            userLinkRelativePath: relativePath,
            project: project,
            internalRoot: internalRoot,
            externalRoot: externalRoot,
            externalVolumeIdentifier: pair.externalRoot.volumeIdentifier
        )
        await refreshLinks()
    }

    func decideMissingProject(_ projectID: UUID, decision: DevMissingProjectDecision) async throws {
        guard let project = projectValues.first(where: { $0.id == projectID }), let externalRoot else { throw DevOperationRunnerError.rootUnavailable }
        switch decision {
        case .keepExternalOnly:
            let result = try await withResidencyMutation(project: project) { context in
                try await DevResidencyConversion.convertMissingInternalToExternalResident(context)
            }
            replaceProject(result.project)
        case .bringBackFromExternal:
            var externalResident = project
            externalResident.residency = .externalResident
            let result = try await withResidencyMutation(project: externalResident) { context in
                try await DevResidencyConversion.bringInternal(context, progress: { _ in })
            }
            replaceProject(result.project)
        case .deleteExternalToHistory:
            _ = try await safetyStore.retireProject(
                side: .external,
                projectURL: externalRoot.devProjectURL(project.relativePath, isDirectory: false),
                relativePath: project.relativePath,
                projectID: project.id,
                operationID: UUID(),
                retainDays: pair.configuration.safety.retainDeletesDays
            )
            projectValues.removeAll { $0.id == projectID }
            try await stateStore.saveProjects(projectValues, pairID: pair.id)
            emitProjects()
        }
    }

    func resolveDrift(projectID: UUID, relativePath: String, resolution: DevDriftResolution) async throws {
        guard DevRelativePath.isSafe(relativePath) else { throw DevOperationRunnerError.invalidAction(relativePath) }
        // Like a conflict choice: one run at a time, so Pause and Eject always see the run they must stop.
        await waitForActiveRun()
        guard let project = projectValues.first(where: { $0.id == projectID }),
              let internalRoot, let externalRoot else { throw DevOperationRunnerError.rootUnavailable }
        guard activeRunner == nil, !isProcessing else { throw syncIsRunningError() }
        isProcessing = true
        defer { isProcessing = false }
        let internalURL = internalRoot.devProjectURL(project.relativePath, isDirectory: false).appendingPathComponent(relativePath)
        let externalURL = externalRoot.devProjectURL(project.relativePath, isDirectory: false).appendingPathComponent(relativePath)
        let outcome: DevOperationOutcome
        switch resolution {
        case .adoptExternal:
            let signature = try DevSnapshotScanner.signature(of: externalURL, includeHash: true)
            let current = try? DevSnapshotScanner.signature(of: internalURL, includeHash: true)
            let preconditions = DevActionPreconditions(
                expectedSourceSignature: signature,
                expectedDestinationSignature: current,
                expectDestinationAbsent: current == nil,
                expectedVolumeIdentifier: pair.internalRoot.volumeIdentifier,
                expectedProjectFingerprint: project.identity?.fingerprint,
                expectedParentKind: .directory,
                requiredFreeBytes: Int64(signature.size ?? 0),
                policySchemaVersion: pair.configuration.policySchemaVersion
            )
            var actions: [DevSyncAction] = []
            if current != nil {
                actions.append(DevSyncAction(kind: .stageExistingVersion, destinationSide: .internal, relativePath: relativePath, preconditions: preconditions, reason: "Retain internal version"))
            }
            actions.append(DevSyncAction(kind: .copyPath, destinationSide: .internal, relativePath: relativePath, bytes: Int64(signature.size ?? 0), preconditions: preconditions, reason: "Adopt external version"))
            let syncPlan = DevSyncPlan(pairID: pair.id, projectID: project.id, actions: actions, manifestToInternal: [relativePath])
            outcome = await run(plan: syncPlan, output: emptyOutput(plan: syncPlan), project: project, kind: .reconcile)
        case .overwriteExternal, .restoreToExternal:
            let signature = try DevSnapshotScanner.signature(of: internalURL, includeHash: true)
            let current = try? DevSnapshotScanner.signature(of: externalURL, includeHash: true)
            let preconditions = DevActionPreconditions(
                expectedSourceSignature: signature,
                expectedDestinationSignature: current,
                expectDestinationAbsent: current == nil,
                expectedVolumeIdentifier: pair.externalRoot.volumeIdentifier,
                expectedProjectFingerprint: project.identity?.fingerprint,
                expectedParentKind: .directory,
                requiredFreeBytes: Int64(signature.size ?? 0),
                policySchemaVersion: pair.configuration.policySchemaVersion
            )
            var actions: [DevSyncAction] = []
            if current != nil {
                actions.append(DevSyncAction(kind: .stageExistingVersion, destinationSide: .external, relativePath: relativePath, preconditions: preconditions, reason: "Retain external version"))
            }
            actions.append(DevSyncAction(
                kind: .copyPath,
                destinationSide: .external,
                relativePath: relativePath,
                bytes: Int64(signature.size ?? 0),
                preconditions: preconditions,
                reason: "Resolve external drift"
            ))
            let syncPlan = DevSyncPlan(pairID: pair.id, projectID: project.id, actions: actions, manifestToExternal: [relativePath])
            outcome = await run(plan: syncPlan, output: emptyOutput(plan: syncPlan), project: project, kind: .reconcile)
        }
        guard outcome.operation.state == .committed, outcome.requeuedPaths.isEmpty else {
            throw NSError(domain: "DevSync", code: 1, userInfo: [NSLocalizedDescriptionKey: outcome.error ?? "The drift resolution did not complete. Try again after the path is stable."])
        }
        await syncProject(projectID)
    }

    func resolveConflict(_ conflictID: UUID, resolution: DevConflictResolution) async throws {
        // The status can read idle while a run is still saving, so let that run end first.
        if resolution != .deferred { await waitForActiveRun() }
        guard let conflict = conflictValues.first(where: { $0.id == conflictID && !$0.isResolved }),
              let project = projectValues.first(where: { $0.id == conflict.projectID }),
              let internalRoot, let externalRoot else { throw DevOperationRunnerError.rootUnavailable }
        guard resolution != .deferred else { return }
        let path = conflict.relativePath
        guard DevRelativePath.isSafe(path), !DevRelativePath.isCloudSyncSystemPath(path),
              !conflict.type.blocksWholeProject, project.residency == .mirrored, volumeOnline else {
            throw DevOperationRunnerError.invalidAction(path)
        }
        guard activeRunner == nil, !isProcessing else { throw syncIsRunningError() }
        isProcessing = true
        defer { isProcessing = false }
        let local = internalRoot.devProjectURL(project.relativePath)
        let drive = externalRoot.devProjectURL(project.relativePath)
        let plan = try conflictPlan(conflict, resolution: resolution, project: project, local: local, drive: drive)
        let outcome = await run(plan: plan, output: emptyOutput(plan: plan), project: project, kind: .reconcile)
        defer { setPairState(.idle) }
        guard outcome.operation.state == .committed, outcome.requeuedPaths.isEmpty else {
            if outcome.operation.state == .recoveryRequired { await refreshRecoveryRecords() }
            throw NSError(domain: "DevSync", code: 1, userInfo: [NSLocalizedDescriptionKey: outcome.error ?? "Could not resolve \(path). Check both versions and retry."])
        }
        let remaining = conflictValues.filter { $0.id != conflictID }
        try await stateStore.saveConflicts(remaining, pairID: pair.id)
        conflictValues = remaining
        statusValue.conflictCount = remaining.filter { !$0.isResolved }.count
        emit(.conflicts(pairID: pair.id, conflictValues))
        let stillBlocked = remaining.contains { $0.projectID == project.id && !$0.isResolved }
        updateProject(project.id, state: stillBlocked ? .conflict : .clean, output: nil, error: nil)
        await syncProject(project.id)
    }

    private func conflictPlan(_ conflict: DevConflict, resolution: DevConflictResolution,
                              project: DevProject, local: URL, drive: URL) throws -> DevSyncPlan {
        let path = conflict.relativePath
        var plan = DevSyncPlan(pairID: pair.id, projectID: project.id)
        plan.conflictResolution = resolution
        func append(_ kind: DevSyncActionKind, to side: DevSyncSide, at name: String,
                    source: DevFileSignature? = nil, current: DevFileSignature? = nil, rename: String? = nil) {
            let bytes = kind == .copyPath ? Int64(clamping: source?.size ?? 0) : 0
            let checks = DevActionPreconditions(expectedSourceSignature: source, expectedDestinationSignature: current,
                expectDestinationAbsent: current == nil, expectedVolumeIdentifier: pair.root(for: side).volumeIdentifier,
                expectedProjectFingerprint: project.identity?.fingerprint, expectedParentKind: .directory,
                requiredFreeBytes: bytes, policySchemaVersion: pair.configuration.policySchemaVersion)
            plan.actions.append(DevSyncAction(kind: kind, destinationSide: side, relativePath: name,
                destinationRelativePath: rename, overwritesDestination: kind == .copyPath && current != nil,
                bytes: bytes, preconditions: checks, reason: resolution.displayName))
            if kind == .copyPath {
                if side == .external { plan.manifestToExternal.append(name) }
                else { plan.manifestToInternal.append(name) }
            }
        }
        if resolution == .excludePath {
            append(.forgetBaseline, to: .external, at: path)
            return plan
        }
        func read(_ root: URL, _ name: String) throws -> DevFileSignature? {
            do { return try DevSnapshotScanner.signature(of: root.appendingPathComponent(name), includeHash: true) }
            catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return nil }
        }
        let mine = try read(local, path)
        let theirs = try read(drive, path)
        guard [mine, theirs].compactMap({ $0 }).allSatisfy({ $0.kind == .file || $0.kind == .symlink }) else {
            throw DevOperationRunnerError.invalidAction(path)
        }
        if resolution == .markSame {
            guard let mine, let theirs else { throw DevOperationRunnerError.preconditionChanged(path) }
            append(.establishBaseline, to: .external, at: path, source: mine, current: theirs)
            return plan
        }
        for (expected, actual) in [(conflict.internalSignature, mine), (conflict.externalSignature, theirs)] {
            if expected == nil && actual == nil { continue }
            guard let expected, let actual, expected.quickMatches(actual, toleranceNanoseconds: 0, compareMode: true),
                  expected.contentHash == nil || expected.contentHash == actual.contentHash else {
                throw DevOperationRunnerError.preconditionChanged(path)
            }
        }
        let destination: DevSyncSide = resolution == .keepExternal || (resolution == .keepBoth && mine == nil) ? .internal : .external
        let source = destination == .external ? mine : theirs
        let current = destination == .external ? theirs : mine
        if let current {
            append(.stageExistingVersion, to: destination, at: path, current: current)
            if resolution == .keepBoth, source != nil {
                let ext = (path as NSString).pathExtension
                let stem = (path as NSString).deletingPathExtension
                var copy: String?
                for index in 1...1000 {
                    let suffix = index == 1 ? "" : " \(index)"
                    let candidate = stem + " (external conflict\(suffix))" + (ext.isEmpty ? "" : "." + ext)
                    if try read(local, candidate) == nil, try read(drive, candidate) == nil {
                        copy = candidate
                        break
                    }
                }
                guard let copy else { throw DevOperationRunnerError.invalidAction(path) }
                append(.movePath, to: .external, at: path, current: current, rename: copy)
                append(.copyPath, to: .internal, at: copy, source: current)
            }
        }
        if let source {
            append(.copyPath, to: destination, at: path, source: source, current: current)
        } else if let current {
            append(.deletePath, to: destination, at: path, current: current)
        } else {
            throw DevOperationRunnerError.preconditionChanged(path)
        }
        return plan
    }

    func explain(projectID: UUID, relativePath: String) async -> DevFilePolicyDecision? {
        guard let project = projectValues.first(where: { $0.id == projectID }),
              let internalRoot else { return nil }
        let projectURL = internalRoot.devProjectURL(project.relativePath, isDirectory: false)
        let url = projectURL.appendingPathComponent(relativePath)
        guard let signature = try? DevSnapshotScanner.signature(of: url, includeHash: false) else { return nil }
        let policy = await makePolicy(project: project, projectURL: projectURL)
        return policy.decide(relativePath: relativePath, kind: signature.kind, size: Int64(signature.size ?? 0), isInsideGitDirectory: relativePath == ".git" || relativePath.hasPrefix(".git/"))
    }

    /// Mirrored files that the new policy would stop tracking on both sides.
    func mirrorDropCount(policy: DevSyncConfiguration.Policy) async -> Int? {
        // At offline startup the paired roots are unset, but the Mac and saved baseline can still provide a preview.
        guard case .available(let internalRoot) = DevSyncRoots.resolve(pair.internalRoot) else { return nil }
        var count = 0
        for project in projectValues {
            guard let baseline = await stateStore.loadBaseline(projectID: project.id, pairID: pair.id) else { continue }
            let policyEngine = await makePolicy(project: project, projectURL: internalRoot.devProjectURL(project.relativePath, isDirectory: false), policy: policy)
            var dropped = Set<String>()
            for path in baseline.entries.keys.sorted() {
                guard let signature = baseline.entries[path]?.signature else { continue }
                let underDropped = sequence(first: path, next: DevRelativePath.parent).dropFirst().contains { dropped.contains($0) }
                if !underDropped {
                    let decision = policyEngine.decide(relativePath: path, kind: signature.kind, size: Int64(signature.size ?? 0), isInsideGitDirectory: path == ".git" || path.hasPrefix(".git/"))
                    guard !decision.included, decision.reason != .cloudSyncInternalPath, decision.reason != .managedLink else { continue }
                }
                dropped.insert(path)
                if signature.kind != .directory { count += 1 }
            }
        }
        return count
    }

    func updateConfiguration(_ configuration: DevSyncConfiguration) async throws {
        let previous = pair
        pair.configuration = configuration
        pair.updatedAt = now()
        do { try await savePair() }
        catch { pair = previous; throw error }
        let entries = await scheduler.exportEntries()
        scheduler = DevDirtyScheduler(timing: configuration.timing, performance: configuration.performance, now: now)
        await scheduler.importEntries(entries)
        safetyStore = DevSafetyStore(pair: pair, stateStore: stateStore)
        linkManager = DevManagedLinkManager(pair: pair, stateStore: stateStore)
        for project in projectValues { await scheduler.requestNow(projectID: project.id, reason: .policyChanged) }
        Task {
            await self.processNextDue()
            self.startSchedulerLoop()
        }
    }

    func status() -> DevPairStatus { statusValue }
    func projects() -> [DevProject] { projectValues }
    func conflicts() -> [DevConflict] { conflictValues }
    func links() -> [DevManagedLink] { linkValues }
    func capabilities() -> DevPairCapabilities { capabilityValue }

    func noteEvents(side: DevSyncSide, relativePaths: [String], at date: Date? = nil) async {
        let projects = projectValues
        var relativePaths = relativePaths
        if let root = side == .internal ? internalRoot : externalRoot {
            let tolerance = capabilityValue.timestampToleranceNanoseconds
            var kept: [String] = []
            for path in relativePaths {
                let actual = try? DevSnapshotScanner.signature(of: root.appendingPathComponent(path), includeHash: false)
                if await ledger.consume(side: side, relativePath: path, actual: actual, toleranceNanoseconds: tolerance, now: date ?? now()) { continue }
                kept.append(path)
            }
            relativePaths = kept
            guard !relativePaths.isEmpty else { return }
        }
        let resolve: @Sendable (String) -> UUID? = { path in
            projects
                .filter { $0.relativePath.isEmpty || path == $0.relativePath || path.hasPrefix($0.relativePath + "/") }
                .max { $0.relativePath.count < $1.relativePath.count }?.id
        }
        await scheduler.noteEvents(side: side, relativePaths: relativePaths, projectResolver: resolve, at: date)
        let rootUnitID = projects.first { $0.isRootUnit }?.id
        let rootUnitPaths = relativePaths.filter { resolve($0) == rootUnitID }
        if rootUnitID != nil, !rootUnitPaths.isEmpty {
            await scheduler.noteEvents(side: side, relativePaths: rootUnitPaths, projectResolver: { _ in nil }, at: date)
        }
        markDirty(Set(relativePaths.compactMap(resolve)), side: side)
        try? await persistSchedulerState()
        startSchedulerLoop()
    }

    private func markDirty(_ projectIDs: Set<UUID>, side: DevSyncSide) {
        var changed = false
        for index in projectValues.indices where projectIDs.contains(projectValues[index].id) {
            let current = projectValues[index].state
            let next: DevProjectState
            switch (current, side) {
            case (.clean, .internal): next = .dirtyInternal
            case (.clean, .external): next = .dirtyExternal
            case (.dirtyInternal, .external), (.dirtyExternal, .internal): next = .dirtyBoth
            default: continue
            }
            projectValues[index].state = next
            changed = true
        }
        guard changed else { return }
        queueProjectSave()
        emitProjects()
    }

    private func resolveRootsAndCapabilities(forceProbe: Bool) async -> Bool {
        switch (DevSyncRoots.resolve(pair.internalRoot), DevSyncRoots.resolve(pair.externalRoot)) {
        case (.available(let internalURL), .available(let externalURL)):
            internalRoot = internalURL
            externalRoot = externalURL
        case (_, .identityMismatch):
            volumeOnline = false
            setPairState(.blocked, detail: "Wrong drive", error: "Wrong drive")
            return false
        default:
            volumeOnline = false
            setPairState(.volumeOffline, detail: "Drive unavailable")
            scheduleDriveMissingNotification()
            return false
        }
        volumeOnline = true
        capabilityValue = await stateStore.loadCapabilities(pairID: pair.id)
        let stale = capabilityValue.probedAt.map { now().timeIntervalSince($0) > 86_400 } ?? true
        if forceProbe || stale, let internalRoot, let externalRoot {
            let internalVolume = await Task.detached(priority: .utility) { DevVolumeProbe.probe(rootURL: internalRoot, probeDirectory: internalRoot) }.value
            let externalVolume = await Task.detached(priority: .utility) { DevVolumeProbe.probe(rootURL: externalRoot, probeDirectory: externalRoot) }.value
            let rsync = try? await DevRsyncProbe.probe(executable: rsyncExecutable, selfTestDirectory: externalRoot)
            capabilityValue = DevPairCapabilities(internalVolume: internalVolume, externalVolume: externalVolume, rsync: rsync, probedAt: now())
            try? await stateStore.saveCapabilities(capabilityValue, pairID: pair.id)
            emit(.capabilities(pairID: pair.id, capabilityValue))
        }
        if capabilityValue.externalVolume?.isReadOnly == true {
            setPairState(.blocked, detail: "External drive is read-only", error: "External drive is read-only")
            return false
        }
        return true
    }

    private func recoverOpenOperations() async {
        guard let internalRoot, let externalRoot else { return }
        for var operation in await stateStore.loadOpenOperations(pairID: pair.id) {
            let project = projectValues.first { $0.id == operation.projectID }
            let context = operationContext(project: project, internalRoot: internalRoot, externalRoot: externalRoot)
            switch await DevRecovery.recover(operation: operation, context: context) {
            case .commitVerified(let paths):
                guard let project else { continue }
                var baseline = await stateStore.loadBaseline(projectID: project.id, pairID: pair.id)
                    ?? DevBaseline(projectID: project.id)
                for action in operation.plan.actions where paths.contains(action.relativePath) {
                    if let signature = action.preconditions.expectedSourceSignature {
                        baseline.entries[action.relativePath] = DevBaselineEntry(signature: signature, lastVerifiedAt: now())
                    }
                }
                try? await stateStore.saveBaseline(baseline, pairID: pair.id)
                operation.state = .committed
                operation.updatedAt = now()
                operation.completedAt = operation.updatedAt
                try? await stateStore.saveOperation(operation)
            case .rollbackSafety:
                operation.state = .failed
                operation.updatedAt = now()
                operation.completedAt = operation.updatedAt
                try? await stateStore.saveOperation(operation)
            case .replan:
                operation.state = .failed
                operation.updatedAt = now()
                operation.completedAt = operation.updatedAt
                try? await stateStore.saveOperation(operation)
                if let projectID = operation.projectID { await scheduler.requestNow(projectID: projectID, reason: .recovery) }
            case .leaveForUser(let reason):
                setPairState(.blocked, detail: reason, error: reason)
                notifyOnce(.operationFailed, title: "Dev Sync kept earlier versions", body: "Open Dev Sync to choose which version stays.")
            }
        }
        await refreshRecoveryRecords()
    }

    private func refreshCatalog() async {
        guard let internalRoot, let externalRoot else { return }
        setPairState(.planning, detail: "Discovering projects")
        let links = await linkManager.links()
        async let internalDiscovery = DevProjectDiscovery.discover(
            root: internalRoot,
            side: .internal,
            configuration: pair.configuration.discovery,
            managedLinkPaths: Set(links.map(\.linkRelativePath)),
            otherRoot: externalRoot
        )
        async let externalDiscovery = DevProjectDiscovery.discover(
            root: externalRoot,
            side: .external,
            configuration: pair.configuration.discovery,
            managedLinkPaths: [],
            otherRoot: internalRoot
        )
        let internalResult = await internalDiscovery
        let externalResult = await externalDiscovery
        var internalIdentities: [String: DevProjectIdentity] = [:]
        var externalIdentities: [String: DevProjectIdentity] = [:]
        for project in internalResult.projects where project.kind != .nonGit {
            internalIdentities[project.relativePath] = await DevGit.identity(projectURL: project.url)
        }
        for project in externalResult.projects where project.kind != .nonGit {
            externalIdentities[project.relativePath] = await DevGit.identity(projectURL: project.url)
        }
        let output = DevCatalogPlanner.plan(DevCatalogInput(
            pair: pair,
            knownProjects: projectValues,
            internalDiscovery: internalResult,
            externalDiscovery: externalResult,
            links: links,
            internalIdentities: internalIdentities,
            externalIdentities: externalIdentities,
            excludedProjectPaths: Set(projectValues.filter(\.explicitlyExcluded).map(\.relativePath)),
            includedCandidatePaths: Set(projectValues.filter(\.explicitlyIncluded).map(\.relativePath)),
            adoptedLinkPaths: Set(links.filter(\.adoptedFromUserLink).map(\.linkRelativePath)),
            linkableExternalDirectories: await linkableDirectories(externalResult.externalOnlyDirectories, links: links)
        ))
        let known = projectValues
        projectValues = output.projects
        conflictValues = mergeConflicts(conflictValues, output.conflicts)
        await saveProjects()
        await handOverBaselines(to: output.projects.filter { project in !known.contains { $0.id == project.id } }, from: known)
        await createMirrorFolders(for: output.projectsToMirror, externalRoot: externalRoot)
        try? await stateStore.saveConflicts(conflictValues, pairID: pair.id)
        emitProjects()
        emit(.conflicts(pairID: pair.id, conflictValues))
        await createPendingLinks()
        if internalResult.complete && externalResult.complete {
            await handleMissingProjects(output.missingProjects)
        }
    }

    private func linkableDirectories(_ candidates: [String], links: [DevManagedLink]) async -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let linked = Set(links.map(\.linkRelativePath))
        let known = Set(projectValues.map(\.relativePath))
        var rootBaseline: DevBaseline?
        if let rootUnit = projectValues.first(where: { $0.isRootUnit }) {
            rootBaseline = await stateStore.loadBaseline(projectID: rootUnit.id, pairID: pair.id)
        }
        return Set(candidates.filter { path in
            guard !linked.contains(path), !known.contains(path) else { return false }
            guard let rootBaseline else { return true }
            return rootBaseline.entries[path] == nil && !rootBaseline.entries.keys.contains { $0.hasPrefix(path + "/") }
        })
    }

    private func createPendingLinks() async {
        guard let internalRoot, let externalRoot, volumeOnline else { return }
        let knownProjectPaths = Set(projectValues.map(\.relativePath).filter { !$0.isEmpty })
        var changed = false
        for index in projectValues.indices
        where projectValues[index].residency == .externalOnlyPendingLink && !projectValues[index].explicitlyExcluded {
            changed = true
            do {
                _ = try await linkManager.create(
                    project: projectValues[index],
                    internalRoot: internalRoot,
                    externalRoot: externalRoot,
                    externalVolumeIdentifier: pair.externalRoot.volumeIdentifier,
                    knownProjectPaths: knownProjectPaths
                )
                projectValues[index].residency = .externalResident
                projectValues[index].state = .clean
                projectValues[index].lastError = nil
                projectValues[index].lastSuccessAt = now()
            } catch DevManagedLinkError.internalPathExists(let kind) {
                projectValues[index].state = .linkMissing
                projectValues[index].lastError = "A \(kind.rawValue) already exists at the internal path. Dev Sync keeps it. Move it aside or exclude the project."
            } catch {
                projectValues[index].state = .linkMissing
                projectValues[index].lastError = "The managed link could not be created: \(error)"
            }
        }
        guard changed else { return }
        await saveProjects()
        emitProjects()
        await refreshLinks()
    }

    private func handleMissingProjects(_ missing: [DevProject]) async {
        for project in missing where project.residency == .mirrored {
            if pair.mode == .devOneWay {
                if let result = try? await withResidencyMutation(project: project, operation: { context in
                    try await DevResidencyConversion.convertMissingInternalToExternalResident(context)
                }) {
                    replaceProject(result.project)
                }
            } else if let index = projectValues.firstIndex(where: { $0.id == project.id }) {
                projectValues[index].state = .missing
            }
        }
        await saveProjects()
        emitProjects()
    }

    private func refreshLinks() async {
        guard let internalRoot else { return }
        let refreshed = try? await linkManager.refreshStates(
            internalRoot: internalRoot,
            externalRoot: volumeOnline ? externalRoot : nil,
            externalVolumeIdentifier: volumeOnline ? pair.externalRoot.volumeIdentifier : nil
        )
        if let refreshed {
            linkValues = refreshed
        } else {
            linkValues = await linkManager.links()
        }
        emit(.links(pairID: pair.id, linkValues))
        syncExternalResidentProjectStates()
        if linkValues.contains(where: { $0.state != .healthy && $0.state != .offline }) {
            notifyOnce(.managedLinkBroken, title: "A Dev Sync link needs repair", body: "Open Dev Sync to review the managed link.")
        }
    }

    private func syncExternalResidentProjectStates() {
        var changed = false
        for index in projectValues.indices where projectValues[index].residency == .externalResident && !projectValues[index].explicitlyExcluded {
            let linkState = linkValues.first { $0.projectID == projectValues[index].id }?.state
            let next: DevProjectState
            switch linkState {
            case .healthy: next = .clean
            case .offline: next = .linkOffline
            case .missing, .replaced, .wrongTarget, nil: next = .linkMissing
            }
            let target = volumeOnline ? next : .linkOffline
            guard projectValues[index].state != target else { continue }
            projectValues[index].state = target
            changed = true
        }
        guard changed else { return }
        queueProjectSave()
        emitProjects()
    }

    private func startEventStreams() {
        guard automatic, running, volumeOnline, !unmounting, internalStream == nil, externalStream == nil,
              let internalRoot, let externalRoot else { return }
        let cursors = Task { await stateStore.loadCursors(pairID: pair.id) }
        Task { [self] in
            let stored = await cursors.value
            // State can change during the await; stop() and volumeWillUnmount() run on this same actor.
            guard self.automatic, self.running, self.volumeOnline, !self.unmounting, self.internalStream == nil, self.externalStream == nil else { return }
            let internalCursor = stored.first { $0.side == .internal && $0.volumeIdentifier == self.pair.internalRoot.volumeIdentifier }
            let externalCursor = stored.first { $0.side == .external && $0.volumeIdentifier == self.pair.externalRoot.volumeIdentifier }
            let queue = DispatchQueue(label: "DevSync.Events.\(self.pair.id.uuidString)")
            // One ordered channel: both streams yield from one serial queue and one consumer applies batches in order.
            let (batches, continuation) = AsyncStream.makeStream(of: (DevSyncSide, DevEventBatch).self)
            self.eventContinuation = continuation
            self.eventConsumer = Task { [weak self] in
                for await (side, batch) in batches {
                    guard let self else { return }
                    await self.handle(batch: batch, side: side, root: side == .internal ? internalRoot : externalRoot)
                }
            }
            self.internalStream = DevEventStream(rootURL: internalRoot, sinceEventID: internalCursor?.lastEventID, latencySeconds: self.pair.configuration.timing.fseventsLatencySeconds, queue: queue) { batch in
                _ = continuation.yield((DevSyncSide.internal, batch))
            }
            self.externalStream = DevEventStream(rootURL: externalRoot, sinceEventID: externalCursor?.lastEventID, latencySeconds: self.pair.configuration.timing.fseventsLatencySeconds, queue: queue) { batch in
                _ = continuation.yield((DevSyncSide.external, batch))
            }
            _ = self.internalStream?.start()
            _ = self.externalStream?.start()
        }
    }

    private func stopEventStreams() {
        internalStream?.stop()
        externalStream?.stop()
        internalStream = nil
        externalStream = nil
        eventContinuation?.finish()
        eventContinuation = nil
        eventConsumer?.cancel()
        eventConsumer = nil
    }

    private func handle(batch: DevEventBatch, side: DevSyncSide, root: URL) async {
        guard running else { return }
        unsavedCursors[side] = DevEventCursor(pairID: pair.id, side: side, volumeIdentifier: pair.root(for: side).volumeIdentifier, lastEventID: batch.lastEventID, updatedAt: now())
        if now().timeIntervalSince(cursorsSavedAt) >= Self.cursorSaveIntervalSeconds {
            await saveCursors()
        }
        if batch.mustRescanRoot {
            await scheduler.noteFullRescan(side: side, projectID: nil, reason: .droppedEvents)
            startSchedulerLoop()
        } else {
            let rootPath = root.standardizedFileURL.path
            let paths = batch.events.compactMap { event -> String? in
                let path = URL(fileURLWithPath: event.path).standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { return nil }
                return String(path.dropFirst(rootPath.count + 1))
            }
            await noteEvents(side: side, relativePaths: paths)
        }
    }

    private func startSchedulerLoop() {
        guard running else { return }
        schedulerWakeVersion &+= 1
        schedulerSleepTask?.cancel()
        guard schedulerLoop == nil else { return }
        schedulerLoop = Task { [weak self] in
            guard let self else { return }
            await self.runSchedulerLoop()
        }
    }

    private func runSchedulerLoop() async {
        while !Task.isCancelled {
            let version = schedulerWakeVersion
            let nextDue = if !paused && volumeOnline {
                await scheduler.nextDueDate(byHandOnly: !automatic)
            } else {
                Optional<Date>.none
            }
            guard !Task.isCancelled, running else { break }
            let delay = nextDue.map { max(0.2, $0.timeIntervalSince(now())) } ?? 3_600
            let sleep = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
            schedulerSleepTask = sleep
            if version != schedulerWakeVersion { sleep.cancel() }
            await sleep.value
            if version == schedulerWakeVersion { schedulerSleepTask = nil }
            guard !Task.isCancelled, running else { break }
            guard version == schedulerWakeVersion else { continue }
            await processNextDue()
        }
    }

    private func processNextDue() async {
        guard running, !paused, volumeOnline, activeRunner == nil, !isProcessing else { return }
        // Set before the first await: Sync Now and the scheduler loop can both arrive here.
        isProcessing = true
        defer { isProcessing = false }
        // A refused eject leaves `unmounting` set, and that must not stop later runs.
        let wasUnmounting = unmounting
        guard let due = nextGeneration(await scheduler.due(byHandOnly: !automatic)) else {
            if statusValue.state == .debouncing { setPairState(.idle) }
            return
        }
        if pair.configuration.power.pauseOnLowPowerMode,
           lowPowerModeEnabled(),
           due.reason != .userRequested {
            setPairState(.paused, detail: "Low Power Mode")
            return
        }
        guard let generation = await scheduler.begin(projectID: due.projectID) else { return }
        if generation.projectID == DevDirtyScheduler.discoveryProjectID {
            await refreshCatalog()
            await scheduler.complete(projectID: generation.projectID)
            try? await persistSchedulerState()
            if statusValue.state == .planning { setPairState(.idle) }
            return
        }
        activeGeneration = generation
        guard let output = await plan(for: generation.projectID, paths: generation.paths, fullScan: generation.requiresFullScan),
              let project = projectValues.first(where: { $0.id == generation.projectID }) else {
            if DevSyncRules.requeuesUnplanned(projectValues.first { $0.id == generation.projectID }, rootsAvailable: internalRoot != nil && externalRoot != nil) {
                await scheduler.requeue(generation)
            } else {
                await scheduler.complete(projectID: generation.projectID)
            }
            activeGeneration = nil
            return
        }
        // Planning takes a while. Pause, stop and eject find no runner to cancel until the run starts.
        guard running, !paused, volumeOnline, unmounting == wasUnmounting else {
            await scheduler.requeue(generation)
            activeGeneration = nil
            if running { setPairState(paused ? .paused : .volumeOffline) }
            try? await persistSchedulerState()
            return
        }
        if pair.configuration.safety.wholeProjectDeleteRequiresConfirmation, output.newTombstones.count > 1,
           let deletions = DevReconciliationPlanner.deletionsToApprove(output, baseline: await stateStore.loadBaseline(projectID: project.id, pairID: pair.id)),
           deletions > approvedDeletions[project.id, default: 0] {
            updateProject(project.id, state: .paused, output: output, error: "Many files are gone from one side.", pendingDeletions: deletions)
            notifyOnce(.blockedByConflict, title: "Dev Sync needs a decision", body: "Many files are gone from one side of \(project.displayName).")
            await scheduler.complete(projectID: generation.projectID)
            activeGeneration = nil
            setPairState(.idle)
            try? await persistSchedulerState()
            return
        }
        if pair.configuration.power.largeTransfersRequirePower, generation.reason != .userRequested,
           output.plan.summary.copyToExternalBytes + output.plan.summary.copyToInternalBytes >= pair.configuration.performance.largeFileWarningBytes,
           onBattery() {
            await scheduler.requeue(generation, backoff: true)
            activeGeneration = nil
            setPairState(.paused, detail: "Waiting for power")
            try? await persistSchedulerState()
            return
        }
        let hasExecutablePlan = output.plan.hasMutations || output.plan.actions.contains(where: { $0.kind == .establishBaseline })
        if [.waitingForGit, .waitingForQuiet].contains(output.projectState), !hasExecutablePlan {
            if output.warnings.contains(.gitUnavailable) {
                updateProject(project.id, state: .waitingForGit, output: output, error: DevProjectWarning.gitUnavailable.displayName)
            }
            await scheduler.requeue(generation)
            activeGeneration = nil
            return
        }
        if hasExecutablePlan {
            let kind: DevOperationKind = pair.hasCompletedFirstRun ? .reconcile : .firstRun
            let outcome = await run(plan: output.plan, output: output, project: project, kind: kind)
            await finish(generation: generation, project: project, outcome: outcome, output: output)
            if [.waitingForGit, .waitingForQuiet].contains(output.projectState) {
                updateProject(project.id, state: output.projectState, output: output, error: nil)
                await scheduler.requeue(generation)
            }
        } else {
            recordDrift(output.driftPaths, projectID: project.id)
            if !output.newConflicts.isEmpty { await recordConflicts(output.newConflicts) }
            approvedDeletions[project.id] = nil
            updateProject(project.id, state: output.projectState, output: output, error: nil)
            if output.projectState == .conflict {
                notifyOnce(.blockedByConflict, title: "Dev Sync needs a decision", body: "A conflict is blocking automatic synchronization.")
            }
            await scheduler.complete(projectID: generation.projectID)
            pair.lastFullReconcileAt = generation.requiresFullScan ? now() : pair.lastFullReconcileAt
            try? await savePair()
            setPairState(.idle)
        }
        activeGeneration = nil
        try? await persistSchedulerState()
    }

    private func plan(for projectID: UUID, paths: Set<String>?, fullScan: Bool, isPreview: Bool = false) async -> DevPlannerOutput? {
        guard var candidate = projectValues.first(where: { $0.id == projectID }),
              !candidate.explicitlyExcluded, candidate.residency != .externalResident,
              let internalRoot, let externalRoot else { return nil }
        // A paused project plans no deletions, but here they are what waits for the user.
        if candidate.pendingDeletionCount != nil { candidate.state = .dirtyBoth }
        let project = candidate
        let fullScan = fullScan || project.pendingDeletionCount != nil
        let internalProject = internalRoot.devProjectURL(project.relativePath, isDirectory: false)
        let externalProject = externalRoot.devProjectURL(project.relativePath, isDirectory: false)
        let gitDirectoryRelativePath = project.topology?.gitDirectory ?? ".git"
        let hasGitLock = project.kind != .nonGit && !DevGit.activeLocks(
            projectURL: internalProject,
            gitDirectory: internalProject.appendingPathComponent(gitDirectoryRelativePath)
        ).isEmpty
        if !isPreview { setPairState(.planning, detail: project.name) }
        let baseline = await stateStore.loadBaseline(projectID: project.id, pairID: pair.id)
        let limited = fullScan ? nil : projectPaths(paths, project: project)
        let policy = await makePolicy(project: project, projectURL: internalProject)
        if [.gitRepository, .gitLinkedWorktree].contains(project.kind) && !policy.gitAvailable {
            let plan = DevSyncPlan(pairID: pair.id, projectID: project.id, scanComplete: false, deletionsAllowed: false)
            var output = emptyOutput(plan: plan, state: .waitingForGit)
            output.warnings = project.warnings.filter { $0 != .gitUnavailable } + [.gitUnavailable]
            return output
        }
        async let internalScan = scan(projectURL: internalProject, project: project, policy: policy, baseline: baseline, limit: limited, hashPaths: [])
        async let externalScan = scan(projectURL: externalProject, project: project, policy: policy, baseline: baseline, limit: limited, hashPaths: [], external: true)
        var internalSnapshot = await internalScan
        var externalSnapshot = await externalScan
        if hasGitLock {
            internalSnapshot = deferringGitMetadata(internalSnapshot, baseline: baseline, gitDirectory: gitDirectoryRelativePath)
            externalSnapshot = deferringGitMetadata(externalSnapshot, baseline: baseline, gitDirectory: gitDirectoryRelativePath)
        }
        let stableInternalSnapshot = internalSnapshot
        let stableExternalSnapshot = externalSnapshot
        async let unstableInternal = unstablePaths(projectURL: internalProject, project: project, snapshot: stableInternalSnapshot, policy: policy, baseline: baseline)
        async let unstableExternal = unstablePaths(projectURL: externalProject, project: project, snapshot: stableExternalSnapshot, policy: policy, baseline: baseline)
        let unstableSets = await (unstableInternal, unstableExternal)
        let unstablePaths = unstableSets.0.union(unstableSets.1)
        let tombstones = await stateStore.loadTombstones(pairID: pair.id).filter { $0.projectID == project.id }
        let conflicts = conflictValues.filter { $0.projectID == project.id && $0.resolvedAt == nil }
        var output = DevReconciliationPlanner.plan(DevPlannerInput(
            pair: pair,
            project: project,
            baseline: baseline,
            internalSnapshot: internalSnapshot,
            externalSnapshot: externalSnapshot,
            tombstones: tombstones,
            unresolvedConflicts: conflicts,
            capabilities: capabilityValue,
            unstablePaths: unstablePaths,
            now: now()
        ))
        if !output.needsHashes.isEmpty {
            let neededHashes = output.needsHashes
            async let hashedInternal = scan(projectURL: internalProject, project: project, policy: policy, baseline: baseline, limit: limited, hashPaths: neededHashes)
            async let hashedExternal = scan(projectURL: externalProject, project: project, policy: policy, baseline: baseline, limit: limited, hashPaths: neededHashes, external: true)
            internalSnapshot = await hashedInternal
            externalSnapshot = await hashedExternal
            if hasGitLock {
                internalSnapshot = deferringGitMetadata(internalSnapshot, baseline: baseline, gitDirectory: gitDirectoryRelativePath)
                externalSnapshot = deferringGitMetadata(externalSnapshot, baseline: baseline, gitDirectory: gitDirectoryRelativePath)
            }
            output = DevReconciliationPlanner.plan(DevPlannerInput(
                pair: pair,
                project: project,
                baseline: baseline,
                internalSnapshot: internalSnapshot,
                externalSnapshot: externalSnapshot,
                tombstones: tombstones,
                unresolvedConflicts: conflicts,
                capabilities: capabilityValue,
                unstablePaths: unstablePaths,
                now: now()
            ))
        }
        output.warnings.removeAll { $0 == .gitUnavailable }
        if hasGitLock { output.projectState = .waitingForGit }
        return output
    }

    private func deferringGitMetadata(
        _ snapshot: DevSnapshot?,
        baseline: DevBaseline?,
        gitDirectory: String
    ) -> DevSnapshot? {
        guard var snapshot else { return nil }
        let isGitPath: (String) -> Bool = { $0 == gitDirectory || $0.hasPrefix(gitDirectory + "/") }
        snapshot.entries = snapshot.entries.filter { !isGitPath($0.key) }
        snapshot.excluded = snapshot.excluded.filter { !isGitPath($0.key) }
        for (path, entry) in baseline?.entries ?? [:] where isGitPath(path) {
            snapshot.entries[path] = entry.signature
        }
        snapshot.collisions.removeAll { $0.contains(where: isGitPath) }
        return snapshot
    }

    private func unstablePaths(
        projectURL: URL,
        project: DevProject,
        snapshot: DevSnapshot?,
        policy: DevFilePolicyEngine,
        baseline: DevBaseline?
    ) async -> Set<String> {
        guard let snapshot else { return [] }
        let gitDirectory = project.topology?.gitDirectory
        let stableWindow = pair.configuration.timing.largeFileQuietSeconds
        let tolerance = capabilityValue.timestampToleranceNanoseconds
        return await withTaskGroup(of: String?.self, returning: Set<String>.self) { group in
            for (path, signature) in snapshot.entries where signature.kind == .file {
                // Unchanged since the last sync, so there is nothing to copy and nothing to wait for.
                if let known = baseline?.entries[path]?.signature,
                   known.quickMatches(signature, toleranceNanoseconds: tolerance, compareMode: false) { continue }
                let insideGit = gitDirectory.map { path == $0 || path.hasPrefix($0 + "/") } ?? false
                let size = signature.size.flatMap(Int64.init(exactly:)) ?? Int64.max
                let decision = policy.decide(relativePath: path, kind: .file, size: size, isInsideGitDirectory: insideGit)
                guard decision.requiresStableWindow else { continue }
                group.addTask {
                    await DevSnapshotScanner.isStable(
                        url: projectURL.appendingPathComponent(path),
                        previous: signature,
                        windowSeconds: stableWindow
                    ) ? nil : path
                }
            }
            var paths: Set<String> = []
            for await path in group {
                if let path { paths.insert(path) }
            }
            return paths
        }
    }

    private func scan(
        projectURL: URL,
        project: DevProject,
        policy: DevFilePolicyEngine,
        baseline: DevBaseline?,
        limit: Set<String>?,
        hashPaths: Set<String>,
        external: Bool = false
    ) async -> DevSnapshot? {
        guard FileManager.default.fileExists(atPath: projectURL.path) else { return nil }
        let partial = await DevSnapshotScanner.scan(
            projectURL: projectURL,
            policy: policy,
            gitDirectoryRelativePath: project.topology?.gitDirectory,
            managedLinkPaths: subtreePaths(linkValues.map(\.linkRelativePath), under: project),
            nestedProjectPaths: subtreePaths(projectValues.filter { $0.id != project.id }.map(\.relativePath), under: project),
            collisionKeyCaseInsensitive: capabilityValue.externalVolume?.isCaseSensitive == false,
            hashPaths: hashPaths,
            limitToPaths: limit
        )
        guard let limit, let baseline else { return partial }
        var entries = baseline.entries.mapValues { external ? ($0.acceptedExternalSignature ?? $0.signature) : $0.signature }
        for path in limit {
            entries = entries.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        }
        entries.merge(partial.entries) { _, current in current }
        return DevSnapshot(
            entries: entries,
            excluded: partial.excluded,
            unreadablePaths: partial.unreadablePaths,
            complete: partial.complete,
            collisions: partial.collisions,
            includedBytes: partial.includedBytes,
            excludedBytes: partial.excludedBytes,
            scannedAt: partial.scannedAt
        )
    }

    private func subtreePaths(_ paths: [String], under project: DevProject) -> Set<String> {
        let prefix = project.relativePath.isEmpty ? "" : project.relativePath + "/"
        return Set(paths.compactMap { path in
            guard !path.isEmpty, path.hasPrefix(prefix), path != project.relativePath else { return nil }
            return String(path.dropFirst(prefix.count))
        })
    }

    private func makePolicy(project: DevProject, projectURL: URL, policy: DevSyncConfiguration.Policy? = nil) async -> DevFilePolicyEngine {
        let excluded = await stateStore.loadBaseline(projectID: project.id, pairID: pair.id)?.excludedPaths ?? []
        let manifest = project.kind == .nonGit
            ? nil
            : try? await DevGit.workingTreeManifest(projectURL: projectURL).reduce(into: Set<String>()) { $0.insert($1) }
        let tracked = project.kind == .nonGit ? nil : try? await DevGit.trackedPaths(projectURL: projectURL)
        return DevFilePolicyEngine(
            policy: policy ?? pair.configuration.policy,
            projectKind: project.kind,
            gitDirectoryRelativePath: project.topology?.gitDirectory,
            gitTracked: tracked ?? manifest,
            gitManifest: manifest,
            gitIgnored: nil,
            gitAvailable: manifest != nil && tracked != nil,
            projectIgnoreRules: [],
            excludedPaths: excluded
        )
    }

    private func run(plan: DevSyncPlan, output: DevPlannerOutput, project: DevProject, kind: DevOperationKind) async -> DevOperationOutcome {
        guard let internalRoot, let externalRoot else {
            return DevOperationOutcome(operation: DevOperation(pairID: pair.id, projectID: project.id, kind: kind, state: .failed, plan: plan), committedPaths: [], requeuedPaths: plan.actions.map(\.relativePath), deferredPaths: [], baseline: nil, tombstones: [], conflicts: [], bytesWritten: 0, projectState: .error, error: "Roots unavailable")
        }
        let gateKey = pair.externalRoot.volumeIdentifier
        await DevVolumeMutationGate.shared.acquire(gateKey)
        defer {
            Task { await DevVolumeMutationGate.shared.release(gateKey) }
        }
        setPairState(.transferring, detail: project.name)
        let context = operationContext(project: project, internalRoot: internalRoot, externalRoot: externalRoot)
        let runner = DevOperationRunner(context: context)
        activeRunner = runner
        let baseline = await stateStore.loadBaseline(projectID: project.id, pairID: pair.id)
        let throttle = DevProgressThrottle()
        let outcome = await withMutationActivity { [self] in
            await runner.run(plan: plan, kind: kind, baseline: baseline, plannerOutput: output) { [weak self] progress, detail in
                guard throttle.passes(progress) else { return }
                Task { await self?.setProgress(progress, detail: detail) }
            }
        }
        activeRunner = nil
        return outcome
    }

    private func finish(generation: DevDirtyGeneration, project: DevProject, outcome: DevOperationOutcome, output: DevPlannerOutput) async {
        if unmounting, outcome.operation.state == .cancelled {
            var operation = outcome.operation
            operation.state = .recoveryRequired
            operation.completedAt = nil
            operation.updatedAt = now()
            operation.errorSummary = "External volume was disconnected during the operation."
            try? await stateStore.saveOperation(operation)
        }
        if outcome.operation.state == .recoveryRequired { await refreshRecoveryRecords() }
        await recordConflicts(outcome.conflicts)
        resetBytesIfNeeded()
        statusValue.bytesWrittenToday += outcome.bytesWritten
        recordDrift(output.driftPaths, projectID: project.id)
        if outcome.requeuedPaths.isEmpty {
            await scheduler.complete(projectID: project.id)
        } else {
            var requeued = generation
            requeued.paths = Set(outcome.requeuedPaths.map { project.relativePath.isEmpty ? $0 : "\(project.relativePath)/\($0)" })
            requeued.requiresFullScan = false
            await scheduler.requeue(requeued, backoff: outcome.error != nil)
        }
        updateProject(project.id, state: outcome.projectState, output: output, error: outcome.error)
        if outcome.error == nil {
            approvedDeletions[project.id] = nil
            if let index = projectValues.firstIndex(where: { $0.id == project.id }),
               projectValues[index].residency == .internalOnlyPendingMirror {
                projectValues[index].residency = .mirrored
                await saveProjects()
                emitProjects()
            }
            pair.lastSuccessAt = now()
            pair.lastFullReconcileAt = generation.requiresFullScan ? now() : pair.lastFullReconcileAt
            if !pair.hasCompletedFirstRun {
                pair.hasCompletedFirstRun = true
                try? await savePair()
                notifyOnce(.firstRunComplete, title: "Dev Sync is ready", body: "The first synchronization completed.")
            }
            await runRetentionIfDue()
            setPairState(.idle)
        } else if outcome.projectState == .blockedByFileSystem {
            setPairState(.blocked, detail: outcome.error, error: outcome.error)
            if outcome.error?.contains("Not enough space") == true {
                notifyOnce(.diskAlmostFull, title: "Dev Sync needs more space", body: outcome.error ?? "The destination is full.")
            }
        } else if outcome.operation.state == .cancelled && paused {
            setPairState(.paused)
        } else {
            setPairState(.error, detail: outcome.error, error: outcome.error)
            notifyOnce(.operationFailed, title: "Dev Sync operation failed", body: outcome.error ?? "The operation could not finish.")
        }
        try? await savePair()
    }

    private func runRetentionIfDue() async {
        guard activeRunner == nil, lastRetentionAt.map({ now().timeIntervalSince($0) >= 3_600 }) ?? true else { return }
        let open = Set(await stateStore.loadOpenOperations(pairID: pair.id).map(\.id))
        let unresolved = Set(conflictValues.filter { $0.resolvedAt == nil }.map(\.id))
        // Moving a project uses the partial folder too, so wait until nothing else changes this drive.
        let gateKey = pair.externalRoot.volumeIdentifier
        await DevVolumeMutationGate.shared.acquire(gateKey)
        _ = try? await safetyStore.cleanStalePartials(openOperationIDs: open)
        _ = try? await safetyStore.runRetention(now: now(), safety: pair.configuration.safety, unresolvedConflictIDs: unresolved, openOperationIDs: open)
        await DevVolumeMutationGate.shared.release(gateKey)
        lastRetentionAt = now()
        statusValue.safetyStoreBytes = await safetyStore.usageBytes(side: .internal) + safetyStore.usageBytes(side: .external)
        emitStatus()
    }

    private func operationContext(project: DevProject?, internalRoot: URL, externalRoot: URL) -> DevOperationContext {
        DevOperationContext(
            pair: pair,
            project: project,
            internalRoot: internalRoot,
            externalRoot: externalRoot,
            capabilities: capabilityValue,
            rsyncExecutable: rsyncExecutable,
            stateStore: stateStore,
            safetyStore: safetyStore,
            linkManager: linkManager,
            ledger: ledger,
            policy: nil,
            gitDirectoryRelativePath: project?.topology?.gitDirectory
        )
    }

    private func withResidencyMutation<T: Sendable>(
        project: DevProject,
        operation: @Sendable (DevResidencyContext) async throws -> T
    ) async throws -> T {
        guard let internalRoot, let externalRoot else { throw DevOperationRunnerError.rootUnavailable }
        let policy = await makePolicy(project: project, projectURL: internalRoot.devProjectURL(project.relativePath, isDirectory: false))
        let context = DevResidencyContext(pair: pair, project: project, internalRoot: internalRoot, externalRoot: externalRoot, capabilities: capabilityValue, policy: policy, gitDirectoryRelativePath: project.topology?.gitDirectory, stateStore: stateStore, safetyStore: safetyStore, linkManager: linkManager, rsyncExecutable: rsyncExecutable)
        let key = pair.externalRoot.volumeIdentifier
        await DevVolumeMutationGate.shared.acquire(key)
        defer { Task { await DevVolumeMutationGate.shared.release(key) } }
        return try await operation(context)
    }

    private func projectPaths(_ paths: Set<String>?, project: DevProject) -> Set<String>? {
        guard let paths else { return nil }
        let prefix = project.relativePath.isEmpty ? "" : project.relativePath + "/"
        return Set(paths.compactMap { path in
            if path == project.relativePath { return "" }
            guard path.hasPrefix(prefix) else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            return DevRelativePath.isSafe(relative) ? relative : nil
        })
    }

    private func replaceProject(_ project: DevProject) {
        if let index = projectValues.firstIndex(where: { $0.id == project.id }) { projectValues[index] = project }
        else { projectValues.append(project) }
        queueProjectSave()
        emitProjects()
    }

    private func recordDrift(_ paths: [String], projectID: UUID) {
        driftByProject[projectID] = paths
        statusValue.driftCount = driftByProject.values.reduce(0) { $0 + $1.count }
        emit(.drift(pairID: pair.id, projectID: projectID, paths))
    }

    private func updateProject(_ id: UUID, state: DevProjectState, output: DevPlannerOutput?, error: String?, pendingDeletions: Int? = nil) {
        guard let index = projectValues.firstIndex(where: { $0.id == id }) else { return }
        projectValues[index].pendingDeletionCount = pendingDeletions
        projectValues[index].state = state
        projectValues[index].lastError = error
        projectValues[index].warnings = output?.warnings ?? projectValues[index].warnings
        if error == nil { projectValues[index].lastSuccessAt = now() }
        queueProjectSave()
        emitProjects()
    }

    /// One save at a time, each with the newest values, so an older list never lands last.
    private func queueProjectSave() {
        let previous = projectSave
        projectSave = Task {
            await previous?.value
            try? await stateStore.saveProjects(projectValues, pairID: pair.id)
        }
    }

    private func saveProjects() async {
        queueProjectSave()
        await projectSave?.value
    }

    private func recordConflicts(_ added: [DevConflict]) async {
        conflictValues = mergeConflicts(conflictValues, added)
        try? await stateStore.saveConflicts(conflictValues, pairID: pair.id)
        emit(.conflicts(pairID: pair.id, conflictValues))
        statusValue.conflictCount = conflictValues.filter { $0.resolvedAt == nil }.count
    }

    private func mergeConflicts(_ stored: [DevConflict], _ added: [DevConflict]) -> [DevConflict] {
        // A conflict that comes back after it was resolved needs a new decision.
        var result = stored.filter { known in known.resolvedAt == nil || !added.contains { $0.id == known.id } }
        for conflict in added where !result.contains(where: { $0.id == conflict.id || ($0.projectID == conflict.projectID && $0.relativePath == conflict.relativePath && $0.resolvedAt == nil) }) {
            result.append(conflict)
        }
        return result
    }

    private func nextGeneration(_ generations: [DevDirtyGeneration]) -> DevDirtyGeneration? {
        generations.min { left, right in
            let leftPriority = generationPriority(left.reason)
            let rightPriority = generationPriority(right.reason)
            if leftPriority != rightPriority { return leftPriority < rightPriority }
            if left.firstEventAt != right.firstEventAt { return left.firstEventAt < right.firstEventAt }
            return left.projectID.uuidString < right.projectID.uuidString
        }
    }

    private func generationPriority(_ reason: DevDirtyReason) -> Int {
        switch reason {
        case .userRequested: 0
        case .recovery, .mount: 1
        default: 2
        }
    }

    private func emptyOutput(plan: DevSyncPlan, state: DevProjectState = .clean) -> DevPlannerOutput {
        DevPlannerOutput(plan: plan, newConflicts: [], newTombstones: [], driftPaths: [], externalOnlyPaths: [], needsHashes: [], projectState: state, warnings: [])
    }

    private func saveCursors() async {
        guard !unsavedCursors.isEmpty else { return }
        let pending = unsavedCursors
        var cursors = await stateStore.loadCursors(pairID: pair.id).filter { pending[$0.side] == nil }
        cursors.append(contentsOf: pending.values.sorted { $0.side.rawValue < $1.side.rawValue })
        guard (try? await stateStore.saveCursors(cursors, pairID: pair.id)) != nil else { return }
        cursorsSavedAt = now()
        for (side, cursor) in pending where unsavedCursors[side] == cursor {
            unsavedCursors[side] = nil
        }
    }

    private func persistSchedulerState() async throws {
        await saveCursors()
        let entries = await scheduler.exportEntries()
        try await stateStore.saveDirty(entries, pairID: pair.id)
        statusValue.pendingProjectCount = Set(entries.compactMap(\.projectID)).count
        statusValue.nextCheckpointAt = await scheduler.nextDueDate(byHandOnly: !automatic)
        emitStatus()
    }

    private func savePair() async throws {
        var pairs = await stateStore.loadPairs()
        if let index = pairs.firstIndex(where: { $0.id == pair.id }) { pairs[index] = pair }
        else { pairs.append(pair) }
        try await stateStore.savePairs(pairs)
    }

    private func setPairState(_ state: DevSyncPairState, detail: String? = nil, error: String? = nil) {
        pair.state = state
        pair.lastError = error
        pair.updatedAt = now()
        statusValue.state = state
        statusValue.volumeOnline = volumeOnline
        statusValue.phaseDetail = detail
        statusValue.lastError = error
        statusValue.currentProjectID = activeGeneration?.projectID
        statusValue.currentOperationKind = activeRunner == nil ? nil : .reconcile
        emitStatus()
    }

    private func setProgress(_ progress: Double, detail: String?) {
        statusValue.progressFraction = progress
        if let detail { statusValue.phaseDetail = detail }
        emitStatus()
    }

    private func emitStatus() {
        emit(.status(statusValue))
    }

    private func emitProjects() {
        emit(.projects(pairID: pair.id, projectValues))
    }

    private func resetBytesIfNeeded() {
        let day = Calendar.current.startOfDay(for: now())
        if day != bytesDay {
            bytesDay = day
            statusValue.bytesWrittenToday = 0
        }
    }

    private func isExternalVolume(_ url: URL) -> Bool {
        DevSyncRoots.volumeIdentifier(for: url) == pair.externalRoot.volumeIdentifier
            || pair.externalRoot.url.path == url.path
            || pair.externalRoot.url.path.hasPrefix(url.path + "/")
    }

    private func scheduleDriveMissingNotification() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            guard let self, await !self.volumeOnline else { return }
            await self.emitDriveMissing()
        }
    }

    private func emitDriveMissing() {
        notifyOnce(.driveMissing, title: "Dev Sync drive is missing", body: "Reconnect the configured external drive to continue.")
    }

    private func notifyOnce(_ kind: DevSyncNotificationKind, title: String, body: String) {
        guard notifiedKinds.insert(kind.rawValue).inserted else { return }
        emit(.notification(DevSyncNotification(kind: kind, pairID: pair.id, title: title, body: body)))
    }
}
