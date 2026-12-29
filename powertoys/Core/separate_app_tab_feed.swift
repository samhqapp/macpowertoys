#if MPT_EXTRAS
import Foundation
import Observation

/// What a separate app gives for its tab in the MacPowerToys menu.
@MainActor
struct SeparateAppTabSource {
    /// The page on screen, or nil once nobody looks. The app reads only what that page needs.
    let show: (_ page: String?) -> Void
    /// The tab now, without its drawings. It runs again when an observed value that it read changes.
    let make: () -> SeparateAppTab
    /// A drawing as PNG, by its key.
    let picture: (_ key: String) -> Data?
    /// What the person did in the tab. The ID starts with `SeparateAppTabFeed.prefix`.
    let apply: (_ id: String, _ value: String) -> Void
}

/// Sends the tab to MacPowerToys while its menu shows it, and keeps a saved copy, so the menu opens with it at once.
@MainActor
final class SeparateAppTabFeed {
    /// The other IDs in a tab belong to the settings page, which has the same rows.
    static let prefix = "tab."

    private let source: SeparateAppTabSource
    private let defaults: UserDefaults
    private let post: @MainActor (String) -> Void
    private var tab: SeparateAppTab?
    private var saved: SeparateAppTab?
    private var waiting: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var page: String?

    init(source: SeparateAppTabSource, defaults: UserDefaults = .standard, post: @escaping @MainActor (String) -> Void = SeparateAppTabFeed.send) {
        self.source = source
        self.defaults = defaults
        self.post = post
        saved = SeparateAppTab.read(defaults)
    }

    /// MacPowerToys asks every few seconds with the page on screen, and with "" when the tab goes away.
    func watch(_ next: String) {
        closing?.cancel()
        guard !next.isEmpty else { return close() }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SeparateAppPage.watchInterval * 3))
            if !Task.isCancelled { self?.close() }
        }
        if next != page {
            page = next
            source.show(next)
        }
        refresh(always: true)
    }

    /// Many changes in a row become one update. Without a viewer only the saved copy follows, and slowly.
    func refreshSoon() {
        guard waiting == nil else { return }
        waiting = Task { [weak self, isShown = page != nil] in
            try? await Task.sleep(for: isShown ? .milliseconds(100) : .seconds(2))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    private func close() {
        guard page != nil else { return }
        page = nil
        source.show(nil)
        refresh()
    }

    func refresh(always: Bool = false) {
        waiting?.cancel()
        waiting = nil
        let next = withObservationTracking(source.make) { [weak self] in
            Task { @MainActor in self?.refreshSoon() }
        }
        let isNew = next != tab
        tab = next
        // A new drawing is saved before the update that names it.
        if page == nil || next.filled(from: saved) == nil { save(next) }
        if page != nil, isNew || always, let data = try? JSONEncoder().encode(next) { post(String(decoding: data, as: UTF8.self)) }
    }

    private func save(_ next: SeparateAppTab) {
        var next = next
        for key in next.missingPictures { next.pictures[key] = saved?.pictures[key] ?? source.picture(key) }
        guard next != saved, let data = try? JSONEncoder().encode(next) else { return }
        saved = next
        defaults.set(data, forKey: SeparateAppTab.key)
    }

    func apply(_ id: String, _ value: String) {
        source.apply(id, value)
        refresh()
    }

    static func send(_ text: String) {
        DistributedNotificationCenter.default().postNotificationName(
            SeparateAppPage.readingNotification, object: Bundle.main.bundleIdentifier, userInfo: [SeparateAppTab.tabKey: text], deliverImmediately: true)
    }
}
#endif
