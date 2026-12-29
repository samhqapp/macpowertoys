import AppKit
import Security
import SwiftUI

/// A separate app on this Mac, shown as a tool in MacPowerToys. All its texts come from the app itself.
struct SeparateAppTool: Tool {
    let id: String
    let app: URL
    let bundleID: String
    let iconFileURL: URL?
    var page: SeparateAppPage?

    var name: String { page?.name ?? app.deletingPathExtension().lastPathComponent }
    var description: String { page?.summary ?? "Open it once to see its settings here." }
    var icon: String { page?.symbol ?? "shippingbox" }
    var logoAsset: String { "" }
    var category: ToolCategory { page.flatMap { ToolCategory(rawValue: $0.category) } ?? .system }
    var manual: [ToolManualSection] { [] }
    var glyph: Image? { page?.glyph.flatMap(NSImage.init(data:)).map { Image(nsImage: $0) } }
}

/// Finds the separate apps on this Mac and passes their settings on, see `SeparateAppPage`.
@Observable
@MainActor
final class SeparateApps {
    static let shared = SeparateApps()
    private(set) var tools: [SeparateAppTool] = []
    /// Changes the app has not confirmed yet, by tool and row.
    private(set) var changes: [String: [String: SeparateAppPage.Change]] = [:]
    /// The part of a tool's page a link asked for. The page scrolls there and clears it.
    var requestedSection: Section?
    struct Section: Equatable { let tool, id: String }
    /// Bundle IDs of the separate apps that run now.
    private var running: Set<String> = []
    /// Tools that are starting or quitting after a click on their switch.
    private(set) var switching: Set<String> = []
    @ObservationIgnored private var watchers: [String: DefaultsWatcher] = [:]
    @ObservationIgnored private var activation: NSObjectProtocol?

    private static var isOff: Bool { Companion.isActive || DemoMode.isActive || AppRuntime.isRunningTests }

    func start() {
        guard !Self.isOff, activation == nil else { return }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await Self.shared.scan() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Self.shared.readRunning() }
            }
        }
        readRunning()
        Task { await scan() }
    }

    func tool(_ id: String) -> SeparateAppTool? { tools.first { $0.id == id } }

    /// The main window page for a link. "tool/portman/ports" opens Portman's page at its Ports part.
    func page(for link: String) -> String {
        let parts = link.split(separator: "/").map(String.init)
        guard !Self.isOff, parts.count > 1, parts[0] == "tool" else { return link }
        // The app that sent the link may have been installed a moment ago.
        if ToolRegistry.tool(for: parts[1]) == nil { show(Self.find(in: Self.folders)) }
        guard parts.count == 3, tool(parts[1]) != nil else { return link }
        requestedSection = Section(tool: parts[1], id: parts[2])
        return "tool/" + parts[1]
    }

    private func scan() async {
        let folders = Self.folders
        show(await Task.detached(priority: .utility) { Self.find(in: folders) }.value)
    }

    private func show(_ found: [SeparateAppTool]) {
        // A tool that is part of this build stays its own.
        let builtIn = Set(ToolRegistry.builtInTools.map(\.id))
        let next = found.filter { !builtIn.contains($0.id) }
        watchers = Dictionary(uniqueKeysWithValues: next.compactMap { tool in
            (watchers[tool.id] ?? UserDefaults(suiteName: tool.bundleID).map { defaults in
                DefaultsWatcher(defaults, key: SeparateAppPage.key) { Self.shared.readPage(of: tool.id) }
            }).map { (tool.id, $0) }
        })
        update(next.map { tool in
            var tool = tool
            tool.page = watchers[tool.id].flatMap { SeparateAppPage.read($0.defaults) }
            return tool
        })
    }

    private func readPage(of id: String) {
        guard let index = tools.firstIndex(where: { $0.id == id }), let page = watchers[id].flatMap({ SeparateAppPage.read($0.defaults) }) else { return }
        changes[id] = changes[id]?.filter { $0.value.stamp > page.applied }
        var next = tools
        next[index].page = page
        update(next)
    }

    private func update(_ next: [SeparateAppTool]) {
        let listed = { (tools: [SeparateAppTool]) in tools.map { [$0.id, $0.name, $0.description, $0.category.rawValue, $0.app.path, $0.iconFileURL?.path ?? ""] } }
        let isNew = listed(next) != listed(tools)
        if isNew || next.map(\.page) != tools.map(\.page) { tools = next }
        // The sidebar and All tools read the list again.
        if isNew { NotificationCenter.default.post(name: .marketplaceReceiptsChanged, object: nil) }
    }

    /// Saves the change for the app, and starts the app in the background when it does not run.
    func send(_ value: String, row: String, tool id: String) {
        guard let tool = tool(id), let defaults = watchers[id]?.defaults else { return }
        let change = SeparateAppPage.Change(value: value, stamp: Date().timeIntervalSinceReferenceDate)
        changes[id, default: [:]][row] = change
        let saved = SeparateAppPage.changes(defaults).merging(changes[id] ?? [:]) { _, new in new }
        let waiting = saved.filter { $0.value.stamp > tool.page?.applied ?? 0 }
        guard let data = try? JSONEncoder().encode(waiting) else { return }
        defaults.set(data, forKey: SeparateAppPage.changesKey)
        readRunning()
        if !isRunning(tool) { start(tool) }
    }

    func isRunning(_ tool: SeparateAppTool) -> Bool { running.contains(tool.bundleID) }

    /// On starts the app. Off quits it and takes it out of Login Items; On puts it back there.
    func setRunning(_ on: Bool, _ tool: SeparateAppTool, marketplace: MarketplaceManager? = nil) async throws {
        guard switching.insert(tool.id).inserted else { return }
        defer { switching.remove(tool.id) }
        let defaults = UserDefaults.standard, key = "separate.\(tool.id).loginWhenOn"
        if on {
            if defaults.bool(forKey: key) { send("true", row: SeparateAppPage.loginID, tool: tool.id) }
            defaults.removeObject(forKey: key)
            if !isRunning(tool) { start(tool) }
        } else {
            if self.tool(tool.id)?.page?.opensAtLogin == true {
                defaults.set(true, forKey: key)
                send("false", row: SeparateAppPage.loginID, tool: tool.id)
                for _ in 0..<30 where changes[tool.id]?.isEmpty == false { try? await Task.sleep(for: .milliseconds(100)) }
            }
            try await (marketplace ?? .shared).shutDown(tool.app, bundleID: tool.bundleID)
        }
        readRunning()
    }

    private func readRunning() {
        let next = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
            .filter { $0.hasPrefix("com.surajmandal.macpowertoys.") }
        if next != running { running = next }
    }

    /// Quits the app and moves it to the Trash. An app from Marketplace leaves through Marketplace, so its receipt goes too.
    func uninstall(_ tool: SeparateAppTool) async throws {
        let marketplace = MarketplaceManager.shared
        if let receipt = marketplace.receipts.first(where: { $0.toolID == tool.id }), !tool.app.path.hasPrefix("/Applications/") {
            try await marketplace.uninstall(receipt)
        } else {
            try await marketplace.shutDown(tool.app, bundleID: tool.bundleID)
            try FileManager.default.trashItem(at: tool.app, resultingItemURL: nil)
        }
        LogManager.shared.info("Uninstalled \(tool.name)", source: "SeparateApps")
        await scan()
    }

    /// Starts the app in the background, so it saves its page and applies changes.
    func start(_ tool: SeparateAppTool) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: tool.app, configuration: configuration) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in ToolActionRouter.shared.launchFailure = ToolLaunchFailure(toolID: tool.id, message: message) }
        }
    }

    /// Opens the app's own window and brings it to the front. A menu panel that is open closes first, like a native menu.
    func openWindow(of tool: SeparateAppTool) {
        guard let link = Self.windowLink(id: tool.id, bundleID: tool.bundleID) else { return }
        DiagnosticsMenuPanels.shared.closeMenuPanels()
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: tool.bundleID)
        NSWorkspace.shared.open([link], withApplicationAt: tool.app, configuration: .init()) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in ToolActionRouter.shared.launchFailure = ToolLaunchFailure(toolID: tool.id, message: message) }
        }
    }

    /// Only `SeparateAppPage.windowPage` opens the window of the app itself. Its other links open its page in MacPowerToys.
    nonisolated static func windowLink(id: String, bundleID: String) -> URL? {
        URL(string: "\(bundleID.replacingOccurrences(of: "com.surajmandal.", with: ""))://open/\(id)/\(SeparateAppPage.windowPage)")
    }

    /// A button may open a window of the app, so the app may come to the front.
    func press(_ row: String, tool: SeparateAppTool) {
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: tool.bundleID)
        send("", row: row, tool: tool.id)
    }

    // MARK: Finding them

    /// Applications, and one folder per app that Marketplace installed.
    private static var folders: [URL] {
        let installed = MarketplaceManager.shared.store.root.appendingPathComponent("Installed", isDirectory: true)
        let byTool = (try? FileManager.default.contentsOfDirectory(at: installed, includingPropertiesForKeys: nil)) ?? []
        return [URL(fileURLWithPath: "/Applications", isDirectory: true)] + byTool
    }

    nonisolated static func find(in folders: [URL], isTrusted: (URL) -> Bool = isSignedBySamhq) -> [SeparateAppTool] {
        var seen: Set<String> = []
        return folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" }.sorted { $0.path < $1.path }
            .compactMap { app in
                // Read from disk: `Bundle` keeps the Info.plist from before an update.
                guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                      let bundleID = info["CFBundleIdentifier"] as? String, bundleID.hasPrefix("com.surajmandal.macpowertoys."),
                      let id = info["MPTCompanionTool"] as? String, !id.isEmpty, !seen.contains(id), isTrusted(app) else { return nil }
                seen.insert(id)
                return SeparateAppTool(id: id, app: app, bundleID: bundleID, iconFileURL: icon(of: app, info: info, id: id))
            }
    }

    nonisolated static func isSignedBySamhq(_ app: URL) -> Bool {
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"GF57JXJF5A\""
        var code: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
    }

    /// The app's icon without the margin that macOS icons have, because every tool icon here fills its tile. Kept as a
    /// file for this version of the app.
    nonisolated private static func icon(of app: URL, info: NSDictionary, id: String) -> URL? {
        guard let name = info["CFBundleIconFile"] as? String else { return nil }
        let source = app.appendingPathComponent("Contents/Resources/" + (name as NSString).deletingPathExtension + ".icns")
        guard let changed = (try? FileManager.default.attributesOfItem(atPath: source.path))?[.modificationDate] as? Date,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("com.surajmandal.macpowertoys/SeparateApps", isDirectory: true)
        let file = folder.appendingPathComponent("\(id)-\(Int(changed.timeIntervalSince1970)).png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let side = 256
        guard let image = NSImage(contentsOf: source), let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        // The tile takes 824 of the 1024 points of a macOS icon.
        let margin = Double(side) * 100 / 824
        image.draw(in: NSRect(x: -margin, y: -margin, width: Double(side) + 2 * margin, height: Double(side) + 2 * margin))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix(id + "-") && old != file { try? FileManager.default.removeItem(at: old) }
        return (try? data.write(to: file, options: .atomic)) == nil ? nil : file
    }
}
