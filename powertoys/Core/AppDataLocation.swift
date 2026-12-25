//
//  AppDataLocation.swift
//  powertoys
//

import Foundation
import AppKit

nonisolated enum AppDataLocation {
    private static let prepared: URL = {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A test host shares the app's defaults, so it must not mark the migration as done.
        return prepareDirectory(at: root, isTest: isIsolated, defaults: isIsolated ? nil : UserDefaults.standard)
    }()

    static var directory: URL {
        // Someone can delete the folder while the app runs; the next save must still work.
        try? FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: true)
        return prepared
    }

    // Render harnesses and other hosts link the app code; only the real app may touch the owner's data.
    static var isIsolated: Bool {
        AppRuntime.isRunningTests || Bundle.main.bundleIdentifier != AppIdentity.bundleIdentifier
    }

    static var storeURL: URL {
        directory.appendingPathComponent("MacPowerToys.store")
    }

    static var transfersURL: URL {
        directory.appendingPathComponent("transfers.json")
    }

    static var localChangesURL: URL {
        directory.appendingPathComponent("local-changes.json")
    }

    private static let migrationKey = "app.dataMigratedFromPowerToys"

    /// Creates the data folder. The copy from the old PowerToys folder runs once per `defaults`: a later copy would bring
    /// back data that the user deleted.
    @discardableResult
    static func prepareDirectory(at root: URL, isTest: Bool, defaults: UserDefaults? = nil) -> URL {
        let fm = FileManager.default
        #if MPT_DEMO
        let destinationName = "MacPowerToys-Demo"
        let legacyName = "MacPowerToys-Demo-Legacy-None"
        #else
        // A companion has its own folder: two processes must never write one store.
        let destinationName = (isTest ? "MacPowerToys-Tests" : "MacPowerToys") + (Companion.toolID.map { "-" + $0 } ?? "")
        let legacyName = isTest ? "PowerToys-Tests" : "PowerToys"
        #endif
        let destination = root.appendingPathComponent(destinationName, isDirectory: true)
        let legacy = root.appendingPathComponent(legacyName, isDirectory: true)

        // A companion takes over only its own tool's files (`Companion.copyHostSettings`), never the whole old folder.
        if !Companion.isActive, defaults?.bool(forKey: migrationKey) != true {
            do {
                if !fm.fileExists(atPath: destination.path), fm.fileExists(atPath: legacy.path) {
                    try fm.copyItem(at: legacy, to: destination)
                }
                try copyStore(from: destination.appendingPathComponent("PowerToys.store"),
                              to: destination.appendingPathComponent("MacPowerToys.store"))
                defaults?.set(true, forKey: migrationKey)
            } catch {
                NSLog("Could not copy the PowerToys data: %@", error.localizedDescription)
            }
        }
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        return destination
    }

    /// SQLite reads a `-wal` file as part of its database, so an old one must never land beside a newer store.
    private static func copyStore(from old: URL, to new: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) else { return }
        // The store itself goes last, so a copy that stops halfway starts over.
        for suffix in ["-shm", "-wal", ""] {
            let source = old.path + suffix, target = new.path + suffix
            if fm.fileExists(atPath: target) { try fm.removeItem(atPath: target) }
            if fm.fileExists(atPath: source) { try fm.copyItem(atPath: source, toPath: target) }
        }
    }
}

enum AppIdentity {
    static let displayName = Companion.isActive ? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "MacPowerToys" : "MacPowerToys"
    #if MPT_DEMO
    nonisolated static let bundleIdentifier = "com.surajmandal.macpowertoys.demo"
    #else
    nonisolated static let bundleIdentifier = Companion.isActive ? Bundle.main.bundleIdentifier ?? "" : "com.surajmandal.macpowertoys"
    #endif
    nonisolated static let legacyBundleIdentifier = "com.surajmandal.powertoys"
    nonisolated private static let defaultsMigrationKey = "app.identityMigratedFromPowerToys"

    nonisolated static func migrateLegacyPreferences() {
        let defaults = UserDefaults.standard
        guard !DemoMode.isActive, !defaults.bool(forKey: defaultsMigrationKey) else { return }
        let legacy = defaults.persistentDomain(forName: legacyBundleIdentifier) ?? [:]
        _ = migrateLegacyDefaults(legacy, into: defaults)
        defaults.set(true, forKey: defaultsMigrationKey)
    }

    @discardableResult
    nonisolated static func migrateLegacyDefaults(_ legacy: [String: Any], into defaults: UserDefaults) -> Int {
        var copied = 0
        for (key, value) in legacy where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
            copied += 1
        }
        return copied
    }
}
