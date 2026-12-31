import AppKit
import Foundation

/// Everything that leaves this Mac with one app, and what stays. The user sees it before anything happens.
nonisolated struct AppRemovalPlan: Equatable, Sendable {
    /// The root helper in /Library that some separate apps share.
    enum Helper: Equatable, Sendable {
        case none, usedBy(String), goes
        /// An older helper that cannot delete itself.
        case needsAdministrator
    }

    let app: InstalledApp
    /// The app and its helper apps, whose settings and caches go too.
    var bundleIDs: [String]
    var appBytes: Int64 = 0
    /// Settings, saved data, caches and logs in the user's Library.
    var data: [URL] = []
    var dataBytes: Int64 = 0
    /// The app's own files in ~/Library/LaunchAgents, by label.
    var jobs: [String: URL] = [:]
    /// Jobs of the user that start a program inside the app. Their files stay, but they cannot run without it.
    var brokenJobs: [String] = []
    var systemExtensions: [String] = []
    var helper = Helper.none

    static let userLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)

    /// An app that installs and calls the root helper names it in its Info.plist, as macOS demands.
    private static func usesHelper(_ app: InstalledApp) -> Bool { usesHelper(app.app) }
    private static func usesHelper(_ app: URL) -> Bool {
        (AppBundles.info(app)?["SMPrivilegedExecutables"] as? [String: Any])?[SeparateAppLeftovers.helper] != nil
    }

    /// Reads the disk, so it must not run on the main thread. `store` is the Marketplace folder of MacPowerToys.
    static func make(for app: InstalledApp, others: [InstalledApp], library: URL = userLibrary, store: URL? = nil,
                     folders: [URL] = AppBundles.applicationFolders, hostID: String = AppIdentity.bundleIdentifier,
                     helperVersion: Int? = SeparateAppLeftovers.helperVersion(),
                     isTrusted: (URL) -> Bool = SeparateApps.isSignedBySamhq) -> Self {
        let others = others.filter { $0.id != app.id && $0.partOf != app.id }
        let kept = Set([hostID] + others.map(\.bundleID))
        // Only our own signature makes an app's word count for files that do not carry its name. What another app names too stays.
        let shared = others.flatMap { RemovalDeclaration(info: AppBundles.info($0.app)).names }
        let own = RemovalDeclaration(info: isTrusted(app.app) ? AppBundles.info(app.app) : nil, taken: kept.union(shared))
        // Another helper, such as Sparkle's, shares its data with other apps. MacPowerToys keeps its own.
        let helpers = AppBundles.nested(in: app.app).map(\.id).filter { $0.hasPrefix(app.bundleID + ".") || own.helperBundleIDs.contains($0) }
        var plan = Self(app: app, bundleIDs: ([app.bundleID] + Set(helpers).sorted()).filter { !kept.contains($0) }.reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        })
        plan.appBytes = MarketplaceInventory.size(of: app.app)
        // An app that Marketplace installed keeps a data folder beside it, also after someone moved it to Applications.
        // The receipt there says whose folder it is.
        let installed = store.map { store -> [URL] in
            let folder = store.appendingPathComponent("Installed/\(app.id)", isDirectory: true)
            let receipt = (try? Data(contentsOf: folder.appendingPathComponent("receipt.json"))).flatMap { try? MarketplaceReceipt.decode($0) }
            return receipt.map { $0.bundleID == app.bundleID } ?? true ? [folder.appendingPathComponent("Data", isDirectory: true)] : []
        } ?? []
        plan.data = RemovalFiles.existing(data(of: plan.bundleIDs, app: app, library: library) + own.folders(in: library) + installed)
        plan.dataBytes = plan.data.reduce(0) { $0 + MarketplaceInventory.size(of: $1) }
        for (label, file, programs) in launchAgents(in: library) {
            if plan.bundleIDs.contains(where: { label == $0 || label.hasPrefix($0 + ".") }) { plan.jobs[label] = file }
            else if programs.contains(where: { $0.hasPrefix(app.app.path + "/") }) { plan.brokenJobs.append(label) }
        }
        plan.brokenJobs.sort()
        let extensions = app.app.appendingPathComponent("Contents/Library/SystemExtensions")
        plan.systemExtensions = ((try? FileManager.default.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "systemextension" }.compactMap(AppBundles.id).sorted()
        if let helperVersion, usesHelper(app) {
            let user = others.first(where: usesHelper)?.name ?? AppBundles.all(in: folders).first {
                $0.resolvingSymlinksInPath().path != app.app.resolvingSymlinksInPath().path && usesHelper($0)
            }?.deletingPathExtension().lastPathComponent
            plan.helper = user.map { .usedBy($0) }
                ?? (helperVersion >= SeparateAppLeftovers.selfRemovalVersion ? .goes : .needsAdministrator)
        }
        return plan
    }

    // shortcut: the container of a sandboxed app stays, because macOS asks before another app may even look there; name it
    // in the sheet when a catalog lists the first sandboxed app.
    private static func data(of bundleIDs: [String], app: InstalledApp, library: URL) -> [URL] {
        var paths = bundleIDs.flatMap { id in
            ["Preferences/\(id).plist", "Application Support/\(id)", "Caches/\(id)", "Logs/\(id)", "HTTPStorages/\(id)",
             "HTTPStorages/\(id).binarycookies", "WebKit/\(id)", "Saved Application State/\(id).savedState"]
        }
        if app.bundleID.hasPrefix("com.surajmandal.macpowertoys.") { paths.append("Application Support/MacPowerToys-\(app.id)") }
        return paths.map { library.appendingPathComponent($0) }
    }

    private static func launchAgents(in library: URL) -> [(label: String, file: URL, programs: [String])] {
        let folder = library.appendingPathComponent("LaunchAgents", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { file in
            guard file.pathExtension == "plist", let job = NSDictionary(contentsOf: file), let label = job["Label"] as? String else { return nil }
            return (label, file, (job["ProgramArguments"] as? [String] ?? []) + [job["Program"] as? String].compactMap { $0 })
        }
    }
}

/// Carries out a plan. Files go to the Trash, so a mistake can be taken back.
@MainActor
enum AppRemover {
    struct Steps {
        var stop: @MainActor (AppRemovalPlan) async throws -> Void = AppRemover.stop
        var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        var endJob: @MainActor (String) async -> Void = { _ = try? await MarketplaceInstaller.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\($0)"]) }
        /// macOS keeps settings in memory and would write the deleted file again.
        var forget: @MainActor (AppRemovalPlan) -> Void = { plan in
            plan.bundleIDs.forEach(UserDefaults.standard.removePersistentDomain)
            UserDefaults.standard.removeObject(forKey: SeparateApps.loginKey(plan.app.id))
        }
        var removeHelper: @Sendable () async -> String = SeparateAppLeftovers.removeHelper
        var activeExtensions: @MainActor () async -> String = { (try? await MarketplaceInstaller.run("/usr/bin/systemextensionsctl", ["list"])) ?? "" }
    }

    /// Removes the app first and its data after it, so a removal that fails leaves a working app. Returns what is still on
    /// this Mac and why.
    static func remove(_ plan: AppRemovalPlan, manager: MarketplaceManager? = nil, steps: Steps? = nil) async throws -> [String] {
        if DemoMode.blocks("marketplace.remove") { throw CocoaError(.featureUnsupported) }
        let manager = manager ?? .shared, steps = steps ?? Steps()
        guard plan.app.partOf == nil, plan.app.bundleID != AppIdentity.bundleIdentifier else { throw CocoaError(.featureUnsupported) }
        try await steps.stop(plan)
        try steps.trash(plan.app.app)
        var left: [String] = []
        func trash(_ url: URL) {
            // The app or an earlier step may have taken it already.
            guard RemovalFiles.identity(url) != nil else { return }
            do { try steps.trash(url) } catch { left.append("\(url.path): \(error.localizedDescription)") }
        }
        // An app that Marketplace installed also has a receipt and a data folder there, wherever the app is now.
        if let receipt = manager.receipts.first(where: { $0.toolID == plan.app.id && $0.bundleID == plan.app.bundleID }) {
            do { try await manager.uninstall(receipt) } catch {
                left.append("\(manager.store.installedDirectory(toolID: receipt.toolID).path): \(MarketplaceSettingsView.describe(error))")
            }
        }
        for (label, file) in plan.jobs.sorted(by: { $0.key < $1.key }) {
            await steps.endJob(label)
            trash(file)
        }
        plan.data.forEach(trash)
        steps.forget(plan)
        if plan.helper == .goes {
            let reason = await steps.removeHelper()
            if !reason.isEmpty { left.append("\(SeparateAppLeftovers.helperPath): \(reason)") }
        }
        if !plan.systemExtensions.isEmpty {
            let active = await steps.activeExtensions().split(separator: "\n").filter { $0.contains("activated enabled") }
            left += plan.systemExtensions.filter { id in active.contains { $0.contains(id) } }
                .map { "System extension \($0): macOS still has it on. Restart the Mac, then check again." }
        }
        LogManager.shared.info("Removed \(plan.app.name)" + (left.isEmpty ? "" : ". Still here: " + left.joined(separator: "; ")), source: "Marketplace")
        return left
    }

    /// Takes the app out of Login Items, which only the app itself can do, and quits it with its helper apps.
    private static func stop(_ plan: AppRemovalPlan) async throws {
        if let tool = SeparateApps.shared.tool(plan.app.id) { try await SeparateApps.shared.setRunning(false, tool) }
        else { try await MarketplaceManager.shared.shutDown(plan.app.app, bundleID: plan.app.bundleID) }
    }
}
