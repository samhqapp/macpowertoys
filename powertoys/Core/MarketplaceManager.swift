//
//  MarketplaceManager.swift
//  powertoys
//

import AppKit
import CryptoKit
import Foundation

// MARK: - Source

nonisolated struct MarketplaceSource: Codable, Equatable, Sendable, Identifiable {
    let url: URL
    var addedAt: Date
    var sourceID: String?
    var name: String?
    var etag: String?
    var lastRefreshed: Date?
    var lastError: String?
    /// Our own list is not on the server yet, so its apps come later. No other source gets this.
    var isComingSoon: Bool?

    var id: String { url.absoluteString }

    var displayName: String { name ?? url.host() ?? url.absoluteString }

    var isBuiltIn: Bool { url == MarketplaceManager.separateAppsURL }

    /// A query can carry a token (`?token=`), so such a URL never goes to iCloud. Every Mac has the built-in source anyway.
    static func canSync(_ url: URL) -> Bool { url.query() == nil && url != MarketplaceManager.separateAppsURL }
}

nonisolated enum MarketplaceSourceError: Error, Equatable {
    case invalidURL
    case duplicateSource
    case unknownSource
    case httpStatus(Int)
    case catalogTooLarge
}

// MARK: - Fetching

nonisolated struct CatalogFetchResult: Sendable {
    let data: Data?
    let etag: String?
}

typealias CatalogFetcher = @Sendable (URL, String?) async throws -> CatalogFetchResult

// MARK: - Aggregated Entry

nonisolated struct MarketplaceEntry: Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case available
        case incompatible
        case installed
        case updateAvailable
    }

    let id: String
    let manifest: MarketplaceToolManifest?
    let receipt: MarketplaceReceipt?
    let sourceURL: URL?
    let sourceName: String
    let status: Status
    let sourceAvailable: Bool

    var name: String { manifest?.name ?? receipt?.name ?? id }
    var summary: String { manifest?.summary ?? receipt?.summary ?? "" }
}

// MARK: - Store

actor MarketplaceStore {
    let root: URL
    private let fm = FileManager.default
    private let trash: @Sendable (URL) throws -> Void

    /// Tests never fill the Trash of this Mac.
    static let moveToTrash: @Sendable (URL) throws -> Void = { url in
        if AppRuntime.isRunningTests { try FileManager.default.removeItem(at: url) }
        else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    }

    init(root: URL, trash: @escaping @Sendable (URL) throws -> Void = MarketplaceStore.moveToTrash) {
        self.root = root
        self.trash = trash
    }

    private var sourcesURL: URL { root.appendingPathComponent("Sources/sources.json") }
    private var cacheDirectory: URL { root.appendingPathComponent("Cache") }
    private var iconsDirectory: URL { root.appendingPathComponent("Cache/Icons") }
    private var installedDirectory: URL { root.appendingPathComponent("Installed") }

    nonisolated static func cacheKey(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    nonisolated func installedDirectory(toolID: String) -> URL {
        root.appendingPathComponent("Installed", isDirectory: true).appendingPathComponent(toolID, isDirectory: true)
    }

    func loadSources() -> [MarketplaceSource] {
        guard let data = try? Data(contentsOf: sourcesURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([MarketplaceSource].self, from: data)) ?? []
    }

    func saveSources(_ sources: [MarketplaceSource]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sources)
        try fm.createDirectory(at: sourcesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: sourcesURL, options: .atomic)
    }

    func loadCatalogData(cacheKey: String) -> Data? {
        try? Data(contentsOf: cacheDirectory.appendingPathComponent("\(cacheKey).json"))
    }

    func saveCatalogData(_ data: Data, cacheKey: String) throws {
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try data.write(to: cacheDirectory.appendingPathComponent("\(cacheKey).json"), options: .atomic)
    }

    func deleteCatalogData(cacheKey: String) {
        try? fm.removeItem(at: cacheDirectory.appendingPathComponent("\(cacheKey).json"))
    }

    func loadReceipts() -> [MarketplaceReceipt] {
        guard let entries = try? fm.contentsOfDirectory(at: installedDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        return entries.compactMap { directory in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("receipt.json")) else {
                return nil
            }
            return try? MarketplaceReceipt.decode(data)
        }
        .sorted { $0.toolID < $1.toolID }
    }

    func saveReceipt(_ receipt: MarketplaceReceipt) throws {
        let directory = installedDirectory(toolID: receipt.toolID)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try receipt.encoded().write(to: directory.appendingPathComponent("receipt.json"), options: .atomic)
    }

    /// To the Trash: the app keeps its data in this folder too.
    func deleteInstalled(toolID: String) throws {
        let directory = installedDirectory(toolID: toolID)
        if fm.fileExists(atPath: directory.path) { try trash(directory) }
    }

    private nonisolated static func iconPrefix(toolID: String, source: URL) -> String { "\(toolID)-\(cacheKey(for: source))-" }

    private func iconFile(toolID: String, source: URL, iconURL: URL) -> URL {
        iconsDirectory.appendingPathComponent(Self.iconPrefix(toolID: toolID, source: source) + Self.cacheKey(for: iconURL) + ".png")
    }

    /// The last icon saved for a tool of this source, whatever its `iconURL` was.
    func cachedIconURL(toolID: String, source: URL) -> URL? {
        let names = (try? fm.contentsOfDirectory(atPath: iconsDirectory.path)) ?? []
        let prefix = Self.iconPrefix(toolID: toolID, source: source)
        // Older versions saved one icon per tool ID.
        guard let name = names.first(where: { $0.hasPrefix(prefix) }) ?? names.first(where: { $0 == "\(toolID).png" }) else { return nil }
        return iconsDirectory.appendingPathComponent(name)
    }

    func cachedIconURL(toolID: String, source: URL, iconURL: URL) -> URL? {
        let url = iconFile(toolID: toolID, source: source, iconURL: iconURL)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    func saveIcon(_ data: Data, toolID: String, source: URL, iconURL: URL) throws -> URL {
        try fm.createDirectory(at: iconsDirectory, withIntermediateDirectories: true)
        let url = iconFile(toolID: toolID, source: source, iconURL: iconURL)
        try data.write(to: url, options: .atomic)
        let prefix = Self.iconPrefix(toolID: toolID, source: source)
        for old in (try? fm.contentsOfDirectory(atPath: iconsDirectory.path)) ?? [] where old.hasPrefix(prefix) && old != url.lastPathComponent {
            try? fm.removeItem(at: iconsDirectory.appendingPathComponent(old))
        }
        return url
    }
}

// MARK: - Manager

@Observable
@MainActor
final class MarketplaceManager {
    static let shared = MarketplaceManager()

    static let maxCatalogBytes = 5_000_000

    private(set) var sources: [MarketplaceSource] = []
    private(set) var catalogs: [String: MarketplaceCatalog] = [:]
    private(set) var receipts: [MarketplaceReceipt] = []
    private(set) var isRestored = false
    @ObservationIgnored private var restoration: Task<Void, Never>?
    private var installedIconURLs: [String: URL] = [:]

    let store: MarketplaceStore
    private let reservedToolIDs: Set<String>
    private let hostEnvironment: HostEnvironment
    private let fetch: CatalogFetcher
    private let installerAdapters: InstallerAdapters
    private let terminateRunningApplications: (@MainActor @Sendable (String) async throws -> Void)?
    private let uninstallHandler: (@MainActor (MarketplaceReceipt) async throws -> Void)?
    private let stopSandboxRecovery: @Sendable () async -> String
    private let recoveryClient: String?
    private var installerInstance: MarketplaceInstaller?

    init(
        rootDirectory: URL? = nil,
        reservedToolIDs: Set<String>? = nil,
        hostEnvironment: HostEnvironment = .current,
        fetch: CatalogFetcher? = nil,
        installerAdapters: InstallerAdapters = .live,
        terminateRunningApplications: (@MainActor @Sendable (String) async throws -> Void)? = nil,
        uninstall: (@MainActor (MarketplaceReceipt) async throws -> Void)? = nil,
        stopSandboxRecovery: (@Sendable () async -> String)? = nil,
        recoveryClient: String? = PrivateCompanions.recoveryClient,
        trash: @escaping @Sendable (URL) throws -> Void = MarketplaceStore.moveToTrash
    ) {
        self.recoveryClient = recoveryClient
        self.stopSandboxRecovery = stopSandboxRecovery ?? { await SeparateAppLeftovers.stopSandboxRecovery() }
        store = MarketplaceStore(
            root: rootDirectory
                ?? AppDataLocation.directory.appendingPathComponent("Marketplace", isDirectory: true),
            trash: trash
        )
        self.reservedToolIDs = reservedToolIDs ?? Set(ToolRegistry.builtInTools.map(\.id))
        self.hostEnvironment = hostEnvironment
        self.fetch = fetch ?? Self.httpFetcher
        self.installerAdapters = installerAdapters
        self.terminateRunningApplications = terminateRunningApplications
        uninstallHandler = uninstall
    }

    private var installer: MarketplaceInstaller {
        if let installerInstance { return installerInstance }
        let created = MarketplaceInstaller(store: store, adapters: installerAdapters)
        installerInstance = created
        return created
    }

    static let httpFetcher: CatalogFetcher = { url, etag in
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200:
            return CatalogFetchResult(data: data, etag: http.value(forHTTPHeaderField: "ETag"))
        case 304:
            return CatalogFetchResult(data: nil, etag: etag)
        default:
            throw MarketplaceSourceError.httpStatus(http.statusCode)
        }
    }

    // MARK: Restoration

    func restoreInstalledTools() async {
        guard !isRestored else { return }
        if let restoration { await restoration.value; return }
        let task = Task { await restoreSnapshot() }
        restoration = task
        await task.value
        restoration = nil
    }

    private func restoreSnapshot() async {
        let loadedSources = await store.loadSources()
        let loadedReceipts = await store.loadReceipts()
        var loadedIconURLs: [String: URL] = [:]
        for receipt in loadedReceipts {
            loadedIconURLs[receipt.toolID] = await store.cachedIconURL(toolID: receipt.toolID, source: receipt.sourceURL)
        }
        sources = loadedSources
        receipts = loadedReceipts
        installedIconURLs = loadedIconURLs
        isRestored = true
    }

    private var didLoadCatalogs = false

    func restore() async {
        await restoreInstalledTools()
        guard !didLoadCatalogs else { return }
        for source in sources where catalogs[source.id] == nil {
            guard let data = await store.loadCatalogData(cacheKey: MarketplaceStore.cacheKey(for: source.url)) else {
                continue
            }
            do {
                guard sources.contains(source), catalogs[source.id] == nil else { continue }
                catalogs[source.id] = try MarketplaceCatalog.decode(data, reservedToolIDs: reservedToolIDs)
            } catch {
                LogManager.shared.warning(
                    "Dropping invalid cached catalog for \(source.url): \(error)",
                    source: "MarketplaceManager"
                )
            }
        }
        didLoadCatalogs = true
    }

    // MARK: Sources

    func addSource(_ url: URL) async throws {
        guard MarketplaceCatalog.isHTTPS(url) else { throw MarketplaceSourceError.invalidURL }
        guard !sources.contains(where: { $0.url == url }) else { throw MarketplaceSourceError.duplicateSource }

        let result = try await fetch(url, nil)
        guard let data = result.data else { throw MarketplaceSourceError.httpStatus(304) }
        let catalog = try decodeCatalog(data)

        var source = MarketplaceSource(url: url, addedAt: Date())
        source.sourceID = catalog.source.id
        source.name = catalog.source.name
        source.etag = result.etag
        source.lastRefreshed = Date()

        // Another add can finish while this one loads, such as iCloud sync at launch. The list changes before the first
        // write, so a change that overlaps always saves the current list.
        guard !sources.contains(where: { $0.url == url }) else { throw MarketplaceSourceError.duplicateSource }
        sources.append(source)
        catalogs[source.id] = catalog
        do {
            try await store.saveCatalogData(data, cacheKey: MarketplaceStore.cacheKey(for: url))
            try await store.saveSources(sources)
        } catch {
            sources.removeAll { $0.url == url }
            catalogs[source.id] = nil
            throw error
        }
        NotificationCenter.default.post(name: .marketplaceSourcesChanged, object: nil)
        LogManager.shared.info("Added marketplace source \(catalog.source.name) (\(ActivationDiagnostics.redacted(url)))", source: "MarketplaceManager")
    }

    /// The catalog of the tools that left MacPowerToys for their own apps (`Companion`).
    nonisolated static let separateAppsURL = URL(string: "https://raw.githubusercontent.com/samhqapp/releases/main/macpowertoys/catalog.json")!

    /// Puts our own catalog first in the list. It is part of the app: it stays while it cannot load, so the page can say
    /// why, and it never syncs or gets a Remove button.
    func addBuiltInSource() async {
        guard sources.first?.url != Self.separateAppsURL else { return }
        var source = sources.first { $0.url == Self.separateAppsURL } ?? MarketplaceSource(url: Self.separateAppsURL, addedAt: Date())
        source.name = source.name ?? "MacPowerToys apps"
        sources.removeAll { $0.url == source.url }
        sources.insert(source, at: 0)
        try? await store.saveSources(sources)
        NotificationCenter.default.post(name: .marketplaceSourcesChanged, object: nil)
    }

    /// Makes the sources match the iCloud list. Returns the URLs that could not be added, so the next push keeps them.
    func applySyncedSourceURLs(_ urlStrings: [String]) async -> [String] {
        let desired = urlStrings.compactMap(URL.init(string:)).filter { MarketplaceCatalog.isHTTPS($0) && MarketplaceSource.canSync($0) }
        // Read before the first add, so a source that the user adds meanwhile stays.
        let removed = sources.filter { MarketplaceSource.canSync($0.url) && !desired.contains($0.url) }
        var failed: [String] = []
        for url in desired where !sources.contains(where: { $0.url == url }) {
            do {
                try await addSource(url)
            } catch MarketplaceSourceError.duplicateSource {
            } catch {
                failed.append(url.absoluteString)
                LogManager.shared.warning("Could not add synced source \(url): \(describe(error))", source: "MarketplaceManager")
            }
        }
        for source in removed {
            try? await removeSourceOnly(source.url)
        }
        return failed
    }

    /// The Marketplace page refreshes only these when it opens: not refreshed for 6 hours, failed, or with no saved catalog.
    func needsRefresh(_ source: MarketplaceSource, now: Date = Date()) -> Bool {
        guard source.lastError == nil, catalogs[source.id] != nil, let last = source.lastRefreshed else { return true }
        // A date in the future comes from a changed clock.
        return !(0..<6 * 60 * 60).contains(now.timeIntervalSince(last))
    }

    func refreshAll() async {
        for source in sources {
            await refresh(source.url)
        }
    }

    func refresh(_ url: URL) async {
        guard var source = sources.first(where: { $0.url == url }) else { return }
        // Someone can remove the source, or remove it and add it again, while its catalog loads.
        let added = source.addedAt
        func position() -> Int? { sources.firstIndex { $0.url == url && $0.addedAt == added } }
        do {
            // Without a saved catalog, "not modified" would leave the source empty.
            let result = try await fetch(url, catalogs[source.id] == nil ? nil : source.etag)
            guard position() != nil else { return }
            if let data = result.data {
                let catalog = try decodeCatalog(data)
                try await store.saveCatalogData(data, cacheKey: MarketplaceStore.cacheKey(for: url))
                catalogs[source.id] = catalog
                source.sourceID = catalog.source.id
                source.name = catalog.source.name
                source.etag = result.etag
            }
            source.lastRefreshed = Date()
            source.lastError = nil
            source.isComingSoon = nil
        } catch MarketplaceSourceError.httpStatus(404) where source.isBuiltIn && catalogs[source.id] == nil {
            source.lastError = nil
            source.isComingSoon = true
        } catch {
            source.isComingSoon = nil
            source.lastError = describe(error)
            LogManager.shared.warning(
                "Failed to refresh marketplace source \(ActivationDiagnostics.redacted(url)): \(source.lastError ?? "")",
                source: "MarketplaceManager"
            )
        }
        guard let index = position() else { return }
        sources[index] = source
        try? await store.saveSources(sources)
    }

    func removeSourceOnly(_ url: URL) async throws {
        guard let index = sources.firstIndex(where: { $0.url == url && !$0.isBuiltIn }) else { throw MarketplaceSourceError.unknownSource }
        let removed = sources.remove(at: index)
        do {
            try await store.saveSources(sources)
        } catch {
            sources.append(removed)
            throw error
        }
        catalogs[url.absoluteString] = nil
        await store.deleteCatalogData(cacheKey: MarketplaceStore.cacheKey(for: url))
        NotificationCenter.default.post(name: .marketplaceSourcesChanged, object: nil)
        LogManager.shared.info("Removed marketplace source \(ActivationDiagnostics.redacted(url)) (apps kept)", source: "MarketplaceManager")
    }

    func removeSourceAndApps(_ url: URL) async throws -> [String] {
        let owned = receipts.filter { $0.sourceURL == url }
        var failedToolIDs: [String] = []
        for receipt in owned {
            do {
                try await uninstall(receipt)
            } catch {
                failedToolIDs.append(receipt.toolID)
                LogManager.shared.error(
                    "Failed to uninstall \(receipt.toolID): \(describe(error))",
                    source: "MarketplaceManager"
                )
            }
        }
        try await removeSourceOnly(url)
        return failedToolIDs
    }

    // MARK: Installed tools

    func installTool(_ manifest: MarketplaceToolManifest, from source: MarketplaceSource) async throws {
        if DemoMode.blocks("marketplace.install") { throw CocoaError(.featureUnsupported) }
        guard manifest.isCompatible(with: hostEnvironment) else {
            throw MarketplaceInstallError.incompatible
        }
        let receipt = try await installer.install(
            manifest,
            sourceID: source.sourceID ?? source.id,
            sourceURL: source.url,
            beforeActivation: {
                try await self.quitInstalledTool(manifest.id, bundleID: manifest.artifact.bundleID)
            }
        )
        try await recordInstall(receipt)
        LogManager.shared.info(
            "Installed \(manifest.name) \(manifest.version) (build \(manifest.build))",
            source: "MarketplaceManager"
        )
    }

    func installedAppURL(for toolID: String) async -> URL? {
        let url = store.installedDirectory(toolID: toolID)
            .appendingPathComponent(MarketplaceInstaller.appBundleName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func launchInstalledTool(toolID: String, activateApp: Bool = true) async throws {
        guard let appURL = await installedAppURL(for: toolID) else {
            throw MarketplaceInstallError.appMissing
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activateApp
        try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
    }

    func recordInstall(_ receipt: MarketplaceReceipt) async throws {
        try await store.saveReceipt(receipt)
        receipts.removeAll { $0.toolID == receipt.toolID }
        receipts.append(receipt)
        receipts.sort { $0.toolID < $1.toolID }
        installedIconURLs[receipt.toolID] = await store.cachedIconURL(toolID: receipt.toolID, source: receipt.sourceURL)
        NotificationCenter.default.post(name: .marketplaceReceiptsChanged, object: nil)
    }

    private func quitInstalledTool(_ toolID: String, bundleID: String) async throws {
        if let terminateRunningApplications {
            try await terminateRunningApplications(bundleID)
            return
        }
        guard let url = await installedAppURL(for: toolID) else { return }
        try await quit(url)
    }

    /// Quits every running copy of the app at `url`, and waits until it has.
    func quit(_ url: URL) async throws {
        let path = url.resolvingSymlinksInPath().path
        // Another copy with the same bundle ID may be running outside the Marketplace.
        // Quit embedded helpers too, since they can outlive the app.
        func runningCopies() -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && (($0.bundleURL?.resolvingSymlinksInPath().path ?? "") + "/").hasPrefix(path + "/")
            }
        }
        let apps = runningCopies()
        for app in apps { app.terminate() }
        let deadline = ContinuousClock.now + .seconds(3)
        while apps.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else { throw MarketplaceInstallError.toolStillRunning }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard runningCopies().isEmpty else { throw MarketplaceInstallError.toolStillRunning }
    }

    /// Off and Uninstall: quits the app, then stops what it left on in the root helper.
    func shutDown(_ url: URL, bundleID: String) async throws {
        try await quit(url)
        await stopLeftovers(of: bundleID)
    }

    /// An app that was already closed runs none of its own code, so it cannot stop this itself. A helper that does
    /// not answer never holds up Off or Uninstall.
    private func stopLeftovers(of bundleID: String) async {
        guard bundleID == recoveryClient else { return }
        let message = await stopSandboxRecovery()
        guard !message.isEmpty else { return }
        LogManager.shared.warning("Sandbox recovery may still be on: \(message)", source: "MarketplaceManager")
    }

    func uninstall(_ receipt: MarketplaceReceipt) async throws {
        if DemoMode.blocks("marketplace.uninstall") { throw CocoaError(.featureUnsupported) }
        if let uninstallHandler {
            try await uninstallHandler(receipt)
        } else {
            try await quitInstalledTool(receipt.toolID, bundleID: receipt.bundleID)
        }
        try Task.checkCancellation()
        await stopLeftovers(of: receipt.bundleID)
        try await store.deleteInstalled(toolID: receipt.toolID)
        receipts.removeAll { $0.toolID == receipt.toolID }
        installedIconURLs[receipt.toolID] = nil
        NotificationCenter.default.post(name: .marketplaceReceiptsChanged, object: nil)
    }

    func sourceAvailable(for receipt: MarketplaceReceipt) -> Bool {
        sources.contains { $0.url == receipt.sourceURL || $0.sourceID == receipt.sourceID }
    }

    var installedTools: [any Tool] {
        receipts.map { MarketplaceTool(receipt: $0, iconFileURL: installedIconURLs[$0.toolID]) }
    }

    // MARK: Aggregation

    var entries: [MarketplaceEntry] {
        var claimed = Set<String>()
        var result: [MarketplaceEntry] = []
        let receiptsByID = Dictionary(uniqueKeysWithValues: receipts.map { ($0.toolID, $0) })

        for source in sources {
            guard let catalog = catalogs[source.id] else { continue }
            for manifest in catalog.tools {
                guard claimed.insert(manifest.id).inserted else { continue }
                let receipt = receiptsByID[manifest.id]
                result.append(MarketplaceEntry(
                    id: manifest.id,
                    manifest: manifest,
                    receipt: receipt,
                    sourceURL: source.url,
                    sourceName: catalog.source.name,
                    status: status(manifest: manifest, receipt: receipt),
                    sourceAvailable: true
                ))
            }
        }

        let orphaned = receipts
            .filter { !claimed.contains($0.toolID) }
            .sorted { $0.name < $1.name }
        for receipt in orphaned {
            result.append(MarketplaceEntry(
                id: receipt.toolID,
                manifest: nil,
                receipt: receipt,
                sourceURL: nil,
                sourceName: receipt.sourceID,
                status: .installed,
                sourceAvailable: sourceAvailable(for: receipt)
            ))
        }
        return result
    }

    private func status(manifest: MarketplaceToolManifest, receipt: MarketplaceReceipt?) -> MarketplaceEntry.Status {
        if let receipt {
            return receipt.updateAvailable(in: manifest) && manifest.isCompatible(with: hostEnvironment)
                ? .updateAvailable
                : .installed
        }
        return manifest.isCompatible(with: hostEnvironment) ? .available : .incompatible
    }

    // MARK: Icons

    func cachedIconURL(for toolID: String, source: URL) async -> URL? {
        await store.cachedIconURL(toolID: toolID, source: source)
    }

    /// The icon the catalog names now. When it cannot load, the last saved one stays.
    func fetchIconIfNeeded(for manifest: MarketplaceToolManifest, source: URL) async -> URL? {
        var url = await store.cachedIconURL(toolID: manifest.id, source: source, iconURL: manifest.iconURL)
        if url == nil, let data = try? await fetch(manifest.iconURL, nil).data {
            url = try? await store.saveIcon(data, toolID: manifest.id, source: source, iconURL: manifest.iconURL)
        }
        guard let url else { return await store.cachedIconURL(toolID: manifest.id, source: source) }
        // The same tool ID from another source is another tool.
        if receipts.contains(where: { $0.toolID == manifest.id && $0.sourceURL == source }) { installedIconURLs[manifest.id] = url }
        return url
    }

    // MARK: Helpers

    private func decodeCatalog(_ data: Data) throws -> MarketplaceCatalog {
        guard data.count <= Self.maxCatalogBytes else { throw MarketplaceSourceError.catalogTooLarge }
        return try MarketplaceCatalog.decode(data, reservedToolIDs: reservedToolIDs)
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case let MarketplaceCatalogError.invalidValue(field):
            return "Invalid catalog value: \(field)"
        case let MarketplaceCatalogError.unsupportedFormatVersion(version):
            return "Unsupported catalog format version \(version)"
        case let MarketplaceCatalogError.duplicateToolID(id):
            return "Duplicate tool ID: \(id)"
        case let MarketplaceCatalogError.reservedToolID(id):
            return "Tool ID conflicts with a built-in tool: \(id)"
        case MarketplaceCatalogError.malformedJSON:
            return "Catalog is not valid JSON for this format"
        case let MarketplaceSourceError.httpStatus(code):
            return "Server returned HTTP \(code)"
        case MarketplaceSourceError.catalogTooLarge:
            return "Catalog exceeds the size limit"
        default:
            return (error as NSError).localizedDescription
        }
    }
}
