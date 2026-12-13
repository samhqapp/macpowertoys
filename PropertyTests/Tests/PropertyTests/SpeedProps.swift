import Foundation
import XCTest
@testable import MPTLogic

final class SpeedProps: XCTestCase {
    /// Idle CPU bug (speed check, 2026-12-05): with rclone not installed and "start at launch" on, the engine retried
    /// every 30 s forever, each time running a login shell and saving 2 log lines. Only a missing binary stops the retry;
    /// every other start failure keeps retrying.
    func testOnlyMissingBinaryStopsEngineRetry() {
        let errors: [(Error, Bool)] = [
            (RcloneRCError.binaryNotFound, false),
            (RcloneRCError.notReachable, true),
            (RcloneRCError.http(status: 0, message: "port busy"), true),
            (RcloneRCError.http(status: 500, message: ""), true),
            (RcloneRCError.decoding("missing jobid"), true),
            (CancellationError(), true),
            (URLError(.timedOut), true),
        ]
        for (error, retries) in errors {
            XCTAssertEqual(RcloneRCError.engineRetryHelps(error), retries, "\(error)")
        }
        XCTAssertEqual(RcloneRCError.binaryNotFound.errorDescription, "rclone is not installed. Install it with brew install rclone or set its path in Settings.")
    }

    /// Work removed by the rule above: the old backoff min(30, 2^n) s gives this many login-shell starts per idle hour.
    func testOldBackoffCostPerHour() {
        forAll("retry starts per hour") { g in
            let hours = g.int(1...24)
            var elapsed = 0.0, starts = 0, attempt = 0
            while true {
                attempt += 1
                elapsed += min(30, pow(2, Double(attempt)))
                if elapsed > Double(hours) * 3600 { break }
                starts += 1
            }
            let perHour = Double(starts) / Double(hours)
            return (120.0...123.0).contains(perHour) ? nil : "\(hours) h gave \(perHour) starts an hour"
        }
    }
}
