import Foundation
import Observation

nonisolated struct HostAppMetadata {
    static let current = HostAppMetadata(bundle: .main)
    static let repository = URL(string: "https://github.com/samhqapp/macpowertoys")!
    static let releases = repository.appendingPathComponent("releases")
    static let contact = "support@samhq.app"
    static let supportEmailURL = URL(string: "mailto:\(contact)")!

    let version: String
    let build: String
    let sourceCommit: String

    init(bundle: Bundle) {
        version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unavailable"
        build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unavailable"
        sourceCommit = bundle.object(forInfoDictionaryKey: "MPTSourceCommit") as? String ?? "Unavailable"
    }
}

@Observable
@MainActor
final class HostUpdateChecker {
    nonisolated enum State: Equatable, Sendable {
        case idle, checking, current
        case available(version: String, url: URL)
        case failed(String)
    }

    static let shared = HostUpdateChecker()
    private(set) var state = State.idle
    var isChecking: Bool { state == .checking }
    private let installedVersion: String
    private let fetch: @Sendable () async throws -> Data
    private let connection: @Sendable () -> AsyncStream<Bool>
    private let retryDelay: Duration
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var daily: Task<Void, Never>?
    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var lastCheckFailed = false
    @ObservationIgnored private var connectionReturnedDuringCheck = false

    init(installedVersion: String = HostAppMetadata.current.version,
         retryDelay: Duration = .seconds(3_600),
         connection: @escaping @Sendable () -> AsyncStream<Bool> = { ConnectionWatch.changes() },
         fetch: @escaping @Sendable () async throws -> Data = { try await HostUpdateChecker.fetchRelease() }) {
        self.installedVersion = installedVersion
        self.retryDelay = retryDelay
        self.connection = connection
        self.fetch = fetch
    }

    /// The check always runs: once at launch and once a day while the app is open. No setting stops it.
    /// A failed check runs again when the connection returns, and after an hour in case the server was down.
    func startAutomaticChecks() {
        guard daily == nil else { return }
        daily = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                self?.check(quiet: true)
                await self?.task?.value
                guard let delay = self?.nextCheckDelay else { return }
                try? await Task.sleep(for: delay)
            }
        }
        connectionTask = Task(priority: .utility) { [weak self, connection] in
            for await online in connection() where online { self?.retryFailedCheck() }
        }
    }

    private var nextCheckDelay: Duration { lastCheckFailed ? retryDelay : .seconds(86_400) }

    /// A request that started before the connection returned can still fail, so that check gets one more try.
    private func retryFailedCheck() {
        if isChecking { connectionReturnedDuringCheck = true } else if lastCheckFailed { check(quiet: true) }
    }

    /// A quiet (automatic) check that fails keeps showing an update found earlier. Any other failure is shown.
    func check(quiet: Bool = false) {
        guard !isChecking else { return }
        let previous = state
        state = .checking
        connectionReturnedDuringCheck = false
        task = Task(priority: quiet ? .utility : nil) {
            do {
                let data = try await fetch()
                let version = installedVersion
                state = try await Task.detached(priority: .utility) {
                    try Self.result(for: data, installedVersion: version)
                }.value
                lastCheckFailed = false
            }
            catch {
                lastCheckFailed = true
                if quiet, case .available = previous { state = previous }
                else { state = .failed("Could not check for updates. \(error.localizedDescription) Try again.") }
            }
            task = nil
            if lastCheckFailed, connectionReturnedDuringCheck { check(quiet: true) }
        }
    }

    nonisolated static func fetchRelease() async throws -> Data {
        // A separate app has its own versions, listed in the Marketplace catalog.
        let url = Companion.isActive ? MarketplaceManager.separateAppsURL
            : URL(string: "https://api.github.com/repos/samhqapp/macpowertoys/releases/latest")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    nonisolated static func result(for data: Data, installedVersion: String, companion: String? = Companion.toolID,
                                   macOS: AppVersion = HostEnvironment.current.macOSVersion) throws -> State {
        if let companion {
            guard let tool = try JSONDecoder().decode(Catalog.self, from: data).tools.first(where: { $0.id == companion }),
                  case let version = tool.version, let minMac = AppVersion(tool.minMacOSVersion),
                  let latest = AppVersion(version), let installed = AppVersion(installedVersion),
                  let page = URL(string: "https://github.com/samhqapp/releases/releases/tag/macpowertoys-\(companion)-v\(version)") else {
                throw URLError(.cannotParseResponse)
            }
            return latest > installed && macOS >= minMac ? .available(version: version, url: page) : .current
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        guard !release.draft, !release.prerelease,
              let latest = AppVersion(version), let installed = AppVersion(installedVersion),
              release.html_url.scheme == "https", release.html_url.host == "github.com",
              release.html_url.user == nil, release.html_url.password == nil,
              release.html_url.path.hasPrefix(HostAppMetadata.releases.path + "/tag/") else {
            throw URLError(.cannotParseResponse)
        }
        return latest > installed ? .available(version: version, url: release.html_url) : .current
    }

    private nonisolated struct Catalog: Decodable {
        struct Tool: Decodable { let id: String, version: String, minMacOSVersion: String }
        let tools: [Tool]
    }

    private nonisolated struct Release: Decodable {
        let tag_name: String
        let html_url: URL
        let draft: Bool
        let prerelease: Bool
    }
}
