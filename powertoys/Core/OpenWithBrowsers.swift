import AppKit
import UniformTypeIdentifiers

@MainActor
enum OpenWithBrowsers {
    nonisolated static let schemes = ["http", "https"]
    static let mailSchemes = ["mailto"]
    private static let fallbackKey = "openWith.fallbackBrowser"
    private static let mailFallbackKey = "openWith.mailFallback"
    private static let htmlFallbackKey = "openWith.htmlFallback"
    static let previousHTMLKey = "openWith.previousHTMLApp"
    private static let previousKey = "openWith.previousBrowsers"
    private static let safari = "com.apple.Safari"
    private static let mail = "com.apple.mail"
    nonisolated private static let mailProbe = URL(string: "mailto:someone@example.com")!

    // The lookups below only ask Launch Services, so views read them off the main thread.
    nonisolated private static func isExternal(_ id: String) -> Bool {
        let id = id.lowercased()
        return !id.isEmpty && !["com.surajmandal.macpowertoys", AppIdentity.legacyBundleIdentifier,
                                 Bundle.main.bundleIdentifier?.lowercased()].compactMap { $0 }.contains {
            id == $0 || id.hasPrefix($0 + ".")
        }
    }

    static func isMail(_ url: URL) -> Bool { url.scheme?.lowercased() == "mailto" }
    static func isHTMLFile(_ url: URL) -> Bool { url.isFileURL && ["html", "htm"].contains(url.pathExtension.lowercased()) }

    nonisolated static func applicationURL(for id: String) -> URL? {
        guard isExternal(id), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              let actual = Bundle(url: url)?.bundleIdentifier, isExternal(actual),
              actual.caseInsensitiveCompare(id) == .orderedSame else { return nil }
        return url
    }

    nonisolated static func handlerID(for scheme: String) -> String? {
        guard let url = URL(string: scheme == "mailto" ? "mailto:someone@example.com" : "\(scheme)://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    nonisolated private static func externalApps(toOpen url: URL) -> [URL] {
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: url).filter {
            guard let id = Bundle(url: $0)?.bundleIdentifier else { return false }
            return isExternal(id) && seen.insert(id.lowercased()).inserted
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    nonisolated static var installedBrowsers: [URL] { URL(string: "https://example.com").map(externalApps) ?? [] }
    nonisolated static var installedMailApps: [URL] { externalApps(toOpen: mailProbe) }

    private static var previous: [String: String] {
        UserDefaults.standard.dictionary(forKey: previousKey) as? [String: String] ?? [:]
    }

    static var fallbackID: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: fallbackKey), isExternal(saved) { return saved }
            return [handlerID(for: "https"), handlerID(for: "http"), previous["https"], previous["http"]]
                .compactMap { $0 }.first(where: isExternal) ?? safari
        }
        set { if isExternal(newValue) { UserDefaults.standard.set(newValue, forKey: fallbackKey) } }
    }

    /// The mail app for mail links no rule takes: the saved pick, else the app that had mail links before.
    static var mailFallbackID: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: mailFallbackKey), isExternal(saved) { return saved }
            return previousMailID ?? mail
        }
        set { if isExternal(newValue) { UserDefaults.standard.set(newValue, forKey: mailFallbackKey) } }
    }

    /// The browser for HTML files no rule takes: the saved pick, else the web fallback browser.
    static var htmlFallbackID: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: htmlFallbackKey), isExternal(saved) { return saved }
            return fallbackID
        }
        set { if isExternal(newValue) { UserDefaults.standard.set(newValue, forKey: htmlFallbackKey) } }
    }

    /// The browser that had web links before MacPowerToys took them; Restore gives links back to it.
    static var previousID: String? {
        [previous["https"], previous["http"]].compactMap { $0 }.first(where: { applicationURL(for: $0) != nil })
    }

    /// The mail app that had mail links before MacPowerToys took them, else the one that has them now.
    static var previousMailID: String? {
        [previous["mailto"], handlerID(for: "mailto")].compactMap { $0 }.first(where: { applicationURL(for: $0) != nil })
    }

    /// The app that opens HTML files now, when it is not MacPowerToys.
    static var htmlHandlerID: String? {
        NSWorkspace.shared.urlForApplication(toOpen: .html).flatMap { Bundle(url: $0)?.bundleIdentifier }
            .flatMap { applicationURL(for: $0) != nil ? $0 : nil }
    }

    static func htmlCandidates(ruled: Bool, current: String?, previous: String?, fallback: String) -> [String?] {
        ruled ? [fallback, current] : [current, previous, fallback]
    }

    /// Opens a link no rule took and returns the app that got it. `ruled` is false when the rules did not run (Open
    /// With off, paused, or mail links or HTML files switched off): mail and HTML files then go back to the app that
    /// had them before. After the rules ran, they go to their own saved fallback.
    @discardableResult
    static func openFallback(_ url: URL, ruled: Bool = false) async -> String? {
        var tried = Set<String>()
        func open(_ id: String?) async -> String? {
            guard let id, tried.insert(id.lowercased()).inserted, let target = applicationURL(for: id) else { return nil }
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: target, configuration: .init())
                return id
            } catch { return nil }
        }
        var first: [String?]
        if isMail(url) {
            first = ruled ? [mailFallbackID, previousMailID, mail] : [previousMailID, mailFallbackID, mail]
            first += installedMailApps.map { Bundle(url: $0)?.bundleIdentifier }
        } else if isHTMLFile(url) {
            first = htmlCandidates(ruled: ruled, current: htmlHandlerID,
                                   previous: UserDefaults.standard.string(forKey: previousHTMLKey), fallback: htmlFallbackID)
        } else {
            first = []
        }
        for id in first + [fallbackID, safari] + installedBrowsers.map({ Bundle(url: $0)?.bundleIdentifier }) {
            if let opened = await open(id) { return opened }
        }
        LogManager.shared.error("No available app accepted the link.", source: "Open With")
        return nil
    }

    /// Makes MacPowerToys the default for `schemes` (web links, or `mailSchemes`), after saving the apps that had them.
    static func setAsDefault(schemes: [String] = schemes) async throws {
        let defaults = UserDefaults.standard
        var previous = previous
        // macOS may change both schemes in response to the first request.
        for scheme in schemes {
            guard let id = handlerID(for: scheme) else {
                throw failure("The current \(scheme) app could not be identified.")
            }
            if id == AppIdentity.bundleIdentifier { continue }
            guard isExternal(id) else { throw failure("Choose another app in System Settings first.") }
            previous[scheme] = id
        }
        defaults.set(previous, forKey: previousKey)
        if schemes == mailSchemes { mailFallbackID = mailFallbackID } else { defaults.set(fallbackID, forKey: fallbackKey) }
        for scheme in schemes where handlerID(for: scheme) != AppIdentity.bundleIdentifier {
            try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
        }
        guard schemes.allSatisfy({ handlerID(for: $0) == AppIdentity.bundleIdentifier }) else {
            throw failure("macOS did not assign every link type. Use Repair to try again.")
        }
    }

    /// Gives each of `schemes` MacPowerToys holds back to the app it had before, else to that kind's fallback.
    static func restorePreviousDefault(schemes: [String] = schemes) async throws {
        let mailKind = schemes == mailSchemes
        var desired: [String: String] = [:]
        for scheme in schemes {
            let current = handlerID(for: scheme)
            if current == AppIdentity.bundleIdentifier {
                let kindFallback = mailKind ? mailFallbackID : previousID ?? fallbackID
                let id = previous[scheme].flatMap { applicationURL(for: $0) != nil ? $0 : nil } ?? kindFallback
                guard isExternal(id), applicationURL(for: id) != nil else {
                    throw failure("No other app is installed to take \(scheme) links.")
                }
                desired[scheme] = id
            } else {
                desired[scheme] = current
            }
        }
        for scheme in schemes {
            guard let id = desired[scheme], handlerID(for: scheme) != id else { continue }
            guard let target = applicationURL(for: id) else { throw failure("The previous app is unavailable.") }
            try await NSWorkspace.shared.setDefaultApplication(at: target, toOpenURLsWithScheme: scheme)
        }
        guard schemes.allSatisfy({ handlerID(for: $0) == desired[$0] }) else {
            throw failure("macOS did not restore every link type. Check the default apps in System Settings.")
        }
        var kept = previous
        for scheme in schemes { kept[scheme] = nil }
        UserDefaults.standard.set(kept, forKey: previousKey)
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "OpenWith", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
