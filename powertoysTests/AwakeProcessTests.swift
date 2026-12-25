import Darwin
import XCTest
@testable import powertoys

@MainActor
final class AwakeProcessTests: XCTestCase {
    func testDurationInputRejectsValuesThatCannotReachTheClockOrDisplay() {
        for invalid in [TimeInterval.nan, .infinity, -.infinity, 1e300, -1] {
            XCTAssertFalse(AwakeService.isValidDuration(invalid))
            XCTAssertEqual(AwakeService.duration(invalid), "00:00")
            XCTAssertEqual(AwakeService.presetLabel(invalid), "00:00")
        }
        XCTAssertTrue(AwakeService.isValidDuration(0))
        XCTAssertTrue(AwakeService.isValidDuration(168 * 3600 + 59 * 60))
        XCTAssertTrue(AwakeService.isValidDuration(TimeInterval(Int32.max)))
    }

    func testProcessAttachmentChecksExistenceWithoutSendingSignals() throws {
        XCTAssertTrue(AwakeService.processIsRunning(getpid()))
        XCTAssertTrue(AwakeService.processIsRunning(1))
        XCTAssertFalse(AwakeService.processIsRunning(0))
        XCTAssertFalse(AwakeService.processIsRunning(-1))
        XCTAssertFalse(AwakeService.processIsRunning(Int32.max))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        XCTAssertFalse(AwakeService.processIsRunning(process.processIdentifier))
        XCTAssertFalse(AwakeService.canAttach(to: process.processIdentifier))
        XCTAssertFalse(AwakeService.canAttach(to: 1), "launchd never exits, so a session tied to it never ends.")
        XCTAssertTrue(AwakeService.canAttach(to: getpid()))
    }

    func testProcessExitIsReportedOnceWithoutPolling() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["0.3"]
        try process.run()
        let exited = expectation(description: "exit")
        let source = AwakeService.exitSource(for: process.processIdentifier) { exited.fulfill() }
        defer { source.cancel() }
        await fulfillment(of: [exited], timeout: 10)
    }

    func testRemainingTimeIsReadFromTheClock() throws {
        var configuration = AwakeConfiguration()
        XCTAssertNil(AwakeService.remaining(configuration, timedDeadline: nil))
        configuration.mode = .timed
        let timed = AwakeService.remaining(configuration, timedDeadline: .now.advanced(by: .seconds(600)))
        XCTAssertEqual(try XCTUnwrap(timed), 600, accuracy: 5)
        XCTAssertEqual(AwakeService.remaining(configuration, timedDeadline: .now.advanced(by: .seconds(-5))), 0)
        configuration.mode = .until
        configuration.expiresAt = Date().addingTimeInterval(60)
        XCTAssertEqual(try XCTUnwrap(AwakeService.remaining(configuration, timedDeadline: nil)), 60, accuracy: 5)
    }

    func testSavedProcessSessionDoesNotSurviveRelaunch() {
        var plain = AwakeConfiguration()
        plain.mode = .timed
        plain.intervalSeconds = 600
        XCTAssertEqual(AwakeService.restored(plain), plain)

        var attached = plain
        attached.mode = .indefinite
        attached.attachedProcessID = 4_242
        attached.expiresAt = Date()
        let restored = AwakeService.restored(attached)
        XCTAssertEqual(restored.mode, .passive)
        XCTAssertNil(restored.attachedProcessID)
        XCTAssertNil(restored.expiresAt)
        XCTAssertEqual(restored.intervalSeconds, 600)
    }

    func testPickerIgnoresTinySavedIntervals() {
        XCTAssertEqual(AwakeService.pickerSeconds(2), 1_800)
        XCTAssertEqual(AwakeService.pickerSeconds(.nan), 1_800)
        XCTAssertEqual(AwakeService.pickerSeconds(60), 60)
        XCTAssertEqual(AwakeService.pickerSeconds(5_400), 5_400)
    }

    func testAwakeDefaultsApplyOnlyToOmittedOptions() {
        for flag in ["--pid", "--time-limit", "--expire-at", "--display-on"] {
            XCTAssertNil(DeepLinkHandler.awakeValue(after: flag, in: ["--awake"]))
            XCTAssertEqual(DeepLinkHandler.awakeValue(after: flag, in: ["--awake", flag]), "")
            XCTAssertEqual(DeepLinkHandler.awakeValue(after: flag, in: [flag + "="]), "")
            XCTAssertEqual(DeepLinkHandler.awakeValue(after: flag, in: [flag + "=42", flag]), "")
        }
        XCTAssertEqual(DeepLinkHandler.awakeValue(after: "--pid", in: ["--pid", "42"]), "42")
        XCTAssertEqual(DeepLinkHandler.awakeValue(after: "--display-on", in: ["--display-on=false"]), "false")
    }

    func testCLIArgumentsAreCheckedBeforeAnythingChanges() {
        let now = Date()
        XCTAssertTrue(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: nil, expireAt: nil, displayOn: nil, now: now))
        XCTAssertTrue(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: "600", expireAt: nil, displayOn: "true", now: now))
        XCTAssertTrue(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: nil, expireAt: "2999-01-01T00:00:00Z",
                                                             displayOn: "false", now: now))
        for timeLimit in ["0", "-5", "soon", "nan", "1e300"] {
            XCTAssertFalse(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: timeLimit, expireAt: nil, displayOn: nil,
                                                                  now: now), timeLimit)
        }
        XCTAssertFalse(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: nil, expireAt: "2000-01-01T00:00:00Z",
                                                              displayOn: nil, now: now))
        XCTAssertFalse(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: nil, expireAt: "tomorrow", displayOn: nil, now: now))
        XCTAssertFalse(DeepLinkHandler.awakeArgumentsAreValid(timeLimit: nil, expireAt: nil, displayOn: "yes", now: now))
    }

    func testDisabledAwakeRefusesExternalActions() {
        let service = AwakeService.shared
        let mode = service.configuration.mode
        let assertions = service.assertionOwnerCount
        for action in [ToolActionID.awakeToggle, .awakeIndefinite, .awakeTimed, .awakeUntil] {
            service.handle(action, parameters: ["seconds": "60"], toolEnabled: false)
        }
        XCTAssertEqual(service.configuration.mode, mode)
        XCTAssertEqual(service.assertionOwnerCount, assertions)
    }

    func testInvalidURLValuesChangeNothing() {
        let service = AwakeService.shared
        let configuration = service.configuration
        let error = service.assertionError
        for seconds in ["0", "-5", "nan", "1e300", "soon"] {
            service.handle(.awakeTimed, parameters: ["seconds": seconds], toolEnabled: true)
        }
        for date in ["2000-01-01T00:00:00Z", "tomorrow"] {
            service.handle(.awakeUntil, parameters: ["date": date], toolEnabled: true)
        }
        XCTAssertEqual(service.configuration, configuration)
        XCTAssertEqual(service.assertionError, error, "Bad URL input must not raise the shared error banner.")
    }
}
