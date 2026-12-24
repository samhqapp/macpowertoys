import Foundation

/// Tools that are not part of MacPowerToys itself (Portman, Fans, Event Viewer, Mac Tweaks, and from Pro Companion Two,
/// Companion One and System Control) ship as their own apps, listed in Marketplace. Each is this same source built with `MPT_EXTRAS` and one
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

    /// Where each tool saved its settings inside MacPowerToys.
    private static let ownKeys = ["portman": ["portman.", "systemMonitor.remoteHost"], "fan": ["fan."], "logs": ["logs."],
                                  "mac-tweaks": ["macTweaks."], "companion-two": ["companionTwo."], "companion-one": ["companionOne.", "companionHost."]]
    private static let ownFiles = ["companion-two": ["companion-history.json", "companion-vendors.json"]]
    private static let migratedKey = "companion.copiedMacPowerToysSettings"

    /// The first start takes over what this one tool saved inside MacPowerToys, plus the look. MacPowerToys keeps its copy.
    static func copyHostSettings(tool: String? = toolID, from domain: String = "com.surajmandal.macpowertoys",
                                 into defaults: UserDefaults = .standard, hostFolder: URL? = nil, folder: URL? = nil) {
        guard let tool, !defaults.bool(forKey: migratedKey) else { return }
        let prefixes = ["app.appearance", "app.shareDailyCounts", "tool.\(tool).", "main.tool.\(tool).", "shortcut.\(tool)."] + (ownKeys[tool] ?? [])
        let saved = (defaults.persistentDomain(forName: domain) ?? [:]).filter { row in prefixes.contains { row.key.hasPrefix($0) } }
        AppIdentity.migrateLegacyDefaults(saved, into: defaults)
        if let hostFolder, let folder {
            for name in ownFiles[tool] ?? [] {
                let old = hostFolder.appendingPathComponent(name), new = folder.appendingPathComponent(name)
                // A file that is missing, or that the tool already has, stays as it is.
                guard FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: new.path) else { continue }
                do { try FileManager.default.copyItem(at: old, to: new) } catch {
                    NSLog("Could not copy %@ from MacPowerToys, trying again at the next start: %@", name, error.localizedDescription)
                    return
                }
            }
        }
        defaults.set(true, forKey: migratedKey)
    }
}
