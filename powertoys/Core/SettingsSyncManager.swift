//
//  SettingsSyncManager.swift
//  powertoys
//

import Foundation
import Security

protocol KeyValueCloudStore: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
    var dictionaryRepresentation: [String: Any] { get }
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: KeyValueCloudStore {}

/// Local builds leave out the iCloud entitlement; touching NSUbiquitousKeyValueStore there logs a fault on every launch.
final class LocalOnlyCloudStore: KeyValueCloudStore {
    private var storage: [String: Any] = [:]
    func object(forKey defaultName: String) -> Any? { storage[defaultName] }
    func set(_ value: Any?, forKey defaultName: String) { storage[defaultName] = value }
    func removeObject(forKey defaultName: String) { storage[defaultName] = nil }
    var dictionaryRepresentation: [String: Any] { storage }
    func synchronize() -> Bool { true }

    static var platformStore: KeyValueCloudStore {
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil) != nil
        else { return LocalOnlyCloudStore() }
        return NSUbiquitousKeyValueStore.default
    }
}

extension Notification.Name {
    static let marketplaceSourcesChanged = Notification.Name("marketplaceSourcesChanged")
    static let marketplaceReceiptsChanged = Notification.Name("marketplaceReceiptsChanged")
}

@Observable
@MainActor
final class SettingsSyncManager {
    static let shared = SettingsSyncManager()
    static weak var current: SettingsSyncManager?

    enum EnableResult {
        case enabled
        case conflict
    }

    static let syncedDefaultsKeys: [String] = [
        AppAppearance.storageKey,
        "app.showTray",
        "logs.fontSize"
    ]
    static let sourceListKey = "marketplace.sourceURLs"
    static let seedMarkerKey = "settingsSync.seededAt"
    static let enabledDefaultsKey = "settingsSync.enabled"
    static let unsentChangeKey = "settingsSync.unsentChange"
    private static let defaultsKeyPrefix = "defaults."
    private static let toolKeyPrefix = "tool."

    private let cloud: KeyValueCloudStore
    private let defaults: UserDefaults
    private let currentSourceURLs: @MainActor () -> [String]
    private let applySourceURLs: @MainActor ([String]) async -> [String]
    private let receiptsProvider: @MainActor () -> [MarketplaceReceipt]
    private let readToolPreference: (String, String) -> Any?
    private let writeToolPreference: (String, String, Any) -> Void
    private let applyAppearance: @MainActor (AppAppearance) -> Void
    private let connection: @Sendable () -> AsyncStream<Bool>

    private(set) var isEnabled: Bool
    private(set) var isActive = false
    private(set) var lastSyncDescription: String?
    /// Nil until macOS reports the connection for the first time.
    private var isOnline: Bool?
    /// A change was saved with no known connection. Kept across restarts.
    private var hasUnsentChange: Bool
    private var isApplyingRemote = false
    @ObservationIgnored private(set) var isApplyingSources = false
    @ObservationIgnored private var sourceListChanged = false
    /// Sources from iCloud that could not be added here yet, such as when this Mac is offline.
    @ObservationIgnored private var unaddedSourceURLs: [String] = []
    private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastPushedDefaults: NSDictionary?
    @ObservationIgnored private var connectionTask: Task<Void, Never>?

    /// False in a build signed without the iCloud entitlement: nothing would leave this Mac.
    var isAvailable: Bool { !(cloud is LocalOnlyCloudStore) }

    /// A settings change has not left this Mac because there is no connection.
    var isWaitingToSync: Bool { isActive && isOnline == false && hasUnsentChange }

    var observerOwnerCount: Int { observers.count }

    init(
        cloud: KeyValueCloudStore = LocalOnlyCloudStore.platformStore,
        defaults: UserDefaults = .standard,
        currentSourceURLs: @escaping @MainActor () -> [String] = {
            MarketplaceManager.shared.sources.map(\.url.absoluteString)
        },
        applySourceURLs: @escaping @MainActor ([String]) async -> [String] = { urls in
            await MarketplaceManager.shared.applySyncedSourceURLs(urls)
        },
        receiptsProvider: @escaping @MainActor () -> [MarketplaceReceipt] = { MarketplaceManager.shared.receipts },
        readToolPreference: @escaping (String, String) -> Any? = { bundleID, key in
            CFPreferencesCopyAppValue(key as CFString, bundleID as CFString)
        },
        writeToolPreference: @escaping (String, String, Any) -> Void = { bundleID, key, value in
            CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, bundleID as CFString)
            CFPreferencesAppSynchronize(bundleID as CFString)
        },
        applyAppearance: @escaping @MainActor (AppAppearance) -> Void = { $0.apply() },
        connection: @escaping @Sendable () -> AsyncStream<Bool> = { ConnectionWatch.changes() }
    ) {
        self.cloud = cloud
        self.defaults = defaults
        self.currentSourceURLs = currentSourceURLs
        self.applySourceURLs = applySourceURLs
        self.receiptsProvider = receiptsProvider
        self.readToolPreference = readToolPreference
        self.writeToolPreference = writeToolPreference
        self.applyAppearance = applyAppearance
        self.connection = connection
        isEnabled = defaults.bool(forKey: Self.enabledDefaultsKey)
        hasUnsentChange = defaults.bool(forKey: Self.unsentChangeKey)
        Self.current = self
    }

    // MARK: - Lifecycle

    func startIfEnabled() {
        guard isEnabled, isAvailable else { return }
        activate()
        applyCloudKeys(Array(cloud.dictionaryRepresentation.keys))
        pushAll(includeSourceList: false)
    }

    func enable() -> EnableResult {
        cloud.synchronize()
        guard cloud.object(forKey: Self.seedMarkerKey) == nil else {
            return .conflict
        }
        setEnabled(true)
        activate()
        pushAll()
        return .enabled
    }

    func resolveConflict(useCloud: Bool) {
        setEnabled(true)
        activate()
        if useCloud {
            applyCloudKeys(Array(cloud.dictionaryRepresentation.keys))
            pushAll(includeSourceList: false)
        } else {
            pushAll()
        }
    }

    func disable() {
        setEnabled(false)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        isActive = false
        connectionTask?.cancel()
        connectionTask = nil
        isOnline = nil
        setUnsentChange(false)
        lastPushedDefaults = nil
        unaddedSourceURLs = []
    }

    private func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledDefaultsKey)
    }

    private func activate() {
        guard !isActive else { return }
        isActive = true

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud as AnyObject,
            queue: .main
        ) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            MainActor.assumeIsolated { self?.applyCloudKeys(keys) }
        })
        observers.append(center.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushLocalDefaults() }
        })
        observers.append(center.addObserver(
            forName: .marketplaceSourcesChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushSourceList() }
        })
        observers.append(center.addObserver(
            forName: .marketplaceReceiptsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushToolContracts() }
        })
        connectionTask = Task { [weak self, connection] in
            for await online in connection() { self?.connectionChanged(online: online) }
        }
    }

    // MARK: - Connection

    /// macOS uploads the saved changes by itself once it is online and gives no receipt, so the wait ends here.
    private func connectionChanged(online: Bool) {
        guard isActive, online != isOnline else { return }
        isOnline = online
        guard online else { return }
        if hasUnsentChange {
            cloud.synchronize()
            setUnsentChange(false)
        }
        retryUnaddedSources()
    }

    private func setUnsentChange(_ unsent: Bool) {
        guard hasUnsentChange != unsent else { return }
        hasUnsentChange = unsent
        defaults.set(unsent, forKey: Self.unsentChangeKey)
    }

    // MARK: - Push

    private func sendChanges() {
        if isOnline != true { setUnsentChange(true) }
        cloud.synchronize()
    }

    private func pushAll(includeSourceList: Bool = true) {
        pushLocalDefaults(force: true)
        if includeSourceList {
            pushSourceList()
        }
        pushToolContracts()
        if compareAndSet(Date().timeIntervalSince1970, cloudKey: Self.seedMarkerKey, onlyIfAbsent: true) { sendChanges() }
        else { cloud.synchronize() }
    }

    private static func syncedDefaultsSnapshot(_ defaults: UserDefaults) -> NSDictionary {
        var snapshot: [String: Any] = [:]
        for key in syncedDefaultsKeys {
            snapshot[key] = defaults.object(forKey: key)
        }
        return snapshot as NSDictionary
    }

    // UserDefaults posts one change notification for every write in the process; skip the ones that leave the synced keys unchanged.
    private func pushLocalDefaults(force: Bool = false) {
        guard isActive, !isApplyingRemote else { return }
        let snapshot = Self.syncedDefaultsSnapshot(defaults)
        if !force, let lastPushedDefaults, lastPushedDefaults.isEqual(snapshot) { return }
        lastPushedDefaults = snapshot
        var wrote = false
        for key in Self.syncedDefaultsKeys {
            wrote = compareAndSet(defaults.object(forKey: key), cloudKey: Self.defaultsKeyPrefix + key) || wrote
        }
        if wrote { sendChanges() }
    }

    private func pushSourceList() {
        guard isActive, !isApplyingRemote, !isApplyingSources else { return }
        let current = currentSourceURLs()
        unaddedSourceURLs.removeAll { current.contains($0) }
        let urls = (current + unaddedSourceURLs).filter { URL(string: $0).map(MarketplaceSource.canSync) ?? false }
        // Each Mac keeps its own order, so a new order alone is not a change. Two Macs would answer each other forever.
        if let synced = cloud.object(forKey: Self.sourceListKey) as? [String], Set(synced) == Set(urls) { return }
        cloud.set(urls, forKey: Self.sourceListKey)
        sendChanges()
    }

    private func pushToolContracts() {
        guard isActive, !isApplyingRemote else { return }
        var wrote = false
        for receipt in receiptsProvider() {
            guard let contract = receipt.settingsSync else { continue }
            for key in contract.keys {
                guard let value = readToolPreference(receipt.bundleID, key) else { continue }
                wrote = compareAndSet(value, cloudKey: "\(Self.toolKeyPrefix)\(receipt.bundleID)/\(key)") || wrote
            }
        }
        if wrote { sendChanges() }
    }

    @discardableResult
    private func compareAndSet(_ value: Any?, cloudKey: String, onlyIfAbsent: Bool = false) -> Bool {
        let existing = cloud.object(forKey: cloudKey)
        if onlyIfAbsent, existing != nil { return false }
        guard !Self.plistEqual(existing, value) else { return false }
        if let value {
            cloud.set(value, forKey: cloudKey)
        } else {
            cloud.removeObject(forKey: cloudKey)
        }
        return true
    }

    // MARK: - Apply

    private func applyCloudKeys(_ keys: [String]) {
        guard isActive else { return }
        isApplyingRemote = true
        defer { isApplyingRemote = false }

        var applied = 0
        for key in keys {
            if key == Self.sourceListKey {
                if cloud.object(forKey: key) is [String] {
                    applySourceList()
                    applied += 1
                }
            } else if key.hasPrefix(Self.defaultsKeyPrefix) {
                let defaultsKey = String(key.dropFirst(Self.defaultsKeyPrefix.count))
                guard Self.syncedDefaultsKeys.contains(defaultsKey) else { continue }
                let value = cloud.object(forKey: key)
                guard !Self.plistEqual(defaults.object(forKey: defaultsKey), value) else { continue }
                if let value {
                    defaults.set(value, forKey: defaultsKey)
                } else {
                    defaults.removeObject(forKey: defaultsKey)
                }
                applied += 1
            } else if key.hasPrefix(Self.toolKeyPrefix) {
                applied += applyToolPreference(cloudKey: key) ? 1 : 0
            }
        }
        // A dotted key never notifies @AppStorage, so the synced appearance is applied here.
        if keys.contains(Self.defaultsKeyPrefix + AppAppearance.storageKey) {
            applyAppearance(AppAppearance(rawValue: defaults.string(forKey: AppAppearance.storageKey) ?? "") ?? .dark)
        }
        if applied > 0 {
            lastSyncDescription = "Applied \(applied) change\(applied == 1 ? "" : "s") from iCloud"
        }
    }

    /// Tries the sources that could not be added before. The next start, the next change from iCloud and
    /// a returned connection try them too.
    func retryUnaddedSources() {
        if !unaddedSourceURLs.isEmpty { applySourceList() }
    }

    /// Adding a source loads its catalog, so this takes a while. Nothing is pushed until the whole list is applied:
    /// other Macs remove the sources that a partial list lacks.
    private func applySourceList() {
        sourceListChanged = true
        guard !isApplyingSources else { return }
        isApplyingSources = true
        Task.startNow {
            while sourceListChanged, let urls = cloud.object(forKey: Self.sourceListKey) as? [String] {
                sourceListChanged = false
                let unadded = await applySourceURLs(urls)
                guard isActive else { break }
                unaddedSourceURLs = unadded
            }
            isApplyingSources = false
            pushSourceList()
        }
    }

    private func applyToolPreference(cloudKey: String) -> Bool {
        let rest = cloudKey.dropFirst(Self.toolKeyPrefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return false }
        let bundleID = String(rest[..<slash])
        let prefKey = String(rest[rest.index(after: slash)...])
        guard let receipt = receiptsProvider().first(where: { $0.bundleID == bundleID }),
              receipt.settingsSync?.keys.contains(prefKey) == true,
              let value = cloud.object(forKey: cloudKey)
        else { return false }
        writeToolPreference(bundleID, prefKey, value)
        return true
    }

    private nonisolated static func plistEqual(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil):
            true
        case let (l?, r?):
            (l as AnyObject).isEqual(r)
        default:
            false
        }
    }
}
