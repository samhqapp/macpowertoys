import XCTest
@testable import MPTLogic

@MainActor
final class ViewerLifetimeTests: XCTestCase {
    func testHostAndMonitoringAppsStayUp() {
        for id in [nil, "fan", "portman", "companion-one", "companion-two", "system-control", "unknown"] {
            XCTAssertNil(ViewerLifetime(tool: id, delay: .zero, hasWindow: { false }, quit: { XCTFail() }))
        }
    }

    func testWindowlessStartupWaitsForSettingsAndLogin() async throws {
        var quits = 0
        let viewer = try XCTUnwrap(ViewerLifetime(tool: "logs", delay: .zero, hasWindow: { false }, quit: { quits += 1 }))
        viewer.beginWork()
        viewer.beginWork()
        viewer.endWork()
        XCTAssertNil(viewer.pending)
        viewer.endWork()
        await viewer.pending?.value
        XCTAssertEqual(quits, 1)
    }

    func testOpenReopenAndLastCloseDuringExport() async throws {
        var open = true
        var quits = 0
        let viewer = try XCTUnwrap(ViewerLifetime(tool: "logs", delay: .zero, hasWindow: { open }, quit: { quits += 1 }))
        viewer.beginWork()
        viewer.endWork()
        await viewer.pending?.value
        XCTAssertEqual(quits, 0)

        open = false
        viewer.checkAfterGrace()
        open = true
        await viewer.pending?.value
        XCTAssertEqual(quits, 0)

        open = false
        viewer.checkAfterGrace()
        let cancelled = viewer.pending
        viewer.beginWork()
        viewer.checkAfterGrace()
        await cancelled?.value
        XCTAssertNil(viewer.pending)
        XCTAssertEqual(quits, 0)
        viewer.endWork()
        await viewer.pending?.value
        XCTAssertEqual(quits, 1)
    }
}
