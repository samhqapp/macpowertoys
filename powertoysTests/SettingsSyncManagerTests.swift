import XCTest
@testable import powertoys

@MainActor
final class SettingsSyncManagerTests: XCTestCase {
    private final class FakeCloudStore: KeyValueCloudStore {
        var storage: [String: Any] = [:]
        var synchronizeCount = 0

        func object(forKey defaultName: String) -> Any? { storage[defaultName] }
        var sourceListWrites: [[String]] = []
        func set(_ value: Any?, forKey defaultName: String) {
            storage[defaultName] = value
            if defaultName == "marketplace.sourceURLs" { sourceListWrites.append(value as? [String] ?? []) }
        }
        func removeObject(forKey defaultName: String) { storage[defaultName] = nil }
        var dictionaryRepresentation: [String: Any] { storage }
        func synchronize() -> Bool {
            synchronizeCount += 1
            return true
        }
    }

    private var cloud: FakeCloudStore!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var appliedSourceLists: [[String]] = []
    private var writtenToolPrefs: [(bundleID: String, key: String, value: Any)] = []
    private var toolPrefs: [String: Any] = [:]
    private var receipts: [MarketplaceReceipt] = []
    private var appliedAppearances: [AppAppearance] = []

    override func setUp() {
        super.setUp()
        cloud = FakeCloudStore()
        suiteName = "settings-sync-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        appliedSourceLists = []
        appliedAppearances = []
        writtenToolPrefs = []
        toolPrefs = [:]
        receipts = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeManager(sourceURLs: [String] = []) -> SettingsSyncManager {
        SettingsSyncManager(
            cloud: cloud,
            defaults: defaults,
            currentSourceURLs: { sourceURLs },
            applySourceURLs: { [weak self] in self?.appliedSourceLists.append($0); return [] },
            receiptsProvider: { [weak self] in self?.receipts ?? [] },
            readToolPreference: { [weak self] bundleID, key in self?.toolPrefs["\(bundleID)/\(key)"] },
            writeToolPreference: { [weak self] bundleID, key, value in
                self?.writtenToolPrefs.append((bundleID, key, value))
            },
            applyAppearance: { [weak self] in self?.appliedAppearances.append($0) },
            connection: { AsyncStream { _ in } }
        )
    }

    private func makeReceipt() throws -> MarketplaceReceipt {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/marketplace/valid-catalog.json")
        let catalog = try MarketplaceCatalog.decode(Data(contentsOf: url), reservedToolIDs: [])
        return MarketplaceReceipt(
            manifest: catalog.tools[0],
            sourceID: "acme-tools",
            sourceURL: URL(string: "https://example.com/catalog.json")!,
            installedAt: Date(timeIntervalSince1970: 1_780_000_000)
        )
    }

    func testEnableWithEmptyCloudPushesAllowlistedStateAndMarker() {
        defaults.set("dark", forKey: AppAppearance.storageKey)
        defaults.set("session-junk", forKey: "rclone.lastContent")
        let manager = makeManager(sourceURLs: ["https://example.com/catalog.json"])

        XCTAssertEqual(manager.enable(), .enabled)

        XCTAssertTrue(manager.isEnabled)
        XCTAssertEqual(cloud.storage["defaults.app.appearance"] as? String, "dark")
        XCTAssertEqual(cloud.storage["marketplace.sourceURLs"] as? [String], ["https://example.com/catalog.json"])
        XCTAssertNotNil(cloud.storage["settingsSync.seededAt"])
        XCTAssertFalse(cloud.storage.keys.contains { $0.contains("rclone.lastContent") })
    }

    func testEnableWithExistingCloudDataReportsConflictAndChangesNothing() {
        cloud.storage["settingsSync.seededAt"] = 1_780_000_000.0
        cloud.storage["defaults.app.appearance"] = "light"
        let manager = makeManager()

        XCTAssertEqual(manager.enable(), .conflict)

        XCTAssertFalse(manager.isEnabled)
        XCTAssertNil(defaults.string(forKey: AppAppearance.storageKey))
        XCTAssertEqual(cloud.storage.count, 2)
    }

    func testResolveConflictUseCloudAppliesCloudState() {
        cloud.storage["settingsSync.seededAt"] = 1_780_000_000.0
        cloud.storage["defaults.app.appearance"] = "light"
        cloud.storage["marketplace.sourceURLs"] = ["https://example.com/catalog.json"]
        defaults.set("dark", forKey: AppAppearance.storageKey)
        let manager = makeManager()

        manager.resolveConflict(useCloud: true)

        XCTAssertTrue(manager.isEnabled)
        XCTAssertEqual(defaults.string(forKey: AppAppearance.storageKey), "light")
        XCTAssertEqual(appliedSourceLists, [["https://example.com/catalog.json"]])
        XCTAssertEqual(cloud.storage["defaults.app.appearance"] as? String, "light")
    }

    func testResolveConflictReplaceCloudPushesLocalState() {
        cloud.storage["settingsSync.seededAt"] = 1_780_000_000.0
        cloud.storage["defaults.app.appearance"] = "light"
        defaults.set("dark", forKey: AppAppearance.storageKey)
        let manager = makeManager()

        manager.resolveConflict(useCloud: false)

        XCTAssertEqual(defaults.string(forKey: AppAppearance.storageKey), "dark")
        XCTAssertEqual(cloud.storage["defaults.app.appearance"] as? String, "dark")
        XCTAssertTrue(appliedSourceLists.isEmpty)
    }

    func testSourceThatCannotLoadStaysInICloud() async throws {
        let down = "https://example.com/down.json", up = "https://example.com/up.json", added = "https://example.com/added.json"
        let catalog = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/marketplace/valid-catalog.json"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sync-sources-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let marketplace = MarketplaceManager(rootDirectory: root, reservedToolIDs: [], fetch: { url, _ in
            guard url.absoluteString != down else { throw MarketplaceSourceError.httpStatus(404) }
            return CatalogFetchResult(data: catalog, etag: nil)
        })
        cloud.storage["settingsSync.seededAt"] = 1_780_000_000.0
        cloud.storage["marketplace.sourceURLs"] = [down, up]
        let manager = SettingsSyncManager(
            cloud: cloud, defaults: defaults,
            currentSourceURLs: { marketplace.sources.map(\.url.absoluteString) },
            applySourceURLs: { await marketplace.applySyncedSourceURLs($0) },
            receiptsProvider: { [] }, applyAppearance: { _ in }, connection: { AsyncStream { _ in } })
        defer { manager.disable() }

        manager.resolveConflict(useCloud: true)
        for _ in 0..<500 where manager.isApplyingSources { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertFalse(manager.isApplyingSources)
        XCTAssertEqual(marketplace.sources.map(\.url.absoluteString), [up])
        XCTAssertEqual(cloud.sourceListWrites, [], "A partial list reached the other Macs")

        try await marketplace.addSource(XCTUnwrap(URL(string: added)))
        XCTAssertEqual(cloud.sourceListWrites, [[up, added, down]])
    }

    func testSourceURLWithATokenNeverReachesICloud() {
        let manager = makeManager(sourceURLs: ["https://example.com/private.json?token=secret", "https://example.com/catalog.json"])
        XCTAssertEqual(manager.enable(), .enabled)
        XCTAssertEqual(cloud.storage["marketplace.sourceURLs"] as? [String], ["https://example.com/catalog.json"])
    }

    func testSyncIsUnavailableWithoutTheICloudEntitlement() {
        defaults.set(true, forKey: SettingsSyncManager.enabledDefaultsKey)
        let local = SettingsSyncManager(cloud: LocalOnlyCloudStore(), defaults: defaults)
        local.startIfEnabled()
        XCTAssertFalse(local.isAvailable)
        XCTAssertFalse(local.isActive)
        XCTAssertTrue(makeManager().isAvailable)
    }

    func testExternalChangeAppliesOnlyAllowlistedKeys() {
        let manager = makeManager()
        XCTAssertEqual(manager.enable(), .enabled)

        cloud.storage["defaults.app.appearance"] = "light"
        cloud.storage["defaults.rclone.lastContent"] = "evil"
        cloud.storage["marketplace.sourceURLs"] = ["https://other.example/catalog.json"]
        NotificationCenter.default.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: [
                "defaults.app.appearance", "defaults.rclone.lastContent", "marketplace.sourceURLs"
            ]]
        )

        XCTAssertEqual(defaults.string(forKey: AppAppearance.storageKey), "light")
        XCTAssertEqual(appliedAppearances, [.light])
        XCTAssertNil(defaults.string(forKey: "rclone.lastContent"))
        XCTAssertEqual(appliedSourceLists.last, ["https://other.example/catalog.json"])
        XCTAssertNotNil(manager.lastSyncDescription)
    }

    func testToolContractPushAndApplyRespectDeclaredKeys() throws {
        receipts = [try makeReceipt()]
        toolPrefs["com.acme.window-snapper/snapper.gridColumns"] = 4
        let manager = makeManager()
        XCTAssertEqual(manager.enable(), .enabled)

        XCTAssertEqual(cloud.storage["tool.com.acme.window-snapper/snapper.gridColumns"] as? Int, 4)

        cloud.storage["tool.com.acme.window-snapper/snapper.showOverlay"] = true
        cloud.storage["tool.com.acme.window-snapper/not.declared"] = "evil"
        cloud.storage["tool.com.other.app/anything"] = "evil"
        NotificationCenter.default.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: [
                "tool.com.acme.window-snapper/snapper.showOverlay",
                "tool.com.acme.window-snapper/not.declared",
                "tool.com.other.app/anything"
            ]]
        )

        XCTAssertEqual(writtenToolPrefs.count, 1)
        XCTAssertEqual(writtenToolPrefs[0].key, "snapper.showOverlay")
        XCTAssertEqual(writtenToolPrefs[0].value as? Bool, true)
    }

    func testLocalDefaultsChangePushesWithoutEcho() {
        let manager = makeManager()
        XCTAssertEqual(manager.enable(), .enabled)

        defaults.set("light", forKey: AppAppearance.storageKey)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        XCTAssertEqual(cloud.storage["defaults.app.appearance"] as? String, "light")

        let writesBefore = cloud.synchronizeCount
        NotificationCenter.default.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: ["defaults.app.appearance"]]
        )
        XCTAssertEqual(cloud.storage["defaults.app.appearance"] as? String, "light")
        XCTAssertEqual(cloud.synchronizeCount, writesBefore)
    }

    func testUnrelatedDefaultsWriteDoesNotTouchTheCloud() {
        let manager = makeManager()
        XCTAssertEqual(manager.enable(), .enabled)
        let writesBefore = cloud.synchronizeCount

        defaults.set("session-junk", forKey: "rclone.lastContent")
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)

        XCTAssertEqual(cloud.synchronizeCount, writesBefore)
    }

    func testDisableStopsObserving() {
        let manager = makeManager()
        XCTAssertEqual(manager.enable(), .enabled)
        manager.disable()

        cloud.storage["defaults.app.appearance"] = "light"
        NotificationCenter.default.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: ["defaults.app.appearance"]]
        )

        XCTAssertFalse(manager.isEnabled)
        XCTAssertNil(defaults.string(forKey: AppAppearance.storageKey))
    }
}
