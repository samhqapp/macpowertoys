import AppKit

@MainActor
enum OpenWithBrowsers {
    static let schemes = ["http", "https"]
    private static let fallbackKey = "openWith.fallbackBrowser"
    private static let previousKey = "openWith.previousBrowsers"
    private static let safari = "com.apple.Safari"

    private static func isExternal(_ id: String) -> Bool {
        let id = id.lowercased()
        return !id.isEmpty && !["com.surajmandal.macpowertoys", AppIdentity.legacyBundleIdentifier,
                                 Bundle.main.bundleIdentifier?.lowercased()].compactMap { $0 }.contains {
            id == $0 || id.hasPrefix($0 + ".")
        }
    }

    static func applicationURL(for id: String) -> URL? {
        guard isExternal(id), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              let actual = Bundle(url: url)?.bundleIdentifier, isExternal(actual),
              actual.caseInsensitiveCompare(id) == .orderedSame else { return nil }
        return url
    }

    static func handlerID(for scheme: String) -> String? {
        guard let url = URL(string: "\(scheme)://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    static var installedBrowsers: [URL] {
        guard let url = URL(string: "https://example.com") else { return [] }
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: url).filter {
            guard let id = Bundle(url: $0)?.bundleIdentifier else { return false }
            return isExternal(id) && seen.insert(id.lowercased()).inserted
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static var fallbackID: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: fallbackKey), isExternal(saved) { return saved }
            let previous = UserDefaults.standard.dictionary(forKey: previousKey) as? [String: String]
            return [handlerID(for: "https"), handlerID(for: "http"), previous?["https"], previous?["http"]]
                .compactMap { $0 }.first(where: isExternal) ?? safari
        }
        set { if isExternal(newValue) { UserDefaults.standard.set(newValue, forKey: fallbackKey) } }
    }

    /// The browser that had web links before MacPowerToys took them; Restore gives links back to it.
    static var previousID: String? {
        let previous = UserDefaults.standard.dictionary(forKey: previousKey) as? [String: String]
        return [previous?["https"], previous?["http"]].compactMap { $0 }.first(where: { applicationURL(for: $0) != nil })
    }

    static func openFallback(_ url: URL) async {
        var tried = Set<String>()
        func open(_ id: String) async -> Bool {
            guard tried.insert(id.lowercased()).inserted, let target = applicationURL(for: id) else { return false }
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: target, configuration: .init())
                return true
            } catch { return false }
        }
        if await open(fallbackID) { return }
        if await open(safari) { return }
        for target in installedBrowsers {
            if let id = Bundle(url: target)?.bundleIdentifier, await open(id) { return }
        }
        LogManager.shared.error("No available browser accepted the link.", source: "Open With")
    }

    static func setAsDefaultBrowser() async throws {
        let defaults = UserDefaults.standard
        var previous = defaults.dictionary(forKey: previousKey) as? [String: String] ?? [:]
        // macOS may change both schemes in response to the first request.
        for scheme in schemes {
            guard let id = handlerID(for: scheme) else {
                throw failure("The current \(scheme.uppercased()) browser could not be identified.")
            }
            if id == AppIdentity.bundleIdentifier { continue }
            guard isExternal(id) else { throw failure("Choose an external browser in System Settings first.") }
            previous[scheme] = id
        }
        defaults.set(previous, forKey: previousKey)
        defaults.set(fallbackID, forKey: fallbackKey)
        for scheme in schemes where handlerID(for: scheme) != AppIdentity.bundleIdentifier {
            try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
        }
        guard schemes.allSatisfy({ handlerID(for: $0) == AppIdentity.bundleIdentifier }) else {
            throw failure("macOS did not assign both web schemes. Use Repair to try again.")
        }
    }

    /// Gives each scheme MacPowerToys holds back to the browser it had before, else to the fallback browser.
    static func restorePreviousDefault() async throws {
        let previous = UserDefaults.standard.dictionary(forKey: previousKey) as? [String: String] ?? [:]
        var desired: [String: String] = [:]
        for scheme in schemes {
            let current = handlerID(for: scheme)
            if current == AppIdentity.bundleIdentifier {
                let id = previous[scheme].flatMap { applicationURL(for: $0) != nil ? $0 : nil } ?? previousID ?? fallbackID
                guard isExternal(id), applicationURL(for: id) != nil else {
                    throw failure("No other browser is installed to take \(scheme) links.")
                }
                desired[scheme] = id
            } else {
                desired[scheme] = current
            }
        }
        for scheme in schemes {
            guard let id = desired[scheme], handlerID(for: scheme) != id else { continue }
            guard let target = applicationURL(for: id) else { throw failure("The previous browser is unavailable.") }
            try await NSWorkspace.shared.setDefaultApplication(at: target, toOpenURLsWithScheme: scheme)
        }
        guard schemes.allSatisfy({ handlerID(for: $0) == desired[$0] }) else {
            throw failure("macOS did not restore both web schemes. Check the default browser in System Settings.")
        }
        UserDefaults.standard.removeObject(forKey: previousKey)
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "OpenWith", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
