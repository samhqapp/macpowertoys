import AppKit
import Foundation

/// One app on this Mac that Marketplace manages.
nonisolated struct InstalledApp: Codable, Equatable, Identifiable, Sendable {
    /// The tool ID.
    let id: String
    let name: String
    var summary = ""
    var version = ""
    let app: URL
    let bundleID: String
    var icon: URL?
    /// Such as "$9.99/yr". Nil when nobody has set one.
    var price: String?
    /// The ID of the app that holds this one. It comes and goes with that app.
    var partOf: String?
    /// The ID of the app that this one needs. It is sold and removed on its own.
    var addOnTo: String?
    var bytes: Int64?

    /// Event Viewer is only its window and quits without one, so the list opens it instead of turning it on.
    var isOnlyWindow: Bool { id == "logs" }
}

/// A list of apps for this Mac only: a JSON file in the Marketplace data folder, never a web address. It can name apps that
/// no catalog lists, their prices, and which app each one belongs to. The app itself ships none.
nonisolated struct PrivateListing: Decodable, Equatable, Sendable {
    struct App: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let summary: String
        /// Nil for an app that does not exist as an app yet.
        var bundleID: String?
        var price: MarketplacePrice?
        var partOf: String?
        var addOnTo: String?
    }

    static let folder = "Private"
    let formatVersion: Int
    let name: String
    let apps: [App]
    /// The path of its file. Two lists can have the same name.
    var file = ""
    private enum CodingKeys: CodingKey { case formatVersion, name, apps }

    static func load(from root: URL) -> [Self] {
        let folder = root.appendingPathComponent(folder, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }.compactMap { file in
            guard let data = try? Data(contentsOf: file), var list = try? JSONDecoder().decode(Self.self, from: data), list.formatVersion == 1,
                  list.apps.allSatisfy({ MarketplaceCatalog.isIdentifier($0.id) && $0.bundleID.map(MarketplaceCatalog.isBundleID) ?? true && $0.price?.isValid ?? true })
            else {
                Task { @MainActor in LogManager.shared.warning("Could not read the private list \(file.lastPathComponent)", source: "Marketplace") }
                return nil
            }
            list.file = file.path
            return list
        }
    }
}

/// One row of the Marketplace list: an app on this Mac, or one that a private list names and that is not here.
nonisolated enum MarketplaceItem: Equatable, Identifiable, Sendable {
    case installed(InstalledApp)
    case missing(PrivateListing.App)

    var id: String { switch self { case .installed(let app): app.id; case .missing(let app): app.id } }
    var name: String { switch self { case .installed(let app): app.name; case .missing(let app): app.name } }
    var partOf: String? { switch self { case .installed(let app): app.partOf; case .missing(let app): app.partOf } }
    var addOnTo: String? { switch self { case .installed(let app): app.addOnTo; case .missing(let app): app.addOnTo } }
    var installed: InstalledApp? { if case .installed(let app) = self { app } else { nil } }
}

/// An app with everything that belongs to it: its parts, then its add-ons.
nonisolated struct MarketplaceTree: Equatable, Identifiable, Sendable {
    let top: MarketplaceItem
    var children: [MarketplaceItem] = []

    var id: String { top.id }
    var items: [MarketplaceItem] { [top] + children }
    /// The whole tree stays under Installed while any app of it is on this Mac.
    var isInstalled: Bool { items.contains { $0.installed != nil } }

    /// Every app once, by name. An app that is missing keeps its place in its tree.
    static func all(_ apps: [InstalledApp], lists: [PrivateListing]) -> [Self] {
        var seen = Set(apps.map(\.id))
        let missing = lists.flatMap(\.apps).filter { seen.insert($0.id).inserted }
        let items = apps.map(MarketplaceItem.installed) + missing.map(MarketplaceItem.missing)
        let bases = Dictionary(items.map { ($0.id, $0.partOf ?? $0.addOnTo) }, uniquingKeysWith: { first, _ in first })
        // One level only: an add-on of an add-on, or of an app that nobody lists, stands on its own.
        func isTop(_ item: MarketplaceItem) -> Bool {
            guard let base = item.partOf ?? item.addOnTo, let above = bases[base] else { return true }
            return above.map { bases[$0] != nil } ?? false
        }
        let order = Dictionary(lists.flatMap(\.apps).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tops = items.filter { isTop($0) && ($0.installed != nil || $0.partOf == nil) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let others = items.filter { !isTop($0) }.sorted { order[$0.id, default: .max] < order[$1.id, default: .max] }
        return tops.map { top in
            Self(top: top, children: others.filter { $0.partOf == top.id } + others.filter { $0.partOf == nil && $0.addOnTo == top.id })
        }
    }
}

/// Every app that Marketplace manages on this Mac, wherever it came from: a separate app in Applications, an app that
/// Marketplace installed, or one from a private list.
@Observable
@MainActor
final class MarketplaceInventory {
    static let shared = MarketplaceInventory()
    private(set) var apps: [InstalledApp] = []
    private(set) var hostBytes: Int64?
    private(set) var privateLists: [PrivateListing] = []
    /// Bundle IDs of everything that runs now.
    private(set) var running: Set<String> = []

    var hostVersion: String {
        #if MPT_DEMO
        if let demo = DemoMarketplace.seed { return demo.hostVersion }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// What MacPowerToys itself costs: every Pro tool together.
    var hostPrice: String {
        #if MPT_DEMO
        if let demo = DemoMarketplace.seed { return demo.hostPrice }
        #endif
        return ProPackage.proPrice ?? "Free"
    }

    /// The price of a tool inside MacPowerToys.
    func price(ofTool id: String) -> String {
        #if MPT_DEMO
        if let demo = DemoMarketplace.seed { return demo.toolPrices[id] ?? "Free" }
        #endif
        return ProPackage.sells(id) ? ProPackage.price(id) ?? "In Pro" : "Free"
    }

    /// Finds the apps. Sizes from before stay until `refresh` has added them up again.
    func load() async {
        #if MPT_DEMO
        if let demo = DemoMarketplace.seed {
            let lists = demo.lists.enumerated().map { index, list in
                var list = list
                list.file = "\(index)"
                return list
            }
            (apps, hostBytes, privateLists, running) = (demo.apps, demo.hostBytes, lists, Set(demo.running))
            return
        }
        #endif
        readRunning()
        let manager = MarketplaceManager.shared
        let root = manager.store.root, tools = SeparateApps.shared.tools, receipts = manager.receipts
        let known = Self.known(tools: tools, receipts: receipts, entries: manager.entries, root: root)
        let old = Dictionary(apps.map { ($0.app, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        let (lists, found) = await Task.detached(priority: .userInitiated) {
            let lists = PrivateListing.load(from: root)
            return (lists, Self.merge(known, lists: lists, folders: AppBundles.applicationFolders))
        }.value
        privateLists = lists
        apps = found.map { app in
            var app = app
            app.bytes = old[app.app] ?? nil
            return app
        }
    }

    /// Finds the apps, then adds up their sizes, which takes a moment for a big app.
    func refresh() async {
        await load()
        #if MPT_DEMO
        if DemoMarketplace.seed != nil { return }
        #endif
        let found = apps.map(\.app), host = Bundle.main.bundleURL
        let (sizes, hostSize) = await Task.detached(priority: .utility) { (found.map(Self.size), Self.size(of: host)) }.value
        hostBytes = hostSize
        guard apps.map(\.app) == found else { return }
        for index in apps.indices { apps[index].bytes = sizes[index] }
    }

    func readRunning() {
        #if MPT_DEMO
        if DemoMarketplace.seed != nil { return }
        #endif
        let next = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
        if next != running { running = next }
    }

    func isRunning(_ app: InstalledApp) -> Bool { running.contains(app.bundleID) }

    /// The separate apps and the Marketplace installs. An app says its own price first; a catalog can only add one.
    static func known(tools: [SeparateAppTool], receipts: [MarketplaceReceipt], entries: [MarketplaceEntry], root: URL) -> [InstalledApp] {
        let catalogPrices = Dictionary(entries.compactMap { entry in entry.manifest?.price.map { (entry.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let separate = tools.map { tool in
            InstalledApp(id: tool.id, name: tool.name, summary: tool.description, version: version(of: tool.app), app: tool.app, bundleID: tool.bundleID,
                         icon: tool.iconFileURL, price: tool.page?.price ?? catalogPrices[tool.id]?.text)
        }
        let others = receipts.filter { receipt in !tools.contains { $0.id == receipt.toolID } }.map { receipt in
            let app = root.appendingPathComponent("Installed/\(receipt.toolID)/\(MarketplaceInstaller.appBundleName)", isDirectory: true)
            return InstalledApp(id: receipt.toolID, name: receipt.name, summary: receipt.summary, version: receipt.version, app: app,
                                bundleID: receipt.bundleID, icon: SeparateApps.icon(of: app, id: receipt.toolID),
                                price: (catalogPrices[receipt.toolID] ?? receipt.price)?.text)
        }
        return separate + others
    }

    var trees: [MarketplaceTree] { MarketplaceTree.all(apps, lists: privateLists) }

    /// The name of an app that is installed or listed.
    func name(of id: String) -> String {
        apps.first { $0.id == id }?.name ?? privateLists.flatMap(\.apps).first { $0.id == id }?.name ?? id
    }

    func addOns(of app: InstalledApp) -> [InstalledApp] { apps.filter { $0.addOnTo == app.id } }

    /// Adds the apps of the private lists that are on this Mac. A price in a list wins over the one an app says.
    nonisolated static func merge(_ known: [InstalledApp], lists: [PrivateListing], folders: [URL]) -> [InstalledApp] {
        var apps = known
        let listed = lists.flatMap(\.apps)
        let bundles = listed.isEmpty ? [:] : AppBundles.ids(in: folders)
        for item in listed {
            if let index = apps.firstIndex(where: { $0.id == item.id }) {
                apps[index].price = item.price?.text ?? apps[index].price
                apps[index].addOnTo = item.addOnTo
                continue
            }
            guard let bundleID = item.bundleID else { continue }
            let holder = item.partOf.flatMap { id in apps.first { $0.id == id } }
            guard item.partOf == nil || holder != nil,
                  let app = holder.map({ AppBundles.nested(in: $0.app).first { $0.id == bundleID }?.url }) ?? bundles[bundleID] else { continue }
            apps.append(InstalledApp(id: item.id, name: item.name, summary: item.summary, version: version(of: app), app: app, bundleID: bundleID,
                                     icon: SeparateApps.icon(of: app, id: item.id), price: item.price?.text, partOf: item.partOf, addOnTo: item.addOnTo))
        }
        return apps
    }

    nonisolated private static func version(of app: URL) -> String { AppBundles.info(app)?["CFBundleShortVersionString"] as? String ?? "" }

    /// What the file takes on the disk.
    nonisolated static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey]
        func bytes(_ url: URL) -> Int64 {
            guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory != true else { return 0 }
            return Int64(values.totalFileAllocatedSize ?? 0)
        }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return bytes(url) }
        return files.reduce(bytes(url)) { $0 + (($1 as? URL).map(bytes) ?? 0) }
    }
}

/// Reads app bundles from disk: `Bundle` keeps the Info.plist from before an update.
nonisolated enum AppBundles {
    static func info(_ app: URL) -> NSDictionary? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) }
    static func id(_ app: URL) -> String? { info(app)?["CFBundleIdentifier"] as? String }

    /// Where people keep apps: for every user, then only for this one.
    static let applicationFolders = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]

    /// The apps straight inside these folders.
    static func all(in folders: [URL]) -> [URL] {
        folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" }.sorted { $0.path < $1.path }
    }

    static func ids(in folders: [URL]) -> [String: URL] {
        Dictionary(all(in: folders).compactMap { app in id(app).map { ($0, app) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The helper apps inside an app, at any depth.
    static func nested(in app: URL) -> [(id: String, url: URL)] {
        let files = FileManager.default.enumerator(at: app.appendingPathComponent("Contents"), includingPropertiesForKeys: nil)
        return (files?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "app" }.compactMap { url in id(url).map { ($0, url) } }
    }
}
