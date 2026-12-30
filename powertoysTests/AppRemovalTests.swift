import XCTest
@testable import powertoys

/// Every file here lives in a temporary folder. No test reaches the real Library, Applications, helper or Trash.
@MainActor
final class AppRemovalTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    private var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    private static let host = "com.surajmandal.macpowertoys", workshop = host + ".workshop"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("app-removal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    // MARK: Fixtures

    @discardableResult
    private func file(_ path: String, bytes: Int = 10) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    private func plist(_ path: String, _ values: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: file(path))
    }

    private func bundle(_ path: String, id: String, usesHelper: Bool = false, _ more: [String: Any] = [:]) throws -> URL {
        try plist(path + "/Contents/Info.plist", ["CFBundleIdentifier": id, "CFBundleShortVersionString": "2.2.0",
                                                  "SMPrivilegedExecutables": usesHelper ? [SeparateAppLeftovers.helper: "requirement"] : [:]]
            .merging(more) { $1 })
        return root.appendingPathComponent(path, isDirectory: true)
    }

    private func workshopApp() throws -> InstalledApp {
        // `removal_folders_props` holds which names are refused.
        let app = try bundle("Applications/Workshop.app", id: Self.workshop, usesHelper: true, [
            "MPTSupportFolders": ["WorkshopBench", "workshopbench", "MacPowerToys/history.json", "MacPowerToys", "../Preferences", ""],
            "MPTHostFolders": ["Workshop"], "MPTHelperBundleIDs": [Self.host + ".saw"],
        ])
        _ = try bundle("Applications/Workshop.app/Contents/Helpers/Bench.app", id: Self.workshop + ".bench")
        _ = try bundle("Applications/Workshop.app/Contents/Helpers/Saw.app", id: Self.host + ".saw")
        _ = try bundle("Applications/Workshop.app/Contents/Helpers/Shared.app", id: Self.host + ".shared")
        _ = try bundle("Applications/Workshop.app/Contents/Frameworks/Sparkle.framework/Updater.app", id: "org.sparkle-project.Sparkle.Updater")
        _ = try bundle("Applications/Workshop.app/Contents/Helpers/Host.app", id: Self.host)
        return InstalledApp(id: "workshop", name: "Workshop", app: app, bundleID: Self.workshop)
    }

    private func fans() throws -> InstalledApp {
        InstalledApp(id: "fan", name: "Fans", app: try bundle("Applications/Fans.app", id: Self.host + ".fan", usesHelper: true), bundleID: Self.host + ".fan")
    }

    private var store: URL { root.appendingPathComponent("Marketplace", isDirectory: true) }

    private func plan(_ app: InstalledApp, others: [InstalledApp] = [], folders: [URL] = [], helper: Int? = nil, isTrusted: Bool = true) -> AppRemovalPlan {
        .make(for: app, others: others + [app], library: library, store: store, folders: folders, hostID: Self.host, helperVersion: helper,
              isTrusted: { _ in isTrusted })
    }

    // MARK: The plan

    func testThePlanTakesEveryFileOfTheAppAndNoneOfAnother() throws {
        let app = try workshopApp()
        let mine = try [
            "Library/Preferences/\(Self.workshop).plist", "Library/Preferences/\(Self.workshop).bench.plist",
            "Library/WebKit/\(Self.workshop).bench/data", "Library/Caches/\(Self.workshop)/data", "Library/Preferences/\(Self.host).saw.plist",
            "Library/Application Support/MacPowerToys-workshop/store", "Library/Application Support/WorkshopBench/inbox.json",
            "Library/Application Support/MacPowerToys/Workshop/cover", "Marketplace/Installed/workshop/Data/work.json",
        ].map { try file($0) }
        let others = try [
            "Library/Preferences/\(Self.host).plist", "Library/Preferences/\(Self.host).fan.plist", "Library/Application Support/MacPowerToys/history.json",
            "Library/Application Support/MacPowerToys-fan/store", "Library/Preferences/org.sparkle-project.Sparkle.Updater.plist",
            "Library/Preferences/\(Self.host).workshop-test.plist", "Library/Preferences/\(Self.host).shared.plist",
            "Marketplace/Installed/fan/Data/curve.json",
        ].map { try file($0) }

        let plan = plan(app, others: [try fans()])

        XCTAssertEqual(plan.bundleIDs, [Self.workshop, Self.host + ".saw", Self.workshop + ".bench"])
        func goes(_ url: URL, _ plan: AppRemovalPlan) -> Bool { plan.data.contains { url.path == $0.path || url.path.hasPrefix($0.path + "/") } }
        for url in mine { XCTAssertTrue(goes(url, plan), url.path) }
        for url in others { XCTAssertFalse(goes(url, plan), url.path) }
        XCTAssertEqual(plan.data.filter { $0.lastPathComponent.lowercased() == "workshopbench" }.count, 1, "A folder named twice goes once")
        XCTAssertEqual(plan.dataBytes, plan.data.reduce(0) { $0 + MarketplaceInventory.size(of: $1) })
        XCTAssertGreaterThan(plan.appBytes, 0)

        // A folder that another app names too stays.
        let twin = InstalledApp(id: "twin", name: "Twin", app: try bundle("Applications/Twin.app", id: "org.example.twin", ["MPTSupportFolders": ["workshopBench"]]),
                                bundleID: "org.example.twin")
        XCTAssertFalse(goes(library.appendingPathComponent("Application Support/WorkshopBench/inbox.json"), self.plan(app, others: [twin])))

        // Without our signature, an app takes only what carries its own bundle ID.
        let stranger = self.plan(app, others: [try fans()], isTrusted: false)
        XCTAssertEqual(stranger.bundleIDs, [Self.workshop, Self.workshop + ".bench"])
        for name in ["WorkshopBench/inbox.json", "MacPowerToys/Workshop/cover"] {
            XCTAssertFalse(goes(library.appendingPathComponent("Application Support/" + name), stranger), name)
        }
    }

    func testAJobOfTheUserStaysAndIsNamed() throws {
        let app = try workshopApp()
        let program = app.app.path + "/Contents/Helpers/Bench.app/Contents/MacOS/Bench"
        try plist("Library/LaunchAgents/own.plist", ["Label": Self.workshop + ".watch", "ProgramArguments": [program]])
        try plist("Library/LaunchAgents/user.plist", ["Label": "me.backup", "ProgramArguments": [program, "--exec", "/bin/ls"]])
        try plist("Library/LaunchAgents/other.plist", ["Label": "me.other", "Program": "/bin/ls"])

        let plan = plan(app)

        XCTAssertEqual(plan.jobs.keys.sorted(), [Self.workshop + ".watch"])
        XCTAssertEqual(plan.brokenJobs, ["me.backup"])
    }

    func testTheSharedHelperGoesOnlyWithTheLastAppThatUsesIt() throws {
        let app = try workshopApp()
        XCTAssertEqual(plan(app).helper, .none)
        XCTAssertEqual(plan(app, others: [try fans()], helper: 7).helper, .usedBy("Fans"))
        XCTAssertEqual(plan(app, helper: 7).helper, .goes)
        XCTAssertEqual(plan(app, helper: 6).helper, .needsAdministrator)
        let portman = InstalledApp(id: "portman", name: "Portman", app: try bundle("Applications/Portman.app", id: Self.host + ".portman"), bundleID: Self.host + ".portman")
        XCTAssertEqual(plan(portman, helper: 7).helper, .none)

        // A part of the app goes with it, so it does not hold the helper.
        var part = InstalledApp(id: "saw", name: "Saw", app: try bundle("Applications/Workshop.app/Contents/Helpers/Saw.app", id: Self.host + ".saw", usesHelper: true),
                                bundleID: Self.host + ".saw")
        part.partOf = "workshop"
        XCTAssertEqual(plan(app, others: [part], helper: 7).helper, .goes)
        // An app that Marketplace does not list still needs it, also in the Applications folder of one user.
        let home = root.appendingPathComponent("Home/Applications", isDirectory: true)
        XCTAssertEqual(plan(app, folders: [applications, home], helper: 7).helper, .usedBy("Fans"))
        try FileManager.default.removeItem(at: applications.appendingPathComponent("Fans.app"))
        XCTAssertEqual(plan(app, folders: [applications, home], helper: 7).helper, .goes)
        _ = try bundle("Home/Applications/Tools.app", id: Self.host + ".tools", usesHelper: true)
        XCTAssertEqual(plan(app, folders: [applications, home], helper: 7).helper, .usedBy("Tools"))
    }

    // MARK: Removing

    private final class Log { var trashed: [String] = [], ended: [String] = [], forgotten: [String] = [] }

    private func steps(_ log: Log, extensions: String = "", helper: String = "", failing: String? = nil) -> AppRemover.Steps {
        var steps = AppRemover.Steps()
        steps.stop = { _ in }
        steps.trash = { url in
            if url.lastPathComponent == failing { throw CocoaError(.fileWriteNoPermission) }
            log.trashed.append(url.lastPathComponent)
            try FileManager.default.removeItem(at: url)
        }
        steps.endJob = { log.ended.append($0) }
        steps.forget = { log.forgotten += $0.bundleIDs }
        steps.removeHelper = { helper }
        steps.activeExtensions = { extensions }
        return steps
    }

    private func manager(trash: @escaping @Sendable (URL) throws -> Void = MarketplaceStore.moveToTrash) -> MarketplaceManager {
        MarketplaceManager(rootDirectory: store, reservedToolIDs: [], trash: trash)
    }

    private func recordInstall(of app: InstalledApp, in manager: MarketplaceManager) async throws {
        try await manager.recordInstall(try MarketplaceReceipt.decode(Data("""
        { "toolID": "\(app.id)", "name": "\(app.name)", "summary": "", "category": "system", "manual": [], "version": "1.0", "build": 1,
          "bundleID": "\(app.bundleID)", "teamID": "GF57JXJF5A", "sourceID": "samhq", "sourceURL": "https://example.com/catalog.json",
          "installedAt": "2026-07-01T00:00:00Z" }
        """.utf8)))
    }

    /// The receipt once failed the whole removal after the app was gone: jobs, settings and the helper stayed, and the sheet
    /// said nothing about them.
    func testAReceiptThatStaysDoesNotStopTheRest() async throws {
        let app = try workshopApp(), log = Log()
        let manager = manager(trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        try await recordInstall(of: app, in: manager)
        try file("Marketplace/Installed/workshop/Data/work.json")
        try file("Library/Preferences/\(Self.workshop).plist")
        try plist("Library/LaunchAgents/own.plist", ["Label": Self.workshop, "Program": "/bin/ls"])

        let left = try await AppRemover.remove(plan(app, helper: 7), manager: manager, steps: steps(log, helper: "No answer."))

        XCTAssertEqual(log.trashed.first, "Workshop.app")
        for name in ["Data", "own.plist", Self.workshop + ".plist"] { XCTAssertTrue(log.trashed.contains(name), name) }
        XCTAssertEqual(log.ended, [Self.workshop])
        XCTAssertFalse(log.forgotten.isEmpty)
        XCTAssertEqual(left.count, 2, "\(left)")
        for part in ["Marketplace/Installed/workshop", SeparateAppLeftovers.helperPath] { XCTAssertTrue(left.contains { $0.contains(part) }, part) }
    }

    /// The app stands in Applications here, and its receipt and data are still with Marketplace.
    func testTheReceiptAndTheDataFolderGoToTheTrashTogether() async throws {
        final class Names: @unchecked Sendable { let lock = NSLock(); var all: [String] = [] }
        let app = try workshopApp(), log = Log(), names = Names()
        let manager = manager(trash: { url in
            names.lock.withLock { names.all.append(url.lastPathComponent) }
            try FileManager.default.removeItem(at: url)
        })
        try await recordInstall(of: app, in: manager)
        try file("Marketplace/Installed/workshop/Data/work.json")
        let namesake = InstalledApp(id: app.id, name: "Other", app: try bundle("Applications/Other.app", id: "org.example.other"), bundleID: "org.example.other")
        XCTAssertEqual(plan(namesake).data, [], "The receipt says that the folder is Workshop's")

        let left = try await AppRemover.remove(plan(app), manager: manager, steps: steps(log))

        XCTAssertEqual(left, [])
        XCTAssertEqual(names.all, ["workshop"])
        XCTAssertFalse(log.trashed.contains("Data"), "It went with its folder")
        XCTAssertTrue(manager.receipts.isEmpty)
    }

    func testRemovingTakesTheAppFirstAndReportsWhatIsLeft() async throws {
        let app = try workshopApp()
        try file("Library/Preferences/\(Self.host).workshop.plist")
        try file("Library/Application Support/WorkshopBench/inbox.json")
        try plist("Library/LaunchAgents/own.plist", ["Label": Self.workshop, "Program": "/bin/ls"])
        let extensionID = Self.host + ".camera"
        _ = try bundle("Applications/Workshop.app/Contents/Library/SystemExtensions/camera.systemextension", id: extensionID)
        let plan = plan(app, helper: 7), log = Log()
        XCTAssertEqual(plan.systemExtensions, [extensionID])

        let left = try await AppRemover.remove(plan, manager: manager(), steps: steps(
            log, extensions: "*\t*\tGF57JXJF5A\t\(extensionID) (1.0/11)\tCamera\t[activated enabled]", helper: "The helper did not answer.", failing: "WorkshopBench"))

        XCTAssertEqual(log.trashed.first, "Workshop.app")
        XCTAssertEqual(log.ended, [Self.workshop])
        XCTAssertEqual(log.forgotten, plan.bundleIDs)
        XCTAssertEqual(left.count, 3, "\(left)")
        for part in ["WorkshopBench", SeparateAppLeftovers.helperPath, extensionID] { XCTAssertTrue(left.contains { $0.contains(part) }, part) }
    }

    func testAnAppThatDoesNotQuitKeepsEverything() async throws {
        let app = try workshopApp()
        try file("Library/Preferences/\(Self.host).workshop.plist")
        let log = Log()
        var steps = steps(log)
        steps.stop = { _ in throw MarketplaceInstallError.toolStillRunning }
        do {
            _ = try await AppRemover.remove(plan(app), manager: manager(), steps: steps)
            XCTFail("Expected toolStillRunning")
        } catch MarketplaceInstallError.toolStillRunning {}
        XCTAssertTrue(log.trashed.isEmpty)
        XCTAssertTrue(log.forgotten.isEmpty)
    }

    func testMacPowerToysAndAPartOfAnAppAreNeverRemoved() async throws {
        var part = try workshopApp()
        part.partOf = "other"
        let host = InstalledApp(id: "host", name: "MacPowerToys", app: part.app, bundleID: AppIdentity.bundleIdentifier)
        for app in [part, host] {
            let log = Log()
            do {
                _ = try await AppRemover.remove(AppRemovalPlan(app: app, bundleIDs: [app.bundleID]), manager: manager(), steps: steps(log))
                XCTFail("Expected a refusal for \(app.name)")
            } catch {}
            XCTAssertTrue(log.trashed.isEmpty)
        }
    }

    // MARK: Private lists and prices

    func testAPrivateListAddsOnlyWhatIsInstalled() throws {
        let folder = root.appendingPathComponent("Marketplace/Private")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        { "formatVersion": 1, "name": "Mine", "apps": [
          { "id": "garden", "name": "Garden", "summary": "Plants", "bundleID": "org.example.garden", "price": { "cents": 1250, "currency": "USD", "period": "month" } },
          { "id": "missing", "name": "Missing", "summary": "", "bundleID": "org.example.missing" },
          { "id": "bench", "name": "Bench", "summary": "", "bundleID": "\(Self.workshop).bench", "partOf": "workshop" },
          { "id": "workshop", "name": "Workshop", "summary": "", "price": { "cents": 700, "currency": "USD", "period": "month" } },
          { "id": "shed", "name": "Shed", "summary": "", "bundleID": "org.example.shed", "addOnTo": "workshop" },
          { "id": "pond", "name": "Pond", "summary": "", "bundleID": "org.example.pond", "addOnTo": "missing" },
          { "id": "idea", "name": "Idea", "summary": "", "addOnTo": "workshop" },
          { "id": "lost-part","name": "Lost part", "summary": "", "bundleID": "\(Self.workshop).bench", "partOf": "nobody" }
        ] }
        """.utf8).write(to: folder.appendingPathComponent("mine.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("broken.json"))
        for name in ["garden", "shed", "pond"] { _ = try bundle("Applications/\(name).app", id: "org.example.\(name)") }

        let lists = PrivateListing.load(from: root.appendingPathComponent("Marketplace"))
        XCTAssertEqual(lists.map(\.name), ["Mine"])
        XCTAssertEqual(lists.map { URL(filePath: $0.file).lastPathComponent }, ["mine.json"], "Two lists with one name are still two rows")
        var known = try workshopApp()
        known.price = "$1.00 yearly"
        let apps = MarketplaceInventory.merge([known], lists: lists, folders: [applications])

        let found = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        XCTAssertEqual(Set(apps.map(\.id)), ["workshop", "bench", "shed", "garden", "pond"])
        XCTAssertEqual(found["workshop"]?.price, "$7.00/mo", "The price of a list wins")
        XCTAssertEqual(found["garden"]?.price, "$12.50/mo")
        XCTAssertEqual(found["bench"]?.partOf, "workshop")
        XCTAssertEqual(found["shed"]?.addOnTo, "workshop")
        XCTAssertEqual(found["garden"]?.version, "2.2.0")

        // Parts, then add-ons, stand under their app, also the one that is not here. A part of nothing has no row.
        func shape(_ apps: [InstalledApp]) -> [String] {
            MarketplaceTree.all(apps, lists: lists).map { tree in
                (tree.isInstalled ? "" : "more: ") + tree.items.map { $0.id + ($0.installed == nil ? "?" : "") }.joined(separator: " > ")
            }
        }
        XCTAssertEqual(shape(apps), ["garden", "missing? > pond", "workshop > bench > shed > idea?"])
        XCTAssertEqual(shape(apps.filter { $0.id == "shed" }), ["more: garden?", "more: missing? > pond?", "workshop? > bench? > shed > idea?"],
                       "A tree stays while one app of it is here")
        XCTAssertEqual(shape([]), ["more: garden?", "more: missing? > pond?", "more: workshop? > bench? > shed? > idea?"])
    }

    func testAnAddOnOfAnAddOnKeepsARow() {
        func app(_ id: String, on base: String?) -> InstalledApp {
            InstalledApp(id: id, name: id, app: applications.appendingPathComponent(id), bundleID: "org.example.\(id)", addOnTo: base)
        }
        let trees = MarketplaceTree.all([app("a", on: nil), app("b", on: "a"), app("c", on: "b"), app("x", on: "y"), app("y", on: "x")], lists: [])
        XCTAssertEqual(trees.map { $0.items.map(\.id) }, [["a", "b"], ["c"], ["x"], ["y"]])
    }

    func testPriceText() {
        XCTAssertEqual(MarketplacePrice.short("$2.99 yearly"), "$2.99/yr")
        XCTAssertEqual(MarketplacePrice.added("$4.00/mo"), "+$4.00/mo")
        XCTAssertEqual(MarketplacePrice.added("Free"), "Free")
        XCTAssertEqual(MarketplacePrice(cents: 999, currency: "USD", period: .year).text, "$9.99/yr")
        XCTAssertEqual(MarketplacePrice(cents: 3900, currency: "USD", period: .once).text, "$39.00")
        XCTAssertEqual(MarketplacePrice(cents: 0, currency: "USD", period: .once).text, "Free")
        XCTAssertFalse(MarketplacePrice(cents: -1, currency: "USD", period: .once).isValid)
        XCTAssertFalse(MarketplacePrice(cents: 1, currency: "usd", period: .once).isValid)
    }
}
