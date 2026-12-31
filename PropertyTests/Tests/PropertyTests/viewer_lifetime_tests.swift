import XCTest
@testable import MPTLogic

@MainActor
final class ViewerLifetimeTests: XCTestCase {
    /// What gets no switch: a switch would start it with no window, and it quits.
    func testOnlyEventViewerIsOnlyAWindow() {
        XCTAssertTrue(WindowOnlyApp.includes("logs"))
        for id in [nil, "fan", "portman", "system-control", "unknown"] {
            XCTAssertFalse(WindowOnlyApp.includes(id))
        }
    }

    func testEventViewerOffersOpenAtLoginOnlyToTurnItOff() {
        XCTAssertFalse(WindowOnlyApp.offersOpenAtLogin("logs", isOn: false))
        XCTAssertTrue(WindowOnlyApp.offersOpenAtLogin("logs", isOn: true))
        XCTAssertTrue(WindowOnlyApp.offersOpenAtLogin("fan", isOn: false))
    }

    func testHostAndMonitoringAppsStayUp() {
        for id in [nil, "fan", "portman", "system-control", "unknown"] {
            XCTAssertNil(ViewerLifetime(tool: id, delay: .zero, hasWindow: { false }, quit: { XCTFail() }))
        }
    }

    func testWindowlessStartupWaitsForSettingsAndLogin() async throws {
        var quits = 0
        let quit = expectation(description: "Idle quit on the main run loop")
        let viewer = try XCTUnwrap(ViewerLifetime(tool: "logs", delay: .zero, hasWindow: { false }, quit: {
            withUnsafeCurrentTask { XCTAssertNil($0) }
            quits += 1
            quit.fulfill()
        }))
        viewer.beginWork()
        viewer.beginWork()
        viewer.endWork()
        XCTAssertNil(viewer.pending)
        viewer.endWork()
        XCTAssertEqual(quits, 0)
        await fulfillment(of: [quit], timeout: 2)
        XCTAssertEqual(quits, 1)
    }

    func testReopenRestartsGraceBeforeWindowAppears() async throws {
        var open = false
        var quits = 0
        let viewer = try XCTUnwrap(ViewerLifetime(tool: "logs", delay: 4, hasWindow: { open }, quit: { quits += 1 }))
        viewer.checkAfterGrace()
        let previous = try XCTUnwrap(viewer.pending)
        viewer.checkAfterGrace()
        XCTAssertFalse(previous.isValid)
        previous.fire()
        XCTAssertEqual(quits, 0)
        open = true
        try XCTUnwrap(viewer.pending).fire()
        XCTAssertEqual(quits, 0)
    }

    func testOpenReopenAndLastCloseDuringExport() async throws {
        var open = true
        var quits = 0
        let viewer = try XCTUnwrap(ViewerLifetime(tool: "logs", delay: .zero, hasWindow: { open }, quit: { quits += 1 }))
        viewer.beginWork()
        viewer.endWork()
        try XCTUnwrap(viewer.pending).fire()
        XCTAssertEqual(quits, 0)

        open = false
        viewer.checkAfterGrace()
        open = true
        try XCTUnwrap(viewer.pending).fire()
        XCTAssertEqual(quits, 0)

        open = false
        viewer.checkAfterGrace()
        let cancelled = viewer.pending
        viewer.beginWork()
        viewer.checkAfterGrace()
        cancelled?.fire()
        XCTAssertNil(viewer.pending)
        XCTAssertEqual(quits, 0)
        viewer.endWork()
        viewer.pending?.fire()
        XCTAssertEqual(quits, 1)
    }
}
