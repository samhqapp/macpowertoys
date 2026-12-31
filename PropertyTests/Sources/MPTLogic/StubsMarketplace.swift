import Foundation

// App types the update check and the settings sync only name. The tests pass their own sources, receipts and requests.
nonisolated enum Companion {
    static let toolID: String? = nil
    static var isActive: Bool { toolID != nil }
}

struct MarketplaceSource {
    let url: URL
    static func canSync(_ url: URL) -> Bool { true }
}

final class MarketplaceManager {
    static let shared = MarketplaceManager()
    nonisolated static let separateAppsURL = URL(string: "https://example.invalid/catalog.json")!
    let sources: [MarketplaceSource] = []
    let receipts: [MarketplaceReceipt] = []
    func applySyncedSourceURLs(_ urls: [String]) async -> [String] { urls }
}
