import XCTest
@testable import MPTLogic

final class StageLandingTests: XCTestCase {
    func testTheCopysShadowOnlyStepsDownAndOnlyUnderAShownWindow() {
        for shadow in [StageLandingShadow.flying, .overInactive, .handedOff] {
            for isActive in [false, true] {
                XCTAssertEqual(shadow.next(isShown: false, isActive: isActive), shadow, "Nothing is drawn under the copy yet")
                XCTAssertLessThanOrEqual(shadow.next(isShown: true, isActive: isActive).strength, shadow.strength, "The shadow would flicker")
            }
            XCTAssertEqual(shadow.next(isShown: true, isActive: true).strength, 0, "Two full shadows would stack")
        }
    }
}
