import XCTest
import ObjectiveC
import Observation
@testable import powertoys

@MainActor
final class MarketplaceManagerTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("marketplace-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private static let builtInToolIDs: Set<String> = [
        "rclone", "logs", "ruler", "awake", "color-picker", "text-extractor", "input-devices", "portman"
    ]

    private static let host = HostEnvironment(
        hostVersion: AppVersion("1.6.0")!,
        hostBuild: 10,
        macOSVersion: AppVersion("26.2")!
    )

    private static let acmeURL = URL(string: "https://raw.githubusercontent.com/acme/tools/main/catalog.json")!
    private static let betaURL = URL(string: "https://raw.githubusercontent.com/beta/tools/main/catalog.json")!

    private nonisolated final class FetchLog: @unchecked Sendable {
        var calls: [URL] = []
        var etags: [String?] = []
    }

    private func acmeData() throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/marketplace/valid-catalog.json")
        return try Data(contentsOf: url)
    }

    private var betaData: Data {
        Data("""
        {
          "formatVersion": 1,
          "source": { "id": "beta-tools", "name": "Beta Tools", "updated": "2026-07-02T12:00:00Z" },
          "tools": [
            {
              "id": "window-snapper",
              "name": "Window Snapper Fork",
              "summary": "Duplicate ID that must lose to the first-added source.",
              "category": "system",
              "manual": [],
              "iconURL": "https://example.com/icon.png",
              "version": "9.0",
              "build": 99,
              "minHostVersion": "1.6.0",
              "minHostBuild": 10,
              "minMacOSVersion": "26.0",
              "artifact": {
                "url": "https://example.com/fork.zip",
                "sha256": "aaaa456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                "bundleID": "com.beta.fork",
                "teamID": "ZYXWV98765",
                "architectures": ["arm64"]
              }
            },
            {
              "id": "beta-tool",
              "name": "Beta Tool",
              "summary": "A unique tool from the second source.",
              "category": "developer",
              "manual": [],
              "iconURL": "https://example.com/beta.png",
              "version": "1.0",
              "build": 1,
              "minHostVersion": "1.6.0",
              "minHostBuild": 10,
              "minMacOSVersion": "26.0",
              "artifact": {
                "url": "https://example.com/beta.zip",
                "sha256": "bbbb456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                "bundleID": "com.beta.tool",
                "teamID": "ZYXWV98765",
                "architectures": ["arm64"]
              }
            }
          ]
        }
        """.utf8)
    }

    private func makeManager(
        responses: [URL: Result<CatalogFetchResult, Error>],
        log: FetchLog = FetchLog(),
        uninstall: (@MainActor (MarketplaceReceipt) async throws -> Void)? = nil
    ) -> MarketplaceManager {
        MarketplaceManager(
            rootDirectory: root,
            reservedToolIDs: Self.builtInToolIDs,
            hostEnvironment: Self.host,
            fetch: { url, etag in
                log.calls.append(url)
                log.etags.append(etag)
                guard let response = responses[url] else { throw MarketplaceSourceError.httpStatus(404) }
                return try response.get()
            },
            uninstall: uninstall
        )
    }

    private func makeAcmeManager() throws -> MarketplaceManager {
        try makeManager(responses: [
            Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: "\"v1\""))
        ])
    }

    private func installFirstTool(_ manager: MarketplaceManager) async throws -> MarketplaceReceipt {
        let manifest = try XCTUnwrap(manager.catalogs.values.first { $0.source.id == "acme-tools" }?.tools.first)
        let receipt = MarketplaceReceipt(
            manifest: manifest,
            sourceID: "acme-tools",
            sourceURL: Self.acmeURL,
            installedAt: Date(timeIntervalSince1970: 1_780_000_000)
        )
        try await manager.recordInstall(receipt)
        return receipt
    }

    func testAddSourcePersistsAndAggregates() async throws {
        let manager = try makeAcmeManager()
        await manager.restore()
        try await manager.addSource(Self.acmeURL)

        XCTAssertEqual(manager.sources.count, 1)
        XCTAssertEqual(manager.sources[0].sourceID, "acme-tools")
        XCTAssertEqual(manager.sources[0].name, "Acme Tools")
        XCTAssertEqual(manager.sources[0].etag, "\"v1\"")
        XCTAssertNil(manager.sources[0].lastError)

        let entries = manager.entries
        XCTAssertEqual(entries.map(\.id), ["window-snapper", "clip-stack"])
        XCTAssertEqual(entries[0].status, .available)
        XCTAssertTrue(entries.allSatisfy(\.sourceAvailable))
    }

    func testTheBuiltInSourceStaysFirstAlsoWhenItCannotLoad() async throws {
        let url = MarketplaceManager.separateAppsURL
        let manager = try makeManager(responses: [Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: nil)),
                                                 url: .failure(MarketplaceSourceError.httpStatus(500))])
        try await manager.addSource(Self.acmeURL)
        await manager.addBuiltInSource()
        await manager.addBuiltInSource()
        XCTAssertEqual(manager.sources.map(\.url), [url, Self.acmeURL])

        await manager.refresh(url)
        XCTAssertNotNil(manager.sources[0].lastError)
        XCTAssertTrue(manager.needsRefresh(manager.sources[0]), "The page tries again each time it opens")

        // Another Mac's list never adds or removes it.
        XCTAssertFalse(MarketplaceSource.canSync(url))
        _ = await manager.applySyncedSourceURLs([])
        XCTAssertEqual(manager.sources.map(\.url), [url])

        let restored = makeManager(responses: [url: .success(CatalogFetchResult(data: betaData, etag: nil))])
        await restored.restore()
        await restored.addBuiltInSource()
        await restored.refresh(url)
        XCTAssertEqual(restored.sources.count, 1)
        XCTAssertNil(restored.sources[0].lastError)
        XCTAssertFalse(restored.entries.isEmpty)
    }

    func testOurOwnListSaysComingSoonOnlyWhileItIsNotPublished() async throws {
        let url = MarketplaceManager.separateAppsURL
        let missing = Result<CatalogFetchResult, Error>.failure(MarketplaceSourceError.httpStatus(404))
        let manager = try makeManager(responses: [Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: nil)), url: missing])
        try await manager.addSource(Self.acmeURL)
        await manager.addBuiltInSource()
        await manager.refresh(url)
        XCTAssertEqual(manager.sources[0].isComingSoon, true)
        XCTAssertNil(manager.sources[0].lastError)
        XCTAssertTrue(manager.needsRefresh(manager.sources[0]), "The page must ask again each time it opens")

        // A Mac that is offline, and another source that is gone, are real errors.
        let offline = makeManager(responses: [url: .failure(URLError(.notConnectedToInternet)), Self.acmeURL: missing])
        await offline.restore()
        await offline.refreshAll()
        XCTAssertTrue(offline.sources.allSatisfy { $0.lastError != nil && $0.isComingSoon == nil })

        let published = makeManager(responses: [url: .success(CatalogFetchResult(data: betaData, etag: nil))])
        await published.restore()
        await published.refresh(url)
        XCTAssertNil(published.sources[0].isComingSoon)
        XCTAssertNil(published.sources[0].lastError)
        // The list was there once, so now it is missing by mistake.
        let gone = makeManager(responses: [url: missing])
        await gone.restore()
        await gone.refresh(url)
        XCTAssertNotNil(gone.sources[0].lastError)
    }

    func testSourceChangesThatOverlapLoseNothing() async throws {
        let acme = try acmeData(), beta = betaData, betaURL = Self.betaURL
        let manager = MarketplaceManager(rootDirectory: root, reservedToolIDs: Self.builtInToolIDs, hostEnvironment: Self.host, fetch: { url, _ in
            try await Task.sleep(for: .milliseconds(50))
            return CatalogFetchResult(data: url == betaURL ? beta : acme, etag: nil)
        })

        let adds = [Self.acmeURL, betaURL, betaURL].map { url in Task { try await manager.addSource(url) } }
        for add in adds { _ = await add.result }
        XCTAssertEqual(Set(manager.sources.map(\.url)), [Self.acmeURL, betaURL])
        XCTAssertEqual(manager.sources.count, 2)

        let last = try XCTUnwrap(manager.sources.last?.url)
        let refresh = Task { await manager.refresh(last) }
        try await Task.sleep(for: .milliseconds(10))
        try await manager.removeSourceOnly(last)
        await refresh.value
        XCTAssertEqual(manager.sources.count, 1)
        XCTAssertNil(manager.catalogs[last.absoluteString])
    }

    func testAddSourceRejectsDuplicateAndNonHTTPS() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)

        do {
            try await manager.addSource(Self.acmeURL)
            XCTFail("Expected duplicateSource")
        } catch let error as MarketplaceSourceError {
            XCTAssertEqual(error, .duplicateSource)
        }

        do {
            try await manager.addSource(URL(string: "http://example.com/catalog.json")!)
            XCTFail("Expected invalidURL")
        } catch let error as MarketplaceSourceError {
            XCTAssertEqual(error, .invalidURL)
        }
        XCTAssertEqual(manager.sources.count, 1)
    }

    func testAddSourceFetchFailureSavesNothing() async throws {
        let manager = makeManager(responses: [:])
        do {
            try await manager.addSource(Self.acmeURL)
            XCTFail("Expected httpStatus")
        } catch let error as MarketplaceSourceError {
            XCTAssertEqual(error, .httpStatus(404))
        }
        XCTAssertTrue(manager.sources.isEmpty)

        let restored = try makeAcmeManager()
        await restored.restore()
        XCTAssertTrue(restored.sources.isEmpty)
    }

    func testRestoreLoadsPersistedStateWithoutFetching() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        _ = try await installFirstTool(manager)

        let log = FetchLog()
        let restored = makeManager(responses: [:], log: log)
        await restored.restoreInstalledTools()
        XCTAssertEqual(restored.receipts.count, 1)
        XCTAssertTrue(restored.catalogs.isEmpty)
        await restored.restore()

        XCTAssertTrue(log.calls.isEmpty)
        XCTAssertEqual(restored.sources.count, 1)
        XCTAssertEqual(restored.catalogs.count, 1)
        XCTAssertEqual(restored.receipts.map(\.toolID), ["window-snapper"])
        XCTAssertEqual(
            restored.entries.first(where: { $0.id == "window-snapper" })?.status,
            .installed
        )
    }

    func testConcurrentRestoresPublishReceiptsOnceBeforeReturning() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        let receipt = try await installFirstTool(manager)
        let restored = makeManager(responses: [:])
        var publications = 0
        @MainActor func observeReceipts() {
            withObservationTracking { _ = restored.receipts } onChange: {
                MainActor.assumeIsolated { publications += 1; observeReceipts() }
            }
        }
        observeReceipts()
        let callers = (0..<8).map { _ in
            Task { @MainActor in
                await restored.restore()
                XCTAssertTrue(restored.isRestored)
                XCTAssertEqual(restored.receipts, [receipt])
                XCTAssertEqual(restored.catalogs.count, 1)
            }
        }
        for caller in callers { await caller.value }
        XCTAssertEqual(publications, 1)
    }

    func testRefreshNotModifiedKeepsCatalog() async throws {
        let log = FetchLog()
        let manager = try makeManager(
            responses: [Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: "\"v1\""))],
            log: log
        )
        try await manager.addSource(Self.acmeURL)

        let notModified = makeManager(
            responses: [Self.acmeURL: .success(CatalogFetchResult(data: nil, etag: "\"v1\""))],
            log: log
        )
        await notModified.restore()
        await notModified.refreshAll()

        XCTAssertEqual(log.etags.last, "\"v1\"")
        XCTAssertEqual(notModified.catalogs.count, 1)
        XCTAssertNil(notModified.sources[0].lastError)
        XCTAssertNotNil(notModified.sources[0].lastRefreshed)
    }

    func testRefreshFailureKeepsOldCatalogAndRecordsError() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)

        let failing = makeManager(responses: [
            Self.acmeURL: .failure(MarketplaceSourceError.httpStatus(500))
        ])
        await failing.restore()
        await failing.refreshAll()

        XCTAssertEqual(failing.catalogs.count, 1)
        XCTAssertEqual(failing.sources[0].lastError, "Server returned HTTP 500")
        XCTAssertEqual(failing.entries.map(\.id), ["window-snapper", "clip-stack"])
    }

    func testDuplicateToolIDAcrossSourcesFirstAddedWins() async throws {
        let manager = try makeManager(responses: [
            Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: nil)),
            Self.betaURL: .success(CatalogFetchResult(data: betaData, etag: nil))
        ])
        try await manager.addSource(Self.acmeURL)
        try await manager.addSource(Self.betaURL)

        let entries = manager.entries
        XCTAssertEqual(entries.map(\.id), ["window-snapper", "clip-stack", "beta-tool"])
        let snapper = try XCTUnwrap(entries.first { $0.id == "window-snapper" })
        XCTAssertEqual(snapper.sourceURL, Self.acmeURL)
        XCTAssertEqual(snapper.manifest?.name, "Window Snapper")
    }

    func testUpdateDetectionThroughEntries() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        let manifest = try XCTUnwrap(manager.catalogs[Self.acmeURL.absoluteString]?.tools.first)
        let stale = MarketplaceToolManifest(
            id: manifest.id,
            name: manifest.name,
            summary: manifest.summary,
            category: manifest.category,
            manual: manifest.manual,
            iconURL: manifest.iconURL,
            version: "2.0.0",
            build: manifest.build - 1,
            minHostVersion: manifest.minHostVersion,
            minHostBuild: manifest.minHostBuild,
            minMacOSVersion: manifest.minMacOSVersion,
            artifact: manifest.artifact,
            settingsSync: manifest.settingsSync
        )
        try await manager.recordInstall(MarketplaceReceipt(
            manifest: stale,
            sourceID: "acme-tools",
            sourceURL: Self.acmeURL,
            installedAt: Date(timeIntervalSince1970: 1_780_000_000)
        ))

        XCTAssertEqual(
            manager.entries.first(where: { $0.id == "window-snapper" })?.status,
            .updateAvailable
        )
    }

    func testRemoveSourceOnlyKeepsReceiptsAndReconnects() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        let receipt = try await installFirstTool(manager)

        try await manager.removeSourceOnly(Self.acmeURL)

        XCTAssertTrue(manager.sources.isEmpty)
        XCTAssertTrue(manager.catalogs.isEmpty)
        XCTAssertEqual(manager.receipts, [receipt])
        XCTAssertFalse(manager.sourceAvailable(for: receipt))

        let orphan = try XCTUnwrap(manager.entries.first { $0.id == "window-snapper" })
        XCTAssertEqual(orphan.status, .installed)
        XCTAssertFalse(orphan.sourceAvailable)
        XCTAssertNil(orphan.manifest)

        try await manager.addSource(Self.acmeURL)
        XCTAssertTrue(manager.sourceAvailable(for: receipt))
        let reconnected = try XCTUnwrap(manager.entries.first { $0.id == "window-snapper" })
        XCTAssertEqual(reconnected.status, .installed)
        XCTAssertNotNil(reconnected.manifest)
    }

    func testRemoveSourceAndAppsUninstallsOnlyOwnedReceipts() async throws {
        let uninstalledBox = FetchLog()
        let manager = try makeManager(
            responses: [
                Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: nil)),
                Self.betaURL: .success(CatalogFetchResult(data: betaData, etag: nil))
            ],
            uninstall: { receipt in
                uninstalledBox.calls.append(URL(string: "uninstalled://\(receipt.toolID)")!)
            }
        )
        try await manager.addSource(Self.acmeURL)
        try await manager.addSource(Self.betaURL)
        _ = try await installFirstTool(manager)
        let betaManifest = try XCTUnwrap(manager.catalogs[Self.betaURL.absoluteString]?.tools.last)
        let betaReceipt = MarketplaceReceipt(
            manifest: betaManifest,
            sourceID: "beta-tools",
            sourceURL: Self.betaURL,
            installedAt: Date(timeIntervalSince1970: 1_780_000_000)
        )
        try await manager.recordInstall(betaReceipt)

        let failed = try await manager.removeSourceAndApps(Self.acmeURL)

        XCTAssertTrue(failed.isEmpty)
        XCTAssertEqual(uninstalledBox.calls.map(\.absoluteString), ["uninstalled://window-snapper"])
        XCTAssertEqual(manager.receipts.map(\.toolID), ["beta-tool"])
        XCTAssertEqual(manager.sources.map(\.url), [Self.betaURL])

        let receiptFile = await manager.store.installedDirectory(toolID: "window-snapper")
            .appendingPathComponent("receipt.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: receiptFile.path))
    }

    func testInstalledToolsExposeMarketplaceTools() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        _ = try await installFirstTool(manager)

        let tools = manager.installedTools
        XCTAssertEqual(tools.map(\.id), ["window-snapper"])
        XCTAssertEqual(tools.first?.category, .system)
        XCTAssertNil(tools.first?.iconFileURL)

        let icon = try await manager.store.saveIcon(Data([0, 1, 2]), toolID: "window-snapper", source: Self.acmeURL,
                                                    iconURL: URL(string: "https://example.com/icon.png")!)
        try await manager.recordInstall(try XCTUnwrap(manager.receipts.first))
        XCTAssertEqual(manager.installedTools.first?.iconFileURL, icon)
    }

    func testIconsBelongToTheirSourceAndFollowTheCatalog() async throws {
        let changed = URL(string: "https://example.com/new.png")!, offline = URL(string: "https://example.com/offline.png")!
        let acmeIcon = Data("acme".utf8), betaIcon = Data("beta".utf8), changedIcon = Data("changed".utf8)
        let first = try MarketplaceCatalog.decode(acmeData(), reservedToolIDs: []).tools[0]
        let other = try MarketplaceCatalog.decode(betaData, reservedToolIDs: []).tools[0]
        XCTAssertEqual(first.id, other.id)
        func with(_ iconURL: URL) -> MarketplaceToolManifest {
            MarketplaceToolManifest(id: first.id, name: first.name, summary: first.summary, category: first.category, manual: first.manual,
                                    iconURL: iconURL, version: first.version, build: first.build, minHostVersion: first.minHostVersion,
                                    minHostBuild: first.minHostBuild, minMacOSVersion: first.minMacOSVersion, artifact: first.artifact,
                                    settingsSync: first.settingsSync)
        }
        let log = FetchLog()
        let manager = makeManager(responses: [
            first.iconURL: .success(CatalogFetchResult(data: acmeIcon, etag: nil)),
            other.iconURL: .success(CatalogFetchResult(data: betaIcon, etag: nil)),
            changed: .success(CatalogFetchResult(data: changedIcon, etag: nil))
        ], log: log)
        try await manager.recordInstall(MarketplaceReceipt(manifest: first, sourceID: "acme-tools", sourceURL: Self.acmeURL, installedAt: Date()))

        func icon(_ manifest: MarketplaceToolManifest, _ source: URL) async throws -> Data {
            let file = await manager.fetchIconIfNeeded(for: manifest, source: source)
            return try Data(contentsOf: XCTUnwrap(file))
        }
        var shown = try await icon(first, Self.acmeURL)
        XCTAssertEqual(shown, acmeIcon)
        let installedIcon = manager.installedTools.first?.iconFileURL
        shown = try await icon(other, Self.betaURL)
        XCTAssertEqual(shown, betaIcon)
        XCTAssertEqual(manager.installedTools.first?.iconFileURL, installedIcon, "Another source's icon replaced the installed tool's")
        shown = try await icon(first, Self.acmeURL)
        XCTAssertEqual(shown, acmeIcon)
        XCTAssertEqual(log.calls.count, 2, "A saved icon loads once")

        shown = try await icon(with(changed), Self.acmeURL)
        XCTAssertEqual(shown, changedIcon)
        shown = try await icon(with(offline), Self.acmeURL)
        XCTAssertEqual(shown, changedIcon, "The last icon stays when the new one cannot load")
    }

    func testOnlyStaleSourcesRefreshWhenThePageOpens() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        var source = manager.sources[0]
        let refreshed = try XCTUnwrap(source.lastRefreshed)
        XCTAssertFalse(manager.needsRefresh(source, now: refreshed.addingTimeInterval(5 * 60 * 60)))
        XCTAssertTrue(manager.needsRefresh(source, now: refreshed.addingTimeInterval(6 * 60 * 60)))
        XCTAssertTrue(manager.needsRefresh(source, now: refreshed.addingTimeInterval(-60)))
        source.lastError = "Server returned HTTP 500"
        XCTAssertTrue(manager.needsRefresh(source, now: refreshed))
    }

    func testRefreshWithoutASavedCatalogAsksForAllOfIt() async throws {
        let manager = try makeAcmeManager()
        try await manager.addSource(Self.acmeURL)
        await manager.store.deleteCatalogData(cacheKey: MarketplaceStore.cacheKey(for: Self.acmeURL))

        let log = FetchLog()
        let restored = try makeManager(
            responses: [Self.acmeURL: .success(CatalogFetchResult(data: acmeData(), etag: "\"v1\""))], log: log)
        await restored.restore()
        XCTAssertTrue(restored.needsRefresh(restored.sources[0]))
        await restored.refreshAll()
        XCTAssertEqual(log.etags, [nil])
        XCTAssertEqual(restored.catalogs.count, 1)
    }

    func testSyncedListKeepsASourceWithATokenOnThisMac() async throws {
        let withToken = URL(string: "https://raw.githubusercontent.com/acme/private/main/catalog.json?token=secret")!
        let manager = try makeManager(responses: [
            withToken: .success(CatalogFetchResult(data: acmeData(), etag: nil)),
            Self.betaURL: .success(CatalogFetchResult(data: betaData, etag: nil))
        ])
        try await manager.addSource(withToken)
        try await manager.addSource(Self.betaURL)

        let failed = await manager.applySyncedSourceURLs([Self.acmeURL.absoluteString])

        XCTAssertEqual(failed, [Self.acmeURL.absoluteString])
        XCTAssertEqual(manager.sources.map(\.url), [withToken])
    }

    func testRejectsOversizedCatalog() async throws {
        let huge = Data(repeating: 0x20, count: MarketplaceManager.maxCatalogBytes + 1)
        let manager = makeManager(responses: [
            Self.acmeURL: .success(CatalogFetchResult(data: huge, etag: nil))
        ])
        do {
            try await manager.addSource(Self.acmeURL)
            XCTFail("Expected catalogTooLarge")
        } catch let error as MarketplaceSourceError {
            XCTAssertEqual(error, .catalogTooLarge)
        }
    }

    // MARK: What a closed app left on in the root helper

    private nonisolated final class StopLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stops = 0
        var count: Int { lock.withLock { stops } }
        func stop() { lock.withLock { stops += 1 } }
    }

    private func makeManager(stops: StopLog, answer: String = "") -> MarketplaceManager {
        MarketplaceManager(
            rootDirectory: root,
            reservedToolIDs: Self.builtInToolIDs,
            hostEnvironment: Self.host,
            fetch: { _, _ in throw MarketplaceSourceError.httpStatus(404) },
            stopSandboxRecovery: {
                stops.stop()
                return answer
            },
            recoveryClient: Self.recoveryClient
        )
    }

    private func receipt(toolID: String, bundleID: String) throws -> MarketplaceReceipt {
        try MarketplaceReceipt.decode(Data("""
        {
          "toolID": "\(toolID)", "name": "\(toolID)", "summary": "", "category": "system", "manual": [],
          "version": "1.0", "build": 1, "bundleID": "\(bundleID)", "teamID": "GF57JXJF5A", "sourceID": "samhq",
          "sourceURL": "https://example.com/catalog.json", "installedAt": "2026-07-01T00:00:00Z"
        }
        """.utf8))
    }

    private static let fans = "com.surajmandal.macpowertoys.fan"
    private static let recoveryClient = "com.surajmandal.macpowertoys.example"

    func testOffStopsSandboxRecoveryOfAClosedApp() async throws {
        let stops = StopLog()
        let manager = makeManager(stops: stops)
        // Nothing runs from this folder, so both apps are closed and none of their own code can stop anything.
        let fans = SeparateAppTool(id: "fan", app: root.appendingPathComponent("Fans.app", isDirectory: true),
                                   bundleID: Self.fans, iconFileURL: nil)
        let client = SeparateAppTool(id: "example", app: root.appendingPathComponent("Example.app", isDirectory: true),
                                     bundleID: Self.recoveryClient, iconFileURL: nil)

        try await SeparateApps.shared.setRunning(false, fans, marketplace: manager)
        XCTAssertEqual(stops.count, 0, "Fans leaves no recovery on")
        try await SeparateApps.shared.setRunning(false, client, marketplace: manager)
        XCTAssertEqual(stops.count, 1)
        // An app in Applications has no receipt. Its Uninstall takes the same way out before the app goes to the Trash.
        try await manager.shutDown(client.app, bundleID: client.bundleID)
        XCTAssertEqual(stops.count, 2)
    }

    func testUninstallStopsSandboxRecoveryOfAClosedApp() async throws {
        let stops = StopLog()
        let manager = makeManager(stops: stops)
        let fans = try receipt(toolID: "fan", bundleID: Self.fans)
        let client = try receipt(toolID: "example", bundleID: Self.recoveryClient)
        try await manager.recordInstall(fans)
        try await manager.recordInstall(client)

        try await manager.uninstall(fans)
        XCTAssertEqual(stops.count, 0, "Fans leaves no recovery on")
        try await manager.uninstall(client)
        XCTAssertEqual(stops.count, 1)
        XCTAssertTrue(manager.receipts.isEmpty)
    }

    func testAHelperThatDoesNotAnswerNeverHoldsUpOffOrUninstall() async throws {
        let stops = StopLog()
        let manager = makeManager(stops: stops, answer: "The helper did not answer.")
        let client = try receipt(toolID: "example", bundleID: Self.recoveryClient)
        try await manager.recordInstall(client)

        try await manager.shutDown(root.appendingPathComponent("Example.app", isDirectory: true), bundleID: client.bundleID)
        try await manager.uninstall(client)

        XCTAssertEqual(stops.count, 2)
        XCTAssertTrue(manager.receipts.isEmpty)
    }

    func testTheCallToTheRootHelperMatchesTheHelpersContract() {
        XCTAssertEqual(SeparateAppLeftovers.helper, MacPowerToysHelperContract.machServiceName)
        XCTAssertEqual(SeparateAppLeftovers.helperPath, MacPowerToysHelperContract.installedPath)
        XCTAssertEqual(SeparateAppLeftovers.helperRequirement, MacPowerToysHelperContract.helperRequirement)
        // The same selectors with the same argument types as the helper's own protocol.
        for selector in ["setSandboxRecovery:reply:", "removeHelperWithReply:"].map(NSSelectorFromString) {
            let asked = protocol_getMethodDescription(SandboxRecoverySwitch.self, selector, true, true)
            let answered = protocol_getMethodDescription(MacPowerToysHelperXPCProtocol.self, selector, true, true)
            XCTAssertNotNil(asked.name)
            XCTAssertNotNil(asked.types)
            XCTAssertEqual(asked.types.map { String(cString: $0) }, answered.types.map { String(cString: $0) })
        }
    }
}
