import XCTest
@testable import MPTLogic

/// RSync UI and Share Control share one rclone (owner, 2026-12-24: "rsync already downloaded and uses rclone, why share
/// control asking again").
final class RcloneBinaryProps: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    #if arch(arm64)
    private let architecture = "arm64"
    #else
    private let architecture = "x86_64"
    #endif

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func fake(_ path: String, version: String) throws -> String {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'rclone v\(version)'\necho '- os/type: darwin'\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: file.path)
        return file.path
    }

    private func resolve(_ preferred: String = "", system: [String] = [], shell: String? = nil, minimum: String? = nil) -> String? {
        RcloneBinary.resolve(preferred: preferred, support: root, system: system, shell: { shell }) { path in
            minimum.map { RcloneBinary.isAtLeast(RcloneBinary.version(at: path) ?? "", $0) } ?? true
        }
    }

    func testRSyncUIFindsTheCopyShareControlDownloaded() throws {
        XCTAssertNil(resolve())
        let old = try fake("Tools/rclone/1.9.0/\(architecture)/rclone", version: "1.9.0")
        XCTAssertEqual(resolve(), old)
        let new = try fake("Tools/rclone/1.76.1/\(architecture)/rclone", version: "1.76.1")
        XCTAssertEqual(resolve(), new, "1.76.1 is newer than 1.9.0")
    }

    func testShareControlFindsTheCopyRSyncUIUses() throws {
        let homebrew = try fake("homebrew/rclone", version: "1.77.0"), custom = try fake("custom/rclone", version: "1.76.1")
        XCTAssertEqual(resolve(system: [homebrew], minimum: "1.76.1"), homebrew)
        XCTAssertEqual(resolve(custom, system: [homebrew], minimum: "1.76.1"), custom)
        XCTAssertEqual(resolve(shell: homebrew, minimum: "1.76.1"), homebrew)
    }

    /// rclone before 1.76.1 can serve files outside the shared folder (GHSA-m37p-m8f8-xmgf), so an old copy is passed over.
    func testShareControlSkipsAnOldCopy() throws {
        let old = try fake("homebrew/rclone", version: "1.74.4")
        XCTAssertNil(resolve(system: [old], minimum: "1.76.1"))
        let new = try fake("Tools/rclone/1.76.1/\(architecture)/rclone", version: "1.76.1")
        XCTAssertEqual(resolve(old, system: [old], minimum: "1.76.1"), new)
    }

    func testVersionOrder() {
        XCTAssertTrue(RcloneBinary.isAtLeast("1.76.1", "1.76.1"))
        XCTAssertTrue(RcloneBinary.isAtLeast("1.100.0", "1.76.1"))
        XCTAssertTrue(RcloneBinary.isAtLeast("1.77.0-beta.8", "1.76.1"))
        for old in ["1.76.0", "1.9.9", "", "junk", "1.76"] { XCTAssertFalse(RcloneBinary.isAtLeast(old, "1.76.1"), old) }
        XCTAssertNil(RcloneBinary.version(at: "/usr/bin/true"))
    }
}
