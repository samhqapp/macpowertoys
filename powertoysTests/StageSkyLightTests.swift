import ApplicationServices
import CoreGraphics
import XCTest
@testable import powertoys

/// No test here calls into the window server: symbols are only looked up, and AX elements are only compared.
final class StageSkyLightTests: XCTestCase {
    private let noSymbols = StageSkyLightSymbols { _ in nil }

    func testKeyWindowRecordLayout() {
        let windowID: CGWindowID = 0x1234_5678
        let down = StageSkyLight.keyWindowEventRecord(windowID: windowID, type: StageSkyLight.mouseDown)
        let up = StageSkyLight.keyWindowEventRecord(windowID: windowID, type: StageSkyLight.mouseUp)

        XCTAssertEqual(down.count, 0x100)
        XCTAssertEqual(down[0x04], 0xF8)
        XCTAssertEqual(down[0x08], 0x01)
        XCTAssertEqual(up[0x08], 0x02)
        XCTAssertEqual(down[0x3A], 0x10)
        XCTAssertEqual(Array(down[0x3C..<0x40]), [0x78, 0x56, 0x34, 0x12])

        for offset in [0x10, 0x20] {
            let point = down[offset..<offset + 16].withUnsafeBytes { $0.loadUnaligned(as: CGPoint.self) }
            XCTAssertEqual(point, StageSkyLight.offContentPoint)
            XCTAssertTrue(point.x.isFinite && point.y.isFinite)
            XCTAssertNotEqual(point, CGPoint(x: -1, y: -1))
        }

        var expectedZero = Set(0..<0x100)
        expectedZero.subtract([0x04, 0x08, 0x3A])
        expectedZero.subtract(0x10..<0x30)
        expectedZero.subtract(0x3C..<0x40)
        XCTAssertTrue(expectedZero.allSatisfy { down[$0] == 0 })
    }

    func testEveryUsedSymbolResolvesOnThisMac() {
        XCTAssertEqual(StageSkyLightSymbols.live.missing, [])
    }

    func testMissingSymbolsTakeTheFallback() {
        XCTAssertEqual(noSymbols.missing, StageSkyLightSymbols.names)
        XCTAssertFalse(StageSkyLight.focusWindow(pid: 1, windowID: 1, symbols: noSymbols))
        XCTAssertNil(StageSkyLight.isOrderedIn(1, symbols: noSymbols))
    }

    @MainActor
    func testEventsStayOffWithoutSymbols() async {
        let events = StageWindowServerEvents(symbols: noSymbols)
        XCTAssertFalse(events.start { _ in })
        XCTAssertFalse(events.isOn)
        let ordered = await events.waitForOrderIn(1, timeout: .seconds(5))
        XCTAssertFalse(ordered)
    }

    func testRestoreLookupNeverSubstitutesASiblingWindow() {
        let cache = StageAXWindowCache()
        let first = AXUIElementCreateApplication(999_001)
        let sibling = AXUIElementCreateApplication(999_002)
        cache.store(first, windowID: 10, pid: 999_001)
        cache.store(sibling, windowID: 11, pid: 999_001)
        XCTAssertEqual(cache.element(windowID: 10, pid: 999_001), first)
        XCTAssertEqual(cache.element(windowID: 11, pid: 999_001), sibling)
        XCTAssertNil(cache.element(windowID: 12, pid: 999_001))
    }

    func testWindowCacheDropsDestroyedAndQuitEntries() {
        let cache = StageAXWindowCache()
        let first = AXUIElementCreateApplication(999_001)
        let second = AXUIElementCreateApplication(999_002)
        cache.store(first, windowID: 10, pid: 999_001)
        cache.store(second, windowID: 20, pid: 999_002)
        cache.store(second, windowID: 21, pid: 999_002)

        XCTAssertNil(cache.element(windowID: 10, pid: 999_002), "a reused window id from another app is not served")
        XCTAssertNotNil(cache.element(windowID: 10, pid: 999_001))

        cache.remove(matching: AXUIElementCreateApplication(999_001))
        XCTAssertNil(cache.element(windowID: 10, pid: 999_001))
        XCTAssertNotNil(cache.element(windowID: 20, pid: 999_002))

        cache.remove(windowID: 20)
        XCTAssertNil(cache.element(windowID: 20, pid: 999_002))
        XCTAssertNotNil(cache.element(windowID: 21, pid: 999_002))

        cache.remove(pid: 999_002)
        XCTAssertNil(cache.element(windowID: 21, pid: 999_002))
    }

    func testEnhancedUserInterfaceComesBackOnAfterAThrow() {
        struct SetFailed: Error {}
        var sets: [Bool] = []
        XCTAssertThrowsError(try StageAXBridge.withEnhancedUserInterfaceOff(
            isOn: { true }, set: { sets.append($0) }, { throw SetFailed() }
        ))
        XCTAssertEqual(sets, [false, true])

        sets = []
        let result = StageAXBridge.withEnhancedUserInterfaceOff(isOn: { false }, set: { sets.append($0) }) { 7 }
        XCTAssertEqual(result, 7)
        XCTAssertEqual(sets, [], "an app with it off is left alone")
    }

    func testFrameSetsSizeThenPositionThenSize() {
        var calls: [String] = []
        let result = StageAXBridge.applyFrame(
            setSize: { calls.append("size"); return .success },
            setPosition: { calls.append("position"); return .success }
        )
        XCTAssertEqual(calls, ["size", "position", "size"])
        XCTAssertEqual(result, .success)

        let refused = StageAXBridge.applyFrame(setSize: { .attributeUnsupported }, setPosition: { .cannotComplete })
        XCTAssertEqual(refused, .cannotComplete)
        let sizeOnly = StageAXBridge.applyFrame(setSize: { .success }, setPosition: { .cannotComplete })
        XCTAssertEqual(sizeOnly, .success)
    }
}
