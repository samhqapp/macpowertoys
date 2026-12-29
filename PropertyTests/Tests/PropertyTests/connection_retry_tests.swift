import XCTest
@testable import MPTLogic

/// The network drops and returns while the app stays open. The requests, the connection and iCloud are all fakes.
@MainActor
final class ConnectionRetryTests: XCTestCase {
    private final class FakeCloud: KeyValueCloudStore {
        var storage: [String: Any] = [:]
        var synchronizeCount = 0
        func object(forKey defaultName: String) -> Any? { storage[defaultName] }
        func set(_ value: Any?, forKey defaultName: String) { storage[defaultName] = value }
        func removeObject(forKey defaultName: String) { storage[defaultName] = nil }
        var dictionaryRepresentation: [String: Any] { storage }
        func synchronize() -> Bool { synchronizeCount += 1; return true }
    }

    /// Answers each update request with the next result; the last one repeats.
    private actor FakeServer {
        private var results: [Result<Data, URLError>]
        private(set) var requests = 0
        private var held: CheckedContinuation<Void, Never>?
        private var holdsNext: Bool
        init(_ results: [Result<Data, URLError>], holdsFirst: Bool = false) { self.results = results; holdsNext = holdsFirst }
        func answer() async throws -> Data {
            requests += 1
            let result = results.count > 1 ? results.removeFirst() : results[0]
            if holdsNext { holdsNext = false; await withCheckedContinuation { held = $0 } }
            return try result.get()
        }
        var isHolding: Bool { held != nil }
        func release() { held?.resume(); held = nil }
    }

    private static let offline = Result<Data, URLError>.failure(URLError(.notConnectedToInternet))
    private static func release(_ version: String) -> Result<Data, URLError> {
        .success(Data(#"{"tag_name":"v\#(version)","html_url":"https://github.com/samhqapp/macpowertoys/releases/tag/v\#(version)","draft":false,"prerelease":false}"#.utf8))
    }

    private let (connection, link) = AsyncStream<Bool>.makeStream()
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "connection-retry-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func wait(_ what: String, line: UInt = #line, until done: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out: \(what)", line: line)
    }

    private func checker(_ server: FakeServer, retryDelay: Duration = .seconds(3_600)) -> HostUpdateChecker {
        HostUpdateChecker(installedVersion: "1.0", retryDelay: retryDelay, connection: { [connection] in connection },
                          fetch: { try await server.answer() })
    }

    private func isFailed(_ checker: HostUpdateChecker) -> Bool { if case .failed = checker.state { true } else { false } }

    // MARK: - Update check

    func testFailedAutomaticCheckShowsAndRunsAgainWhenTheConnectionReturns() async throws {
        let server = FakeServer([Self.offline, Self.release("2.0")])
        let checker = checker(server)
        checker.startAutomaticChecks()
        try await wait("the failure shows") { isFailed(checker) }

        link.yield(false)
        try await Task.sleep(for: .milliseconds(50))
        let whileOffline = await server.requests
        XCTAssertEqual(whileOffline, 1, "No request while offline")

        link.yield(true)
        try await wait("the update shows") { if case .available("2.0", _) = checker.state { true } else { false } }
    }

    func testCheckThatWorkedDoesNotRunAgainWhenTheConnectionReturns() async throws {
        let server = FakeServer([Self.release("1.0")])
        let checker = checker(server)
        checker.startAutomaticChecks()
        try await wait("the check ends") { checker.state == .current }
        link.yield(false)
        link.yield(true)
        try await Task.sleep(for: .milliseconds(50))
        let requests = await server.requests
        XCTAssertEqual(requests, 1)
    }

    func testCheckStillRunningWhenTheConnectionReturnsGetsOneMoreTry() async throws {
        let server = FakeServer([Self.offline, Self.release("1.0")], holdsFirst: true)
        let checker = checker(server)
        checker.startAutomaticChecks()
        try await wait("the request starts") { await server.isHolding }
        link.yield(true)
        try await Task.sleep(for: .milliseconds(50))
        await server.release()
        try await wait("the second try works") { checker.state == .current }
        let requests = await server.requests
        XCTAssertEqual(requests, 2)
    }

    func testFailedCheckRunsAgainLaterWithNoConnectionChange() async throws {
        let checker = checker(FakeServer([Self.offline, Self.release("1.0")]), retryDelay: .milliseconds(20))
        checker.startAutomaticChecks()
        try await wait("the later check works") { checker.state == .current }
    }

    func testFailedAutomaticCheckKeepsAnUpdateFoundEarlier() async throws {
        let server = FakeServer([Self.release("2.0"), Self.offline])
        let checker = checker(server)
        checker.check()
        try await wait("the update shows") { if case .available = checker.state { true } else { false } }
        checker.check(quiet: true)
        try await wait("the second check ends") { await server.requests == 2 && !checker.isChecking }
        guard case .available("2.0", _) = checker.state else { return XCTFail("The found update went away") }
    }

    // MARK: - Settings sync

    private func syncManager(_ cloud: FakeCloud, connection: AsyncStream<Bool>? = nil,
                             applySources: @escaping @MainActor ([String]) async -> [String] = { _ in [] }) -> SettingsSyncManager {
        SettingsSyncManager(cloud: cloud, defaults: defaults, currentSourceURLs: { [] }, applySourceURLs: applySources,
                            receiptsProvider: { [] }, applyAppearance: { _ in },
                            connection: { [stream = connection ?? self.connection] in stream })
    }

    private func changeAppearance(_ value: String) {
        defaults.set(value, forKey: AppAppearance.storageKey)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
    }

    func testOfflineChangeIsShownUntilTheConnectionReturns() async throws {
        let cloud = FakeCloud(), sync = syncManager(cloud)
        defer { sync.disable() }
        XCTAssertEqual(sync.enable(), .enabled)
        link.yield(true)
        try await wait("online") { !defaults.bool(forKey: SettingsSyncManager.unsentChangeKey) }
        changeAppearance("light")
        XCTAssertFalse(sync.isWaitingToSync, "An online change goes up")

        link.yield(false)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(sync.isWaitingToSync, "Offline with nothing to send is not a problem")
        changeAppearance("dark")
        XCTAssertTrue(sync.isWaitingToSync)
        XCTAssertEqual(cloud.storage["defaults.app.appearance"] as? String, "dark")

        let before = cloud.synchronizeCount
        link.yield(true)
        try await wait("the change goes up") { !sync.isWaitingToSync }
        XCTAssertEqual(cloud.synchronizeCount, before + 1)
    }

    func testOfflineChangeIsStillShownAfterARestart() async throws {
        let cloud = FakeCloud(), first = syncManager(cloud)
        XCTAssertEqual(first.enable(), .enabled)
        link.yield(false)
        try await wait("the change waits") { first.isWaitingToSync }

        let (stream, secondLink) = AsyncStream<Bool>.makeStream()
        let second = syncManager(cloud, connection: stream)
        defer { first.disable(); second.disable() }
        second.startIfEnabled()
        secondLink.yield(false)
        try await wait("the change still waits") { second.isWaitingToSync }
        secondLink.yield(true)
        try await wait("the change goes up") { !second.isWaitingToSync }
    }

    func testSourceThatFailedOfflineIsAddedWhenTheConnectionReturns() async throws {
        let url = "https://example.com/catalog.json"
        let cloud = FakeCloud()
        cloud.storage = [SettingsSyncManager.seedMarkerKey: 1.0, SettingsSyncManager.sourceListKey: [url]]
        var tries = 0
        let sync = syncManager(cloud, applySources: { urls in tries += 1; return tries == 1 ? urls : [] })
        defer { sync.disable() }
        sync.resolveConflict(useCloud: true)
        try await wait("the first try ends") { tries == 1 && !sync.isApplyingSources }
        link.yield(false)
        link.yield(true)
        try await wait("the second try runs") { tries == 2 }
    }

    func testTurningSyncOffClearsTheWait() async throws {
        let sync = syncManager(FakeCloud())
        XCTAssertEqual(sync.enable(), .enabled)
        link.yield(false)
        try await wait("the change waits") { sync.isWaitingToSync }
        sync.disable()
        XCTAssertFalse(sync.isWaitingToSync)
        XCTAssertFalse(defaults.bool(forKey: SettingsSyncManager.unsentChangeKey))
    }
}
