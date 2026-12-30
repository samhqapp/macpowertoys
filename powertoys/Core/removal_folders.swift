import Foundation

/// What a separate app says about its own files, in the Info.plist that its signature covers. Its settings page comes from
/// UserDefaults, which any program can change, so nothing there decides what Remove takes.
nonisolated struct RemovalDeclaration: Equatable, Sendable {
    /// Folders in Application Support that the app fills under another name than its own.
    var supportFolders: [String] = []
    /// Folders in Application Support/MacPowerToys that only this app fills.
    var hostFolders: [String] = []
    /// Helper apps inside it whose bundle ID does not start with the app's own.
    var helperBundleIDs: [String] = []

    /// Every name in it, for `taken` of another app.
    var names: [String] { supportFolders + hostFolders + helperBundleIDs }

    /// `taken` holds the names of other apps: their bundle IDs and folders.
    init(info: NSDictionary?, taken: Set<String> = []) {
        let taken = Set(taken.map { $0.lowercased() })
        func names(_ key: String) -> [String] {
            (info?[key] as? [String] ?? []).filter { Self.isFolderName($0) && !taken.contains($0.lowercased()) }
        }
        // MacPowerToys names its own folder and those of its separate apps this way.
        supportFolders = names("MPTSupportFolders").filter { !$0.lowercased().hasPrefix("macpowertoys") }
        // Marketplace keeps the data of every installed tool in its folder.
        hostFolders = names("MPTHostFolders").filter { $0.lowercased() != "marketplace" }
        helperBundleIDs = names("MPTHelperBundleIDs").filter { $0.hasPrefix("com.surajmandal.macpowertoys.") }
    }

    /// One folder, never a path, a hidden folder or one of macOS.
    static func isFolderName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9 ._-]{0,127}/) != nil && !name.lowercased().hasPrefix("com.apple.")
    }

    /// The declared folders that are on this Mac. A parent folder that is a link to somewhere else is left alone.
    func folders(in library: URL) -> [URL] {
        let support = library.appendingPathComponent("Application Support", isDirectory: true)
        let host = support.appendingPathComponent("MacPowerToys", isDirectory: true)
        let isLinked = host.resolvingSymlinksInPath().path != support.resolvingSymlinksInPath().appendingPathComponent("MacPowerToys").path
        return supportFolders.map(support.appendingPathComponent) + (isLinked ? [] : hostFolders.map(host.appendingPathComponent))
    }
}

nonisolated enum RemovalFiles {
    /// The files that exist, each once. Two names can mean one file: most disks ignore upper and lower case.
    static func existing(_ files: [URL]) -> [URL] {
        var seen: Set<String> = []
        return files.filter { file in identity(file).map { seen.insert($0).inserted } ?? false }
    }

    /// Of the link itself, not of the file it points to. Nil when nothing is there.
    static func identity(_ file: URL) -> String? {
        guard let found = try? FileManager.default.attributesOfItem(atPath: file.path),
              let disk = found[.systemNumber] as? Int, let number = found[.systemFileNumber] as? Int else { return nil }
        return "\(disk)-\(number)"
    }
}
