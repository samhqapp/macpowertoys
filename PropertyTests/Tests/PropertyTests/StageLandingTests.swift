import XCTest
@testable import MPTLogic

final class StageLandingTests: XCTestCase {
    func testOnlyThePictureWaitsForTheLanding() {
        let end = ContinuousClock.now
        for offset in [-90, -5, 20] {
            let drawn = end + .milliseconds(offset)
            var hasShadow = true
            let release = StageLanding.handoff(flightEnd: end, drawnAt: drawn) { hasShadow = false }
            XCTAssertFalse(hasShadow, "Waiting here stacks both shadows")
            XCTAssertEqual(release, end + .milliseconds(max(0, offset + 34)))
        }
    }
}
