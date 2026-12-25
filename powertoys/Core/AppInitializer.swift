//
//  AppInitializer.swift
//  powertoys
//

import Foundation
import SwiftData
import AppKit

@Observable
@MainActor
final class AppInitializer {
    enum State: Equatable {
        case idle
        case initializing
        case ready
        case failed(String)
    }

    static let shared = AppInitializer()

    private(set) var state: State = .idle
    let modelStore = AppModelStore()
    @ObservationIgnored private var restorationTask: Task<Void, Never>?
    private var isShuttingDown = false
    private var didConfigureStorage = false
    private var restorationFinished = false
    @ObservationIgnored private var initializationWaiter: CheckedContinuation<Void, Never>?
    #if MPT_EXTRAS
    private let fanShutdown = AppShutdownStage()
    #endif
    private let colorShutdown = AppShutdownStage()
    private let logShutdown = AppShutdownStage()
    private let cloudShutdown = AppShutdownStage()
    private(set) var formattingRevision = 0
    @ObservationIgnored private var formattingObservers: [NSObjectProtocol] = []

    private init() {
        formattingObservers = [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.formattingRevision &+= 1
                }
            }
        }
    }

    func initialize(routesReady: () -> Void) async {
        guard state == .idle else { return }

        state = .initializing

        let info = Bundle.main.infoDictionary
        LogManager.shared.info("App launched (version \(info?["CFBundleShortVersionString"] as? String ?? "unknown"), commit \(info?["MPTSourceCommit"] as? String ?? "unknown"))", source: "AppInitializer")

        let started = ContinuousClock.now
        if isShuttingDown {
            await withCheckedContinuation { initializationWaiter = $0 }
        }
        _ = SettingsManager.shared
        #if MPT_DEMO
        // Fake data only: no service that reads or changes the Mac starts in the demo build.
        DemoDirector.prepare()
        IndividualMenuBarController.shared.start()
        #if MPT_EXTRAS
        PortmanMenuController.shared.start()
        #endif
        state = .ready
        routesReady()
        await openStorage()
        DemoDirector.playRequestedScene()
        #else
        if SettingsManager.shared.isToolEnabled("awake") { _ = AwakeService.shared }
        if SettingsManager.shared.isToolEnabled("color-picker") { _ = ColorPickerService.shared }
        if SettingsManager.shared.isToolEnabled("text-extractor") { TextExtractorService.shared.prewarm() }
        _ = PermissionCenter.shared
        _ = GlobalShortcutManager.shared
        IndividualMenuBarController.shared.start()
        #if MPT_EXTRAS
        PortmanMenuController.shared.start()
        #endif
        InputDevicesManager.startTrackingIfNeeded()
        if SettingsManager.shared.isToolEnabled("stage-manager") {
            StageManagerService.shared.startIfNeeded()
        }
        ProPackage.start()
        for applet in AppletHooks.all where SettingsManager.shared.isToolEnabled(applet.id) {
            applet.startTracking?()
        }

        SeparateApps.shared.start()
        #if MPT_EXTRAS
        SeparateAppSettings.shared.start()
        #endif

        state = .ready
        routesReady()
        LogManager.shared.info("Built-in routes and status items ready in \(started.duration(to: .now))", source: "AppInitializer")

        restorationTask = Task { await restoreServices() }
        await openStorage()
        guard ToolActionRouter.homeID == "main" else { return }
        try? await Task.sleep(for: .seconds(2))
        if !isShuttingDown { ToolActionRouter.shared.prepareMainWindow() }
        #endif
    }

    private func restoreServices() async {
        guard !restorationFinished, !isShuttingDown, !Task.isCancelled else { return }
        Task { await LoginItemStatus.shared.refresh() }
        #if MPT_EXTRAS
        if FanPageView.isAvailable {
            await FanHelperService.retireLegacyRegistrations()
            guard !Task.isCancelled else { return }
            restoreFanPreset()
            FanMonitor.shared.start()
        }
        #endif
        // Marketplace, settings sync and transfers belong to MacPowerToys.
        guard !Companion.isActive else { restorationFinished = true; return }
        // RSync UI may never start this time, so its own check cannot be the only one.
        await Task.detached(priority: .utility) { _ = RcloneDaemon.reapStrayDaemons() }.value
        await MarketplaceManager.shared.restore()
        guard !Task.isCancelled else { return }
        #if !MPT_EXTRAS
        Task { await MarketplaceManager.shared.addSeparateApps() }
        #endif
        SettingsSyncManager.shared.startIfEnabled()
        // With RSync UI off its history and saved transfers stay on disk; `LocalChangeHistory` restores before any save.
        let cloudEnabled = SettingsManager.shared.isToolEnabled("rclone")
        if cloudEnabled { await LocalChangeHistory.shared.restore() }
        guard !Task.isCancelled else { return }
        var shouldStartRclone = false
        if cloudEnabled {
            let hasContinuousJobs = await RcloneJobManager.hasPersistedContinuousJobs()
            guard !Task.isCancelled else { return }
            shouldStartRclone = UserDefaults.standard.bool(forKey: "tool.rclone.startAtLaunch") || hasContinuousJobs
        }
        if shouldStartRclone && ProPackage.allows("rclone") {
            await openStorage()
            guard !Task.isCancelled, !isShuttingDown, modelStore.container != nil else { return }
            await RcloneJobManager.shared.start()
        }
        if !Task.isCancelled { restorationFinished = true }
    }

    #if MPT_EXTRAS
    private func restoreFanPreset() {
        guard FanPageView.isAvailable, ProPackage.allows(FanPageView.pageID) else { return }
        Task { await FanControlService.shared.restoreSavedPreset() }
    }
    #endif

    func openStorage() async {
        guard !isShuttingDown else { return }
        await modelStore.open()
        guard !isShuttingDown, !didConfigureStorage, let container = modelStore.container else { return }
        didConfigureStorage = true
        await LogManager.shared.configurePersistence(container: container)
        RcloneJobManager.shared.modelContext = container.mainContext
        #if MPT_EXTRAS
        if Companion.toolID == "logs" {
            LogManager.shared.hostStore = AppDataLocation.directory.deletingLastPathComponent()
                .appendingPathComponent("MacPowerToys/MacPowerToys.store")
        }
        #endif
        await LogManager.shared.loadPersistedLogs()
        await LogManager.shared.pruneOldLogs()
    }

    func shutdown(systemQuit: Bool = false) async throws {
        guard !isShuttingDown else { throw CocoaError(.userCancelled) }
        isShuttingDown = true
        let restoration = restorationTask
        restoration?.cancel()
        let reason = systemQuit ? "logout, restart, or shutdown" : "user quit"
        LogManager.shared.info("App shutting down (\(reason))...", source: "AppInitializer")
        #if !MPT_DEMO
        InputDevicesManager.disableScrollTap()
        InputDevicesManager.current?.flushSettings()
        do {
            #if MPT_EXTRAS
            try await runShutdownStep(.fan, on: fanShutdown, timeout: .seconds(20), systemQuit: systemQuit) {
                try await FanControlService.current?.restoreAutomaticOnExit()
            }
            #endif
            try await runShutdownStep(.colorPicker, on: colorShutdown, timeout: .seconds(10), systemQuit: systemQuit) {
                try await ColorPickerService.current?.flushPersistence()
            }
            try await runShutdownStep(.rsync, on: cloudShutdown, timeout: .seconds(30), systemQuit: systemQuit) {
                try await RcloneJobManager.shared.shutdownForTermination()
            }
            LogManager.shared.info("Quit finished (\(reason))", source: "AppInitializer")
            // Logs are not user data: a failed or slow log save never blocks quit.
            try await runShutdownStep(.logs, on: logShutdown, timeout: .seconds(10), systemQuit: systemQuit) {
                await LogManager.shared.flushPending()
            }
        } catch {
            isShuttingDown = false
            // Restarts the scroll tap that shutdown stopped.
            InputDevicesManager.startTrackingIfNeeded()
            initializationWaiter?.resume()
            initializationWaiter = nil
            restorationTask = Task {
                await restoration?.value
                guard state == .ready, !isShuttingDown else { return }
                #if MPT_EXTRAS
                // The fan stage put the fans on Auto, and `restoreServices` does nothing once it has finished.
                if restorationFinished { restoreFanPreset() }
                #endif
                await openStorage()
                await restoreServices()
            }
            throw error
        }
        IndividualMenuBarController.shared.stop()
        StageManagerService.current?.shutdownForTermination()
        #if MPT_EXTRAS
        PortmanMenuController.shared.stop()
        FanMonitor.shared.stop()
        #endif
        #endif
    }

    private func runShutdownStep(
        _ step: AppShutdownStep,
        on stage: AppShutdownStage,
        timeout: Duration,
        systemQuit: Bool,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        do {
            try await stage.run(name: step.rawValue, timeout: timeout, operation: operation)
        } catch {
            let decision = QuitDecision.after(failed: step, systemQuit: systemQuit, appIsActive: NSApp.isActive)
            guard decision != .terminate else {
                LogManager.shared.error("Quit continues after a failed stage: \(error.localizedDescription)", source: "AppInitializer")
                return
            }
            LogManager.shared.error("Quit refused: \(error.localizedDescription)", source: "AppInitializer")
            throw QuitRefusal(decision: decision, underlying: error)
        }
    }
}

@MainActor
final class AppShutdownStage {
    private var operationTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var waiter: CheckedContinuation<Void, any Error>?

    func run(name: String, timeout: Duration, operation: @escaping @MainActor () async throws -> Void) async throws {
        guard waiter == nil else { throw CocoaError(.userCancelled) }
        try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            if operationTask == nil {
                operationTask = Task {
                    do {
                        try await operation()
                        finish(.success(()))
                    } catch {
                        finish(.failure(NSError(domain: "AppShutdown", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: "\(name): \(error.localizedDescription)",
                            NSUnderlyingErrorKey: error,
                        ])))
                    }
                    operationTask = nil
                }
            }
            deadlineTask = Task {
                do { try await Task.sleep(for: timeout) } catch { return }
                operationTask?.cancel()
                finish(.failure(NSError(domain: "AppShutdown", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "\(name) did not finish before its shutdown deadline.",
                ])))
            }
        }
    }

    private func finish(_ result: Result<Void, any Error>) {
        deadlineTask?.cancel()
        deadlineTask = nil
        let continuation = waiter
        waiter = nil
        continuation?.resume(with: result)
    }
}

@Observable
@MainActor
final class AppModelStore {
    private(set) var container: ModelContainer?
    private(set) var errorMessage: String?
    private(set) var isOpening = false
    var showsRecovery = false
    @ObservationIgnored private var openingTask: Task<Void, Never>?

    func open(create: @escaping @Sendable () throws -> ModelContainer = AppModelStore.createContainer) async {
        if let openingTask {
            await openingTask.value
            return
        }
        guard container == nil else { return }
        isOpening = true
        errorMessage = nil
        showsRecovery = false
        let task = Task {
            defer { isOpening = false; openingTask = nil }
            do {
                container = try await Task.detached(priority: .userInitiated, operation: create).value
            } catch {
                let failure = error as NSError
                errorMessage = "\(failure.localizedDescription)\n\(failure.domain) (\(failure.code))"
                showsRecovery = true
            }
        }
        openingTask = task
        await task.value
    }

    nonisolated static func createContainer() throws -> ModelContainer {
        try createContainer(at: AppRuntime.isRunningTests ? nil : AppDataLocation.storeURL)
    }

    nonisolated static func createContainer(at url: URL?) throws -> ModelContainer {
        #if DEBUG
        let started = ContinuousClock.now
        defer { NSLog("Startup ModelContainer created in %@", String(describing: started.duration(to: .now))) }
        #endif
        let schema = Schema([LogEntry.self, TransferRecord.self])
        let configuration = url.map { ModelConfiguration(schema: schema, url: $0) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
