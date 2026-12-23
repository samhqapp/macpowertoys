import Foundation

/// Tools that are not part of MacPowerToys itself (Portman, Fans, Event Viewer, Mac Tweaks, and from Pro Companion Two and
/// Companion One) ship as their own apps, listed in Marketplace. Each is this same source built with `MPT_EXTRAS` and one
/// tool ID in its Info.plist: `make companion TOOL=portman`. The MacPowerToys build has neither, so it holds none of that
/// code. Test builds set only `MPT_EXTRAS` and see every tool.
nonisolated enum Companion {
    #if MPT_EXTRAS
    static let toolID = (Bundle.main.object(forInfoDictionaryKey: "MPTCompanionTool") as? String).flatMap { $0.isEmpty ? nil : $0 }
    #else
    static let toolID: String? = nil
    #endif

    static var isActive: Bool { toolID != nil }
    static func shows(_ id: String) -> Bool { shows(id, companion: toolID) }
    static func shows(_ id: String, companion: String?) -> Bool { companion == nil || companion == id }

    /// The app's own shortcuts and windows; the companion must not take these over from MacPowerToys.
    private static let hostKeys = ["shortcut.main-panel", "powertoys.disabledTools", "app.showTray", "main.page", "marketplace", "settingsSync"]
    private static let migratedKey = "companion.copiedMacPowerToysSettings"

    /// The first start takes over the settings the tool had inside MacPowerToys. MacPowerToys keeps its own copy.
    static func copyHostSettings(from domain: String = "com.surajmandal.macpowertoys", into defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        let saved = (defaults.persistentDomain(forName: domain) ?? [:]).filter { row in !hostKeys.contains { row.key.hasPrefix($0) } }
        AppIdentity.migrateLegacyDefaults(saved, into: defaults)
        defaults.set(true, forKey: migratedKey)
    }
}
