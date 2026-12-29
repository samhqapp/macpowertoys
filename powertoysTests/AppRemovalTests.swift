import XCTest
@testable import powertoys

/// Every file here lives in a temporary folder. No test reaches the real Library, Applications, helper or Trash.
@MainActor
final class AppRemovalTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    private var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    private static let host = "com.surajmandal.macpowertoys"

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

    private func bundle(_ path: String, id: String) throws -> URL {
        try plist(path + "/Contents/Info.plist", ["CFBundleIdentifier": id, "CFBundleShortVersionString": "2.2.0"])
        return root.appendingPathComponent(path, isDirectory: true)
    }

    private func companionOne() throws -> InstalledApp {
        let app = try bundle("Applications/Companion One.app", id: SeparateAppLeftovers.companionOne)
        _ = try bundle("Applications/Companion One.app/Contents/Helpers/Helper.app", id: Self.host + ".companion-host")
        _ = try bundle("Applications/Companion One.app/Contents/Frameworks/Sparkle.framework/Updater.app", id: "org.sparkle-project.Sparkle.Updater")
        _ = try bundle("Applications/Companion One.app/Contents/Helpers/Host.app", id: Self.host)
        return InstalledApp(id: "companion-one", name: "Companion One", app: app, bundleID: SeparateAppLeftovers.companionOne)
    }

    private func fans() -> InstalledApp {
        InstalledApp(id: "fan", name: "Fans", app: applications.appendingPathComponent("Fans.app"), bundleID: Self.host + ".fan")
    }

    private func plan(_ app: InstalledApp, others: [InstalledApp] = [], helper: Int? = nil) -> AppRemovalPlan {
        .make(for: app, others: others + [app], library: library, hostID: Self.host, helperVersion: helper)
    }

    // MARK: The plan

    func testThePlanTakesEveryFileOfTheAppAndNoneOfAnother() throws {
        let app = try companionOne()
        let mine = try [
            "Library/Preferences/\(Self.host).companion-one.plist", "Library/Preferences/\(Self.host).companion-host.plist",
            "Library/WebKit/\(Self.host).companion-host/data", "Library/Caches/\(Self.host).companion-one/data",
            "Library/Application Support/MacPowerToys-companion-one/store", "Library/Application Support/MPTCompanion/inbox.json",
            "Library/Application Support/MacPowerToys/CompanionOne/cover",
        ].map { try file($0) }
        let others = try [
            "Library/Preferences/\(Self.host).plist", "Library/Preferences/\(Self.host).fan.plist", "Library/Application Support/MacPowerToys/history.json",
            "Library/Application Support/MacPowerToys-fan/store", "Library/Preferences/org.sparkle-project.Sparkle.Updater.plist",
            "Library/Preferences/\(Self.host).companion-one-test.plist",
        ].map { try file($0) }

        let plan = plan(app, others: [fans()])

        XCTAssertEqual(plan.bundleIDs, [SeparateAppLeftovers.companionOne, Self.host + ".companion-host"])
        func goes(_ url: URL) -> Bool { plan.data.contains { url.path == $0.path || url.path.hasPrefix($0.path + "/") } }
        for url in mine { XCTAssertTrue(goes(url), url.path) }
        for url in others { XCTAssertFalse(goes(url), url.path) }
        XCTAssertGreaterThan(plan.dataBytes, 0)
        XCTAssertGreaterThan(plan.appBytes, 0)
    }

    func testAJobOfTheUserStaysAndIsNamed() throws {
        let app = try companionOne()
        let program = app.app.path + "/Contents/Helpers/Helper.app/Contents/MacOS/Helper"
        try plist("Library/LaunchAgents/own.plist", ["Label": SeparateAppLeftovers.companionOne + ".watch", "ProgramArguments": [program]])
        try plist("Library/LaunchAgents/user.plist", ["Label": "me.backup", "ProgramArguments": [program, "--exec", "/bin/ls"]])
        try plist("Library/LaunchAgents/other.plist", ["Label": "me.other", "Program": "/bin/ls"])

        let plan = plan(app)

        XCTAssertEqual(plan.jobs.keys.sorted(), [SeparateAppLeftovers.companionOne + ".watch"])
        XCTAssertEqual(plan.brokenJobs, ["me.backup"])
    }

    func testTheSharedHelperGoesOnlyWithTheLastAppThatUsesIt() throws {
        let app = try companionOne()
        XCTAssertEqual(plan(app).helper, .none)
        XCTAssertEqual(plan(app, others: [fans()], helper: 7).helper, .usedBy("Fans"))
        XCTAssertEqual(plan(app, helper: 7).helper, .goes)
        XCTAssertEqual(plan(app, helper: 6).helper, .needsAdministrator)
        let portman = InstalledApp(id: "portman", name: "Portman", app: applications.appendingPathComponent("Portman.app"), bundleID: Self.host + ".portman")
        XCTAssertEqual(plan(portman, helper: 7).helper, .none)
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

    private func manager() -> MarketplaceManager { MarketplaceManager(rootDirectory: root.appendingPathComponent("Marketplace"), reservedToolIDs: []) }

    func testRemovingTakesTheAppFirstAndReportsWhatIsLeft() async throws {
        let app = try companionOne()
        try file("Library/Preferences/\(Self.host).companion-one.plist")
        try file("Library/Application Support/MPTCompanion/inbox.json")
        try plist("Library/LaunchAgents/own.plist", ["Label": SeparateAppLeftovers.companionOne, "Program": "/bin/ls"])
        let extensionID = Self.host + ".camera"
        _ = try bundle("Applications/Companion One.app/Contents/Library/SystemExtensions/camera.systemextension", id: extensionID)
        let plan = plan(app, helper: 7), log = Log()
        XCTAssertEqual(plan.systemExtensions, [extensionID])

        let left = try await AppRemover.remove(plan, manager: manager(), steps: steps(
            log, extensions: "*\t*\tGF57JXJF5A\t\(extensionID) (1.0/11)\tCamera\t[activated enabled]", helper: "The helper did not answer.", failing: "MPTCompanion"))

        XCTAssertEqual(log.trashed.first, "Companion One.app")
        XCTAssertEqual(log.ended, [SeparateAppLeftovers.companionOne])
        XCTAssertEqual(log.forgotten, plan.bundleIDs)
        XCTAssertEqual(left.count, 3, "\(left)")
        for part in ["MPTCompanion", SeparateAppLeftovers.helperPath, extensionID] { XCTAssertTrue(left.contains { $0.contains(part) }, part) }
    }

    func testAnAppThatDoesNotQuitKeepsEverything() async throws {
        let app = try companionOne()
        try file("Library/Preferences/\(Self.host).companion-one.plist")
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
        var part = try companionOne()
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
          { "id": "companion-host", "name": "Helper", "summary": "", "bundleID": "\(Self.host).companion-host", "partOf": "companion-one" },
          { "id": "companion-one", "name": "Companion One", "summary": "", "price": { "cents": 700, "currency": "USD", "period": "month" } },
          { "id": "shed", "name": "Shed", "summary": "", "bundleID": "org.example.shed", "addOnTo": "companion-one" },
          { "id": "pond", "name": "Pond", "summary": "", "bundleID": "org.example.pond", "addOnTo": "missing" },
          { "id": "idea", "name": "Idea", "summary": "", "addOnTo": "companion-one" },
          { "id": "lost-part","name": "Lost part", "summary": "", "bundleID": "\(Self.host).companion-host", "partOf": "nobody" }
        ] }
        """.utf8).write(to: folder.appendingPathComponent("mine.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("broken.json"))
        for name in ["garden", "shed", "pond"] { _ = try bundle("Applications/\(name).app", id: "org.example.\(name)") }

        let lists = PrivateListing.load(from: root.appendingPathComponent("Marketplace"))
        XCTAssertEqual(lists.map(\.name), ["Mine"])
        var known = try companionOne()
        known.price = "$1.00 yearly"
        let apps = MarketplaceInventory.merge([known], lists: lists, folders: [applications])

        let found = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        XCTAssertEqual(Set(apps.map(\.id)), ["companion-one", "companion-host", "shed", "garden", "pond"])
        XCTAssertEqual(found["companion-one"]?.price, "$7.00/mo", "The price of a list wins")
        XCTAssertEqual(found["garden"]?.price, "$12.50/mo")
        XCTAssertEqual(found["companion-host"]?.partOf, "companion-one")
        XCTAssertEqual(found["shed"]?.addOnTo, "companion-one")
        XCTAssertEqual(found["garden"]?.version, "2.2.0")

        // Parts, then add-ons, stand under their app, also the one that is not here. A part of nothing has no row.
        func shape(_ apps: [InstalledApp]) -> [String] {
            MarketplaceTree.all(apps, lists: lists).map { tree in
                (tree.isInstalled ? "" : "more: ") + tree.items.map { $0.id + ($0.installed == nil ? "?" : "") }.joined(separator: " > ")
            }
        }
        XCTAssertEqual(shape(apps), ["companion-one > companion-host > shed > idea?", "garden", "missing? > pond"])
        XCTAssertEqual(shape(apps.filter { $0.id == "shed" }), ["companion-one? > companion-host? > shed > idea?", "more: garden?", "more: missing? > pond?"],
                       "A tree stays while one app of it is here")
        XCTAssertEqual(shape([]), ["more: companion-one? > companion-host? > shed? > idea?", "more: garden?", "more: missing? > pond?"])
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
