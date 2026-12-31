import Foundation
import XCTest
@testable import MPTLogic

/// Which folders Remove may take because an app names them. Every file here lives in a temporary folder.
@MainActor
final class RemovalFoldersProps: XCTestCase {
    private var root: URL!
    private var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("removal-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func declaration(_ support: [String], host: [String] = [], helpers: [String] = [], taken: Set<String> = []) -> RemovalDeclaration {
        RemovalDeclaration(info: ["MPTSupportFolders": support, "MPTHostFolders": host, "MPTHelperBundleIDs": helpers], taken: taken)
    }

    func testOnlySingleFoldersOfTheAppItselfAreTaken() {
        let refused = ["", ".", "..", "../Preferences", "Workshop/..", "/Users", "MacPowerToys", "macpowertoys", "MacPowerToys/Workshop",
                       "MacPowerToys-fan", ".hidden", "com.apple.sharedfilelist", "com.apple.TCC", "Garden", "a\nb", "~", "org.example.garden"]
        let found = declaration(["WorkshopBench"] + refused, host: ["Workshop", "..", "a/b", "Marketplace"],
                                helpers: ["com.surajmandal.macpowertoys.bench", "org.sparkle-project.Sparkle", "com.surajmandal.macpowertoys"],
                                taken: ["garden", "org.example.garden"])
        XCTAssertEqual(found.supportFolders, ["WorkshopBench"])
        XCTAssertEqual(found.hostFolders, ["Workshop"])
        XCTAssertEqual(found.helperBundleIDs, ["com.surajmandal.macpowertoys.bench"])
        for info in [nil, [:], ["MPTSupportFolders": "WorkshopBench"], ["MPTSupportFolders": [1]]] as [NSDictionary?] {
            XCTAssertEqual(RemovalDeclaration(info: info).supportFolders, [])
        }
    }

    func testAnyNameStaysInsideApplicationSupport() {
        forAll("a declared folder is a direct child") { g in
            let parts = ["..", ".", "/", "a", "MacPowerToys", " ", "\u{0}", "é", "%2e", "~"]
            let name = (0..<g.int(1...5)).map { _ in g.pick(parts) }.joined()
            for folder in self.declaration([name]).folders(in: self.root)
            where folder.standardizedFileURL.deletingLastPathComponent().path != self.support.standardizedFileURL.path {
                return "\(name.debugDescription) became \(folder.path)"
            }
            return nil
        }
    }

    func testAHostFolderThatIsALinkIsLeftAlone() throws {
        let app = declaration([], host: ["Workshop"])
        let host = support.appendingPathComponent("MacPowerToys")
        try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)
        XCTAssertEqual(app.folders(in: root).map(\.path), [host.path + "/Workshop"])
        try FileManager.default.removeItem(at: host)
        let elsewhere = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: host, withDestinationURL: elsewhere)
        XCTAssertEqual(app.folders(in: root), [])
    }

    func testOneFileUnderTwoNamesCountsOnceAndALinkIsNotItsTarget() throws {
        let folder = support.appendingPathComponent("Workshop"), link = support.appendingPathComponent("Link")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let twice = [folder, support.appendingPathComponent("../Application Support/Workshop"), link, support.appendingPathComponent("missing")]
        XCTAssertEqual(RemovalFiles.existing(twice), [folder, link])
        let other = support.appendingPathComponent("workshop")
        if FileManager.default.fileExists(atPath: other.path) { XCTAssertEqual(RemovalFiles.existing([folder, other]), [folder]) }
    }
}
