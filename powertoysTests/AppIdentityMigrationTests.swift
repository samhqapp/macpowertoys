import XCTest
@testable import powertoys

final class AppIdentityMigrationTests: XCTestCase {
    func testApplicationSupportMigrationCopiesLegacyDataWithoutDeletingIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
        let legacy = root.appendingPathComponent("PowerToys", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("jobs".utf8).write(to: legacy.appendingPathComponent("transfers.json"))
        try Data("store".utf8).write(to: legacy.appendingPathComponent("PowerToys.store"))
        defer { try? FileManager.default.removeItem(at: root) }

        let destination = AppDataLocation.prepareDirectory(at: root, isTest: false)

        XCTAssertEqual(destination.lastPathComponent, "MacPowerToys")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("transfers.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("MacPowerToys.store").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("transfers.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("PowerToys.store").path))
    }

    func testDeletedDataDoesNotComeBackFromTheOldFolder() throws {
        let fm = FileManager.default
        let suite = "MacPowerToysTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let root = fm.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
        let legacy = root.appendingPathComponent("PowerToys", isDirectory: true)
        defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root) }
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("jobs".utf8).write(to: legacy.appendingPathComponent("transfers.json"))

        let destination = AppDataLocation.prepareDirectory(at: root, isTest: false, defaults: defaults)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), ["transfers.json"])
        try fm.removeItem(at: destination)

        AppDataLocation.prepareDirectory(at: root, isTest: false, defaults: defaults)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), [])
    }

    func testOldStoreFilesNeverMixWithANewerStore() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("MacPowerToys", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        func text(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        try write("old", "PowerToys.store")
        try write("old wal", "PowerToys.store-wal")

        // The store exists: SwiftData removed its -wal at the last close.
        try write("new", "MacPowerToys.store")
        AppDataLocation.prepareDirectory(at: root, isTest: false)
        XCTAssertEqual(text("MacPowerToys.store"), "new")
        XCTAssertNil(text("MacPowerToys.store-wal"))

        // The store is gone: its leftover -shm must not stay beside the old store.
        try fm.removeItem(at: folder.appendingPathComponent("MacPowerToys.store"))
        try write("leftover", "MacPowerToys.store-shm")
        AppDataLocation.prepareDirectory(at: root, isTest: false)
        XCTAssertEqual(text("MacPowerToys.store"), "old")
        XCTAssertEqual(text("MacPowerToys.store-wal"), "old wal")
        XCTAssertNil(text("MacPowerToys.store-shm"))
    }

    func testDefaultsMigrationDoesNotOverwriteNewValues() {
        let suite = "MacPowerToysTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("new", forKey: "existing")

        let count = AppIdentity.migrateLegacyDefaults(
            ["existing": "old", "copied": 42],
            into: defaults
        )

        XCTAssertEqual(count, 1)
        XCTAssertEqual(defaults.string(forKey: "existing"), "new")
        XCTAssertEqual(defaults.integer(forKey: "copied"), 42)
    }

    func testDeepLinksAcceptNewAndLegacySchemes() {
        XCTAssertTrue(DeepLinkHandler.isSupportedScheme("macpowertoys"))
        XCTAssertTrue(DeepLinkHandler.isSupportedScheme("powertoys"))
        XCTAssertFalse(DeepLinkHandler.isSupportedScheme("https"))
    }
}
