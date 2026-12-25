import AppKit
import CoreGraphics
import Foundation
import Observation
import XCTest
@testable import powertoys

final class StageManagerTests: XCTestCase {
    private let display1 = "DISPLAY-4K-MAIN"
    private let display2 = "DISPLAY-BUILT-IN"

    private func makeWindow(
        id: CGWindowID,
        pid: pid_t,
        bundleID: String,
        appName: String,
        title: String = "Window",
        frame: CGRect = CGRect(x: 200, y: 120, width: 1200, height: 800),
        displayID: StageDisplayID,
        isMinimized: Bool = false,
        isStandard: Bool = true,
        isFullScreen: Bool = false
    ) -> StageWindowInfo {
        StageWindowInfo(
            windowID: id,
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            title: title,
            frame: frame,
            displayID: displayID,
            isMinimized: isMinimized,
            isStandard: isStandard,
            isFullScreen: isFullScreen
        )
    }

    func testPerMonitorIsolationIgnoresUnmanagedDisplayWindows() {
        var config = StageManagerConfig()
        config.displays[display1] = StageDisplayConfig(displayID: display1, lastKnownName: "4K", isEnabled: true)
        config.displays[display2] = StageDisplayConfig(displayID: display2, lastKnownName: "Built-in", isEnabled: false)

        let windows = [
            makeWindow(id: 1, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1),
            makeWindow(id: 2, pid: 200, bundleID: "com.apple.Terminal", appName: "Terminal", displayID: display1),
            makeWindow(id: 3, pid: 300, bundleID: "com.google.Chrome", appName: "Chrome", displayID: display2)
        ]

        var state = StageDisplayState(displayID: display1)
        StageManagerRules.reconcile(
            windows: windows,
            focusedWindowID: 1,
            displayID: display1,
            config: config,
            ourParkedWindowIDs: [],
            state: &state
        )

        XCTAssertEqual(state.sets.count, 2)
        XCTAssertFalse(state.sets.flatMap(\.windowIDs).contains(3))
        XCTAssertEqual(state.activeSet?.primaryBundleID, "com.apple.Safari")
        XCTAssertEqual(state.recentSets.map(\.primaryBundleID), ["com.apple.Terminal"])
    }

    func testSmartHybridUsesHideAppForSingleDisplayAndFallbackForSharedApp() {
        let frame1 = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let frame2 = CGRect(x: 1920, y: 0, width: 1728, height: 1117)

        // App 100 (Terminal) is ONLY on display 1 -> should hide app cleanly.
        // App 200 (Chrome) has Window 2 on display 1 AND Window 3 on display 2 -> must NOT hide app!
        let winTerminal = makeWindow(id: 1, pid: 100, bundleID: "com.apple.Terminal", appName: "Terminal", displayID: display1)
        let winChrome1 = makeWindow(id: 2, pid: 200, bundleID: "com.google.Chrome", appName: "Chrome", displayID: display1)
        let winChrome2 = makeWindow(id: 3, pid: 200, bundleID: "com.google.Chrome", appName: "Chrome",
                                    frame: CGRect(x: 2020, y: 120, width: 1000, height: 700), displayID: display2)

        let methods = StageManagerRules.parkingMethods(
            for: [winTerminal, winChrome1],
            allWindows: [winTerminal, winChrome1, winChrome2],
            targetDisplayFrame: frame1,
            allDisplayFrames: [frame1, frame2],
            stripEdge: .left,
            fallback: .cornerTuck
        )

        XCTAssertTrue(methods.contains(.hideApp(100)))
        XCTAssertFalse(methods.contains(.hideApp(200)))
        let chromeTuck = methods.first {
            if case .tuckCorner(2, _) = $0 { return true }
            return false
        }
        XCTAssertNotNil(chromeTuck)
    }

    func testSafeCornerTuckAvoidsBorderingSecondDisplay() {
        let leftScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let rightScreen = CGRect(x: 1920, y: 0, width: 1728, height: 1117)

        // Left screen has a neighbor on its RIGHT edge -> must tuck on its LEFT outer edge instead of bleeding into rightScreen!
        let origin = StageManagerRules.safeCornerTuckOrigin(
            windowSize: CGSize(width: 800, height: 600),
            displayFrame: leftScreen,
            allDisplayFrames: [leftScreen, rightScreen],
            edge: .left
        )
        XCTAssertLessThan(origin.x, leftScreen.minX)
        XCTAssertFalse(rightScreen.contains(origin))
    }

    func testMergeAndSplitMultiAppStageSets() {
        let config = StageManagerConfig()
        let t0 = Date(timeIntervalSince1970: 1000)
        let winA = makeWindow(id: 10, pid: 10, bundleID: "com.apple.dt.Xcode", appName: "Xcode", displayID: display1)
        let winB = makeWindow(id: 20, pid: 20, bundleID: "com.apple.Terminal", appName: "Terminal", displayID: display1)

        var state = StageDisplayState(displayID: display1)
        StageManagerRules.reconcile(
            windows: [winA, winB],
            focusedWindowID: 10,
            displayID: display1,
            config: config,
            ourParkedWindowIDs: [],
            state: &state,
            now: t0
        )

        guard let terminalSet = state.recentSets.first else {
            XCTFail("Expected Terminal set in recent strip")
            return
        }

        let mergePlan = StageManagerRules.mergeIntoActiveStage(sourceSetID: terminalSet.id, state: &state, now: t0.addingTimeInterval(5))
        XCTAssertEqual(mergePlan?.showWindowIDs, [20])
        XCTAssertEqual(state.sets.count, 1)
        XCTAssertEqual(Set(state.activeSet?.windowIDs ?? []), Set([10, 20]))

        let splitPlan = StageManagerRules.sendWindowToStrip(windowID: 20, windowInfo: winB, state: &state, now: t0.addingTimeInterval(10))
        XCTAssertEqual(splitPlan?.parkWindowIDs, [20])
        XCTAssertEqual(state.sets.count, 2)
        XCTAssertEqual(state.activeSet?.windowIDs, [10])
        XCTAssertEqual(state.recentSets.first?.windowIDs, [20])
    }

    func testWindowInNoSetHereJoinsTheCardItIsDroppedOnAndTheStageStays() {
        let stage = makeWindow(id: 1, pid: 1, bundleID: "a", appName: "A", displayID: display1)
        let parked = makeWindow(id: 2, pid: 2, bundleID: "b", appName: "B", displayID: display1)
        let visitor = makeWindow(id: 3, pid: 3, bundleID: "c", appName: "C", displayID: display2)
            .moved(to: CGRect(x: 0, y: 0, width: 800, height: 600), on: display1)
        let center = makeSet([stage]), card = makeSet([parked])
        var state = StageDisplayState(displayID: display1, activeSetID: center.id, sets: [center, card])
        let plan = StageManagerRules.moveWindowToCard(windowID: 3, targetSetID: card.id,
                                                      windows: [stage, parked, visitor], state: &state)
        XCTAssertEqual(plan?.parkWindowIDs, [3])
        XCTAssertEqual(state.recentSets.map(\.windowIDs), [[2, 3]])
        XCTAssertEqual(state.activeSetID, center.id)
        XCTAssertFalse(state.isDesktopRevealed)
    }

    func testCardDroppedOnACardJoinsItAndIsRememberedUntilSplit() throws {
        let windows = (1...3).map { id in
            makeWindow(id: CGWindowID(id), pid: pid_t(id), bundleID: "app\(id)", appName: "App \(id)", displayID: display1)
        }
        let center = makeSet([windows[0]]), target = makeSet([windows[1]]), source = makeSet([windows[2]])
        var state = StageDisplayState(displayID: display1, activeSetID: center.id, sets: [center, target, source])
        XCTAssertFalse(StageManagerRules.mergeCards(sourceSetID: source.id, targetSetID: center.id, state: &state))
        XCTAssertFalse(StageManagerRules.mergeCards(sourceSetID: source.id, targetSetID: source.id, state: &state))
        XCTAssertTrue(StageManagerRules.mergeCards(sourceSetID: source.id, targetSetID: target.id, state: &state))
        XCTAssertEqual(state.activeSetID, center.id)
        XCTAssertEqual(state.recentSets.map(\.id), [target.id])
        XCTAssertEqual(state.recentSets[0].windowIDs, [2, 3])
        XCTAssertEqual(state.recentSets[0].bundleIDs, ["app2", "app3"])
        XCTAssertEqual(state.recentSets[0].primaryBundleID, "app2")

        // The next scan keeps the group, and it is saved for the next launch.
        StageManagerRules.reconcile(windows: windows, focusedWindowID: 1, displayID: display1, config: StageManagerConfig(),
                                    ourParkedWindowIDs: [2, 3], state: &state)
        XCTAssertEqual(state.recentSets.map(\.windowIDs), [[2, 3]])
        let saved = StageGroupMemory.updated([], sets: state.sets, windows: windows, savedFrame: \.frame)
        XCTAssertEqual(saved.map { $0.members.map(\.windowID) }, [[2, 3]])

        // Picked, then one window dragged back to the strip: the group is gone from the stage and from disk.
        _ = StageManagerRules.switchToSet(setID: target.id, state: &state)
        XCTAssertNotNil(StageManagerRules.sendWindowToStrip(windowID: 3, windowInfo: windows[2], state: &state))
        XCTAssertEqual(state.activeSet?.windowIDs, [2])
        XCTAssertTrue(StageGroupMemory.updated(saved, sets: state.sets, windows: windows, savedFrame: \.frame).isEmpty)
    }

    func testCardDropTargetIsTheCardUnderThePointerOrTheStagePastTheStrip() {
        let mine = UUID(), other = UUID()
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        func drop(_ x: CGFloat, over card: UUID? = nil, edge: StageStripEdge = .left) -> StageCardDrop? {
            let strip = CGRect(x: edge == .left ? 0 : 1264, y: 0, width: 176, height: 875)
            return StageManagerRules.cardDrop(of: mine, overCard: card, at: CGPoint(x: x, y: 400), strip: strip,
                                              visibleFrame: visible, edge: edge)
        }
        XCTAssertEqual(drop(80, over: other), .card(other))
        XCTAssertNil(drop(80, over: mine))
        XCTAssertNil(drop(80))
        XCTAssertEqual(drop(600), .stage)
        XCTAssertNil(drop(1500))
        XCTAssertEqual(drop(600, edge: .right), .stage)
        XCTAssertNil(drop(1300, edge: .right))
    }

    func testDragGroupingMovesOnlyTheDroppedWindowAndRemovesEmptyStages() {
        let windows = (1...4).map { id in
            makeWindow(id: CGWindowID(id), pid: pid_t(id), bundleID: "app\(id)", appName: "App \(id)", displayID: display1)
        }
        let center = makeSet([windows[0], windows[1]])
        let other = makeSet([windows[2]])
        let target = makeSet([windows[3]])
        var state = StageDisplayState(displayID: display1, activeSetID: center.id, sets: [other, center, target])
        let first = StageManagerRules.moveWindowToCard(windowID: 1, targetSetID: target.id, windows: windows, state: &state)
        XCTAssertEqual(first?.parkWindowIDs, [1])
        XCTAssertEqual(first?.showWindowIDs, [])
        XCTAssertEqual(state.activeSet?.windowIDs, [2])
        XCTAssertEqual(state.activeSet?.primaryAppName, "App 2")
        XCTAssertEqual(state.activeSet?.bundleIDs, ["app2"])
        XCTAssertEqual(state.recentSets.map(\.id), [other.id, target.id])
        XCTAssertEqual(state.recentSets.last?.windowIDs, [4, 1])
        XCTAssertEqual(state.recentSets.last?.bundleIDs, ["app4", "app1"])
        XCTAssertNil(StageManagerRules.moveWindowToCard(windowID: 1, targetSetID: target.id, windows: windows, state: &state))

        var droppedOnCenter = state
        let merge = StageManagerRules.mergeIntoActiveStage(sourceSetID: target.id, state: &droppedOnCenter)
        XCTAssertEqual(merge?.showWindowIDs, [4, 1])
        XCTAssertEqual(merge?.incomingSet?.id, target.id)
        XCTAssertEqual(droppedOnCenter.activeSet?.windowIDs, [2, 4, 1])
        XCTAssertEqual(droppedOnCenter.recentSets, [other])

        let last = StageManagerRules.moveWindowToCard(windowID: 2, targetSetID: target.id, windows: windows, state: &state)
        XCTAssertEqual(last?.parkWindowIDs, [2])
        XCTAssertEqual(last?.showWindowIDs, [])
        XCTAssertTrue(state.isDesktopRevealed)
        XCTAssertEqual(state.sets.map(\.id), [other.id, target.id])
        XCTAssertEqual(state.recentSets.map(\.windowIDs), [[3], [4, 1, 2]])
    }

    func testWindowOnWindowDropJoinsBeforeFocusCanParkTheTarget() {
        let source = makeWindow(id: 1, pid: 101, bundleID: "a", appName: "A", displayID: display1)
        let target = makeWindow(id: 2, pid: 102, bundleID: "b", appName: "B", displayID: display1)
        let sibling = makeWindow(id: 3, pid: 101, bundleID: "a", appName: "A", displayID: display1)
        let center = makeSet([target])
        let other = makeSet([sibling])
        let drop = StageWindowDrop(windowID: 1, originalFrame: source.frame.offsetBy(dx: -60, dy: 0), targetID: 2)
        for prior in [[other, center], [makeSet([source, sibling]), center], [other, center, makeSet([source])]] {
            var state = StageDisplayState(displayID: display1, activeSetID: center.id, sets: prior)
            let windows = [source, target, sibling]
            StageManagerRules.reconcile(windows: windows, focusedWindowID: 1, displayID: display1,
                                        config: StageManagerConfig(), ourParkedWindowIDs: [3], state: &state, drop: drop)
            XCTAssertEqual(state.activeSetID, center.id)
            XCTAssertEqual(state.activeSet?.windowIDs, [2, 1])
            XCTAssertEqual(state.activeSet?.bundleIDs, ["b", "a"])
            XCTAssertEqual(state.recentSets.map(\.windowIDs), [[3]])
            XCTAssertEqual(StageManagerRules.windowsToAutoPark(state: state, previousActiveWindowIDs: [2],
                newWindowIDs: [1], parkedWindowIDs: [3], frontmostPID: 101, windows: windows), [])
        }
    }

    func testWindowDropRejectsStationaryResizeParkedAndForeignTargets() {
        let source = makeWindow(id: 1, pid: 101, bundleID: "a", appName: "A", displayID: display1)
        let target = makeWindow(id: 2, pid: 102, bundleID: "b", appName: "B", displayID: display1)
        let center = makeSet([target])
        let moved = source.frame.offsetBy(dx: 30, dy: 0)
        let cases: [(CGRect, Set<CGWindowID>, CGWindowID)] = [
            (source.frame, [], 2), (moved.insetBy(dx: 10, dy: 0), [], 2), (moved, [2], 2), (moved, [], 99)
        ]
        for (frame, parked, targetID) in cases {
            var state = StageDisplayState(displayID: display1, activeSetID: center.id, sets: [center])
            let drop = StageWindowDrop(windowID: 1, originalFrame: frame, targetID: targetID)
            StageManagerRules.reconcile(windows: [source, target], focusedWindowID: 1, displayID: display1,
                                        config: StageManagerConfig(), ourParkedWindowIDs: parked, state: &state, drop: drop)
            XCTAssertEqual(state.activeSet?.windowIDs, [1])
            XCTAssertEqual(state.recentSets.map(\.windowIDs), [[2]])
        }
    }

    func testRespectsPinnedExcludedBuiltInAndUserMinimizedWindows() {
        var config = StageManagerConfig()
        config.pinnedBundleIDs = ["com.spotify.client"]
        config.excludedBundleIDs = ["com.example.excluded"]

        let mpt = makeWindow(id: 1, pid: 1, bundleID: "com.surajmandal.macpowertoys", appName: "MacPowerToys", displayID: display1)
        let raycast = makeWindow(id: 2, pid: 2, bundleID: "com.raycast.macos", appName: "Raycast", displayID: display1)
        let spotify = makeWindow(id: 3, pid: 3, bundleID: "com.spotify.client", appName: "Spotify", displayID: display1)
        let excluded = makeWindow(id: 4, pid: 4, bundleID: "com.example.excluded", appName: "Excluded", displayID: display1)
        let userMin = makeWindow(id: 5, pid: 5, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1, isMinimized: true)
        let ourMin = makeWindow(id: 6, pid: 6, bundleID: "com.apple.Notes", appName: "Notes", displayID: display1, isMinimized: true)
        let tinySheet = makeWindow(id: 7, pid: 7, bundleID: "com.apple.Finder", appName: "Finder",
                                   frame: CGRect(x: 0, y: 0, width: 80, height: 40), displayID: display1)

        XCTAssertFalse(StageManagerRules.shouldManage(window: mpt, config: config, ourParkedWindowIDs: []))
        XCTAssertFalse(StageManagerRules.shouldManage(window: raycast, config: config, ourParkedWindowIDs: []))
        XCTAssertFalse(StageManagerRules.shouldManage(window: spotify, config: config, ourParkedWindowIDs: []))
        XCTAssertFalse(StageManagerRules.shouldManage(window: excluded, config: config, ourParkedWindowIDs: []))
        XCTAssertFalse(StageManagerRules.shouldManage(window: userMin, config: config, ourParkedWindowIDs: [6]))
        XCTAssertTrue(StageManagerRules.shouldManage(window: ourMin, config: config, ourParkedWindowIDs: [6]))
        XCTAssertFalse(StageManagerRules.shouldManage(window: tinySheet, config: config, ourParkedWindowIDs: []))
    }

    func testWindowServerIDRequiresAValidWindowNumber() {
        // An alert or status bar window that is not on screen yet crashed the app on launch.
        XCTAssertEqual(StageManagerRules.windowServerID(windowNumber: 72_895), 72_895)
        XCTAssertNil(StageManagerRules.windowServerID(windowNumber: -1))
        XCTAssertNil(StageManagerRules.windowServerID(windowNumber: 0))
        XCTAssertNil(StageManagerRules.windowServerID(windowNumber: 1 << 32))
        // The strip as Accessibility reports it (CGWindowList and AX read on 2026-12-13).
        XCTAssertFalse(StageManagerRules.joinsStage(subrole: "AXSystemDialog", layer: -1))
    }

    func testNormalLevelDialogWindowsJoinSetsAndFloatingWindowsStayAboveEverySetLikeMacOS() {
        XCTAssertTrue(StageManagerRules.joinsStage(subrole: "AXStandardWindow", layer: 0))
        XCTAssertTrue(StageManagerRules.joinsStage(subrole: "AXStandardWindow", layer: nil), "hidden app window")
        XCTAssertTrue(StageManagerRules.joinsStage(subrole: "AXDialog", layer: 0), "fixed-size app window")
        XCTAssertFalse(StageManagerRules.joinsStage(subrole: "AXStandardWindow", layer: 3), "float on top")
        XCTAssertFalse(StageManagerRules.joinsStage(subrole: "AXFloatingWindow", layer: 0), "utility panel")
        XCTAssertFalse(StageManagerRules.joinsStage(subrole: "AXSystemDialog", layer: 0))
        XCTAssertFalse(StageManagerRules.joinsStage(subrole: "", layer: 0))
    }

    func testOwnPIDHostAndProHelperNeverJoinOrPark() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let own = [
            makeWindow(id: 1, pid: ProcessInfo.processInfo.processIdentifier, bundleID: "org.example.other",
                       appName: "Current process", displayID: display1),
            makeWindow(id: 2, pid: 500, bundleID: AppIdentity.bundleIdentifier, appName: "MacPowerToys", displayID: display1),
            makeWindow(id: 3, pid: 501, bundleID: "com.surajmandal.macpowertoys.pro", appName: "Pro", displayID: display1)
        ]
        for window in own {
            XCTAssertFalse(StageManagerRules.shouldManage(window: window, config: StageManagerConfig(), ourParkedWindowIDs: []))
        }
        let safari = makeWindow(id: 4, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1)
        let windows = own + [safari]
        for fallback in [StageMultiMonitorFallback.cornerTuck, .minimize] {
            let methods = StageManagerRules.parkingMethods(
                for: windows, allWindows: windows, targetDisplayFrame: screen, allDisplayFrames: [screen],
                stripEdge: .left, fallback: fallback
            )
            XCTAssertEqual(methods, [.hideApp(100)])
        }
    }

    func testAnIdleRescanChangesOnlyTheUseTime() {
        let windows = [
            makeWindow(id: 1, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1),
            makeWindow(id: 2, pid: 200, bundleID: "com.apple.Notes", appName: "Notes", displayID: display1)
        ]
        var state = StageDisplayState(displayID: display1)
        func rescan(_ windows: [StageWindowInfo], at time: TimeInterval) {
            StageManagerRules.reconcile(windows: windows, focusedWindowID: 1, displayID: display1, config: StageManagerConfig(),
                                        ourParkedWindowIDs: [], state: &state, now: Date(timeIntervalSince1970: time))
        }
        rescan(windows, at: 0)
        let first = state

        rescan(windows, at: 4)
        XCTAssertNotEqual(state, first)
        XCTAssertEqual(state.withoutUseTimes, first.withoutUseTimes)

        rescan([windows[0]], at: 8)
        XCTAssertNotEqual(state.withoutUseTimes, first.withoutUseTimes)
    }

    func testRescansKeepParkedCardsWhenTheActiveWindowCloses() {
        XCTAssertEqual(StageManagerRules.rescanDelay(sinceActivity: .zero), .milliseconds(150))
        XCTAssertEqual(StageManagerRules.rescanDelay(sinceActivity: .milliseconds(1999)), .milliseconds(150))
        XCTAssertEqual(StageManagerRules.rescanDelay(sinceActivity: .seconds(2)), .seconds(4))

        let active = makeWindow(id: 1, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1)
        let parked = makeWindow(id: 2, pid: 200, bundleID: "com.apple.Notes", appName: "Notes", displayID: display1)
        var state = StageDisplayState(displayID: display1)
        StageManagerRules.reconcile(windows: [active, parked], focusedWindowID: 1, displayID: display1,
                                    config: StageManagerConfig(), ourParkedWindowIDs: [], state: &state)
        let card = state.recentSets.first?.id
        var windows: [StageWindowInfo] = []
        StageManagerRules.keepParkedWindows(in: &windows, previous: [active, parked], parked: [2], owners: [2: 200])
        XCTAssertEqual(windows, [parked], "AX missed Notes but the window server still sees it")
        for focus in [CGWindowID?.none, 2] {
            StageManagerRules.reconcile(windows: windows, focusedWindowID: focus, displayID: display1,
                                        config: StageManagerConfig(), ourParkedWindowIDs: [2], state: &state)
            XCTAssertNil(state.activeSet)
            XCTAssertEqual(state.recentSets.first?.id, card)
            XCTAssertEqual(state.recentSets.first?.windowIDs, [2])
        }
        windows = []
        StageManagerRules.keepParkedWindows(in: &windows, previous: [parked], parked: [2], owners: [2: 300])
        XCTAssertTrue(windows.isEmpty, "A different process now owns the ID")

        let opening = makeWindow(id: 1, pid: 100, bundleID: "com.apple.Safari", appName: "Safari",
                                 frame: .zero, displayID: display1, isStandard: false)
        for snapshot in [opening, active] {
            StageManagerRules.reconcile(windows: [snapshot, parked], focusedWindowID: 1, displayID: display1,
                                        config: StageManagerConfig(), ourParkedWindowIDs: [2], state: &state)
            XCTAssertEqual(state.activeSet?.windowIDs, snapshot == opening ? nil : [1])
            XCTAssertEqual(state.recentSets.first?.id, card)
        }
    }

    func testWindowTheUserBroughtUpOrOpenedIsNeverParkedUntilAnotherSetIsPicked() {
        let safari = makeWindow(id: 1, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1)
        let partition = makeWindow(id: 2, pid: 200, bundleID: "com.surajmandal.samspartitionmaster",
                                   appName: "Sam's Partition Master", displayID: display1)
        let finder = makeWindow(id: 3, pid: 300, bundleID: "com.apple.finder", appName: "Finder", displayID: display1)
        let windows = [safari, partition, finder]
        let config = StageManagerConfig()
        var state = StageDisplayState(displayID: display1)
        StageManagerRules.reconcile(windows: windows, focusedWindowID: 1, displayID: display1, config: config,
                                    ourParkedWindowIDs: [], state: &state)

        func autoPark(previous: Set<CGWindowID>?, new: Set<CGWindowID> = [], parked: Set<CGWindowID> = [],
                      frontmost: pid_t?) -> Set<CGWindowID> {
            Set(StageManagerRules.windowsToAutoPark(state: state, previousActiveWindowIDs: previous, newWindowIDs: new,
                                                    parkedWindowIDs: parked, frontmostPID: frontmost, windows: windows))
        }

        XCTAssertEqual(autoPark(previous: nil, frontmost: 100), [2, 3], "first pass sorts every window")
        XCTAssertEqual(autoPark(previous: [1], parked: [3], frontmost: 200), [], "Partition Master brought back up")
        XCTAssertEqual(autoPark(previous: [1], parked: [2], frontmost: 300), [], "Finder shown by a desktop click")
        XCTAssertEqual(autoPark(previous: [1], new: [2], parked: [3], frontmost: 200), [], "window opened in front")
        XCTAssertEqual(autoPark(previous: [1], new: [2], parked: [3], frontmost: 100), [2], "window opened behind")
        XCTAssertEqual(autoPark(previous: [2], parked: [3], frontmost: 100), [2], "focus moved to Safari's set")
    }

    func testAppWithWindowsInTwoCardsIsNeverHidden() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let safari = [CGWindowID(1), 2].map {
            makeWindow(id: $0, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1)
        }
        func methods(_ grouping: StageGroupingMode, parking: [StageWindowInfo]? = nil) -> [StageParkingMethod] {
            var config = StageManagerConfig()
            config.groupingMode = grouping
            var state = StageDisplayState(displayID: display1)
            StageManagerRules.reconcile(windows: safari, focusedWindowID: nil, displayID: display1, config: config,
                                        ourParkedWindowIDs: [], state: &state)
            let minimized = makeWindow(id: 2, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1,
                                       isMinimized: true)
            return StageManagerRules.parkingMethods(for: parking ?? safari,
                                                    allWindows: parking == nil ? safari : [safari[0], minimized], sets: state.sets,
                                                    targetDisplayFrame: screen, allDisplayFrames: [screen],
                                                    stripEdge: .left, fallback: .minimize)
        }
        XCTAssertEqual(methods(.oneAppAtATime), [.hideApp(100)])
        XCTAssertEqual(methods(.oneWindowAtATime, parking: [safari[0]]), [.minimizeWindow(1)],
                       "The other card's window is already minimized; the app still stays shown")
        XCTAssertEqual(methods(.oneWindowAtATime), [.minimizeWindow(1), .minimizeWindow(2)],
                       "Unhiding Safari for one card would show the other card's window too")
    }

    func testWindowBackFromAnotherSpaceDidNotJustOpen() {
        let now = Date()
        let unshaped = makeWindow(id: 3, pid: 100, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1)
        let opened = StageManagerRules.justOpened([1, 2, 3, 4], previous: [unshaped],
                                                  firstSeen: [1: now.addingTimeInterval(-60), 2: now, 3: now.addingTimeInterval(-60)],
                                                  now: now)
        XCTAssertEqual(opened, [2, 3, 4], "1 was open on another Space; 3 only got its real size now")
    }

    func testFinderIsParkedWindowByWindowNeverHidden() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let finder = makeWindow(id: 1, pid: 300, bundleID: "com.apple.finder", appName: "Finder", displayID: display1)
        let methods = StageManagerRules.parkingMethods(for: [finder], allWindows: [finder], targetDisplayFrame: screen,
                                                       allDisplayFrames: [screen], stripEdge: .left, fallback: .minimize)
        XCTAssertEqual(methods, [.minimizeWindow(1)])
    }

    func testTuckedWindowFrameIsNeverSavedAsItsPlace() {
        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: 1920, y: 0, width: 1728, height: 1117)]
        XCTAssertTrue(WindowStateManager.isMostlyOnScreen(CGRect(x: 200, y: 100, width: 900, height: 700), screenFrames: screens))
        XCTAssertTrue(WindowStateManager.isMostlyOnScreen(CGRect(x: 1500, y: 100, width: 900, height: 700),
                                                          screenFrames: screens), "across two displays")
        XCTAssertFalse(WindowStateManager.isMostlyOnScreen(CGRect(x: -898, y: 0, width: 900, height: 700),
                                                           screenFrames: screens), "tucked, 2 pt showing")
        XCTAssertFalse(WindowStateManager.isMostlyOnScreen(CGRect(x: 4000, y: 0, width: 900, height: 700),
                                                           screenFrames: screens))
    }

    func testWindowBehindABiggerOneStaysInItsSet() {
        var config = StageManagerConfig()
        config.groupingMode = .oneAppAtATime
        let big = makeWindow(id: 1, pid: 100, bundleID: "com.apple.Safari", appName: "Safari",
                             frame: CGRect(x: 100, y: 100, width: 1600, height: 1000), displayID: display1)
        let behind = makeWindow(id: 2, pid: 100, bundleID: "com.apple.Safari", appName: "Safari",
                                frame: CGRect(x: 300, y: 300, width: 600, height: 400), displayID: display1)
        var state = StageDisplayState(displayID: display1)
        StageManagerRules.reconcile(windows: [big, behind], focusedWindowID: 1, displayID: display1, config: config,
                                    ourParkedWindowIDs: [], state: &state)
        XCTAssertEqual(state.sets.count, 1)
        XCTAssertEqual(state.activeSet?.windowIDs, [1, 2])
    }

    func testDetectsFullScreenAndLeagueGameForAutoPause() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let normal = makeWindow(id: 1, pid: 1, bundleID: "com.apple.Safari", appName: "Safari", displayID: display1)
        let full = makeWindow(id: 2, pid: 2, bundleID: "com.apple.Safari", appName: "Safari", frame: screen, displayID: display1, isFullScreen: true)

        XCTAssertFalse(StageManagerRules.isFullScreenOrGameActive(windowsOnDisplay: [normal], displayFrame: screen, runningProcessNames: ["Safari"]))
        XCTAssertTrue(StageManagerRules.isFullScreenOrGameActive(windowsOnDisplay: [normal], displayFrame: screen, runningProcessNames: ["LeagueofLegends"]))
        XCTAssertTrue(StageManagerRules.isFullScreenOrGameActive(windowsOnDisplay: [full], displayFrame: screen, runningProcessNames: ["Safari"]))
    }

    func testAutoHideOverlapAndEdgeHoverRules() {
        let strip = CGRect(x: 6, y: 40, width: 192, height: 960)
        let clearWin = CGRect(x: 240, y: 80, width: 1200, height: 800)
        let overlapWin = CGRect(x: 20, y: 40, width: 1200, height: 960)
        let partWin = CGRect(x: 80, y: 40, width: 1200, height: 960)
        let topHalf = CGRect(x: 0, y: 40, width: 1200, height: 480)
        let bottomHalf = CGRect(x: 0, y: 520, width: 1200, height: 480)

        XCTAssertFalse(StageManagerRules.shouldHideStrip(activeWindowFrames: [partWin], stripFrame: strip, autoHide: .smartOverlap,
                                                         isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertFalse(StageManagerRules.shouldHideStrip(activeWindowFrames: [topHalf], stripFrame: strip, autoHide: .smartOverlap,
                                                         isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertTrue(StageManagerRules.shouldHideStrip(activeWindowFrames: [topHalf, bottomHalf], stripFrame: strip, autoHide: .smartOverlap,
                                                        isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertFalse(StageManagerRules.shouldHideStrip(activeWindowFrames: [clearWin], stripFrame: strip, autoHide: .smartOverlap,
                                                         isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertTrue(StageManagerRules.shouldHideStrip(activeWindowFrames: [overlapWin], stripFrame: strip, autoHide: .smartOverlap,
                                                        isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertFalse(StageManagerRules.shouldHideStrip(activeWindowFrames: [overlapWin], stripFrame: strip, autoHide: .smartOverlap,
                                                         isPointerAtEdge: true, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertFalse(StageManagerRules.shouldHideStrip(activeWindowFrames: [overlapWin], stripFrame: strip, autoHide: .alwaysShow,
                                                         isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
        XCTAssertTrue(StageManagerRules.shouldHideStrip(activeWindowFrames: [clearWin], stripFrame: strip, autoHide: .alwaysHide,
                                                        isPointerAtEdge: false, isHoveringStrip: false, isDraggingWindowOverEdge: false))
    }

    func testOnlyTitleBarPressMovesAWindow() {
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertTrue(StageManagerRules.isTitleBarPress(CGPoint(x: 400, y: 120), windowFrame: window))
        XCTAssertFalse(StageManagerRules.isTitleBarPress(CGPoint(x: 400, y: 101), windowFrame: window), "top resize edge")
        XCTAssertFalse(StageManagerRules.isTitleBarPress(CGPoint(x: 102, y: 120), windowFrame: window), "left resize edge")
        XCTAssertFalse(StageManagerRules.isTitleBarPress(CGPoint(x: 400, y: 500), windowFrame: window), "window body")
    }

    func testOnlyAFullWidthZoomMovesBesideTheStrip() {
        let visible = CGRect(x: 0, y: 25, width: 1728, height: 1050)
        let strip = CGRect(x: 6, y: 39, width: 120, height: 1022)
        XCTAssertTrue(StageManagerRules.isZoomedOverStrip(visible, visibleFrame: visible, stripFrame: strip))
        XCTAssertFalse(StageManagerRules.isZoomedOverStrip(CGRect(x: 60, y: 25, width: 1200, height: 1050),
                                                           visibleFrame: visible, stripFrame: strip), "user resized over it")
        XCTAssertFalse(StageManagerRules.isZoomedOverStrip(CGRect(x: 160, y: 25, width: 1568, height: 1050),
                                                           visibleFrame: visible, stripFrame: strip), "already beside it")
    }

    func testAppKitAndAXCoordinateRoundTrip() {
        let rect = CGRect(x: -1440, y: 200, width: 900, height: 640)
        let primaryMaxY: CGFloat = 1080
        let ax = StageDisplayTracker.appKitToAX(rect, primaryMaxY: primaryMaxY)
        let back = StageDisplayTracker.axToAppKit(ax, primaryMaxY: primaryMaxY)
        XCTAssertEqual(back, rect)
    }

    func testOldConfigsIgnoreSavedStripWidth() throws {
        // A config saved before the one-look change still has its display enables, so they must survive.
        let old = #"{"displays":{"d1":{"displayID":"d1","lastKnownName":"Studio","isEnabled":true,"stripEdge":"right","autoHide":"smartOverlap","reserveStripSpace":false}},"groupingMode":"oneAppAtATime","stripStyle":"compactRail","cardSize":"large","maxVisibleSets":6,"tiltStyle":"deep","stackStyle":"cascade","motionStyle":"snappy","showAppBadges":true,"showTitlesOnHover":true,"showWindowCountBadge":true,"liveThumbnails":true,"clickDesktopToShowDesktop":true,"autoPauseForFullScreenAndGames":true,"automaticCrossMonitorHandoff":true,"multiMonitorFallback":"cornerTuck","pinnedBundleIDs":[],"excludedBundleIDs":[]}"#
        let decoded = try JSONDecoder().decode(StageManagerConfig.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.displays["d1"]?.isEnabled, true)
        XCTAssertEqual(decoded.displays["d1"]?.stripEdge, .right)
        XCTAssertEqual(decoded.maxVisibleSets, 6)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(old.utf8)) as? [String: Any])
        saved["stripCardWidth"] = 220
        let restored = try JSONDecoder().decode(StageManagerConfig.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertEqual(restored, decoded)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(restored), as: UTF8.self).contains("stripCardWidth"))
    }

    func testStripFitsFixedTurnedCards() {
        XCTAssertEqual(StageStripLook.cardSize, CGSize(width: 152, height: 82))
        XCTAssertEqual(StageStripLook.badgeSize, 25.5)
        XCTAssertEqual(StageStripLook.stripWidth, 176)
        XCTAssertLessThan(StageStripLook.stripWidth, StageStripLook.cardSize.width + StageStripLook.stripChrome)
        XCTAssertGreaterThanOrEqual(StageStripLook.stripWidth, StageStripLook.visibleCardWidth + StageStripLook.stripChrome)
    }

    @MainActor
    func testSteadyRequestsCannotPushTheRescanPastItsMaxWait() {
        XCTAssertEqual(StageManagerService.reconcileDelayMilliseconds(requested: 220, pendingMilliseconds: 0), 220)
        XCTAssertEqual(StageManagerService.reconcileDelayMilliseconds(requested: 220, pendingMilliseconds: 400), 100)
        XCTAssertEqual(StageManagerService.reconcileDelayMilliseconds(requested: 220, pendingMilliseconds: 600), 0)
        XCTAssertEqual(StageManagerService.reconcileDelayMilliseconds(requested: 40, pendingMilliseconds: 100), 40)
    }

    func testTuckedWindowFromAnUnpluggedDisplayComesBackOnTheMainDisplay() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let mainVisible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let kept = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(StageParkingEngine.restoreOrigin(for: kept, displayFrames: [main], fallbackArea: mainVisible), kept.origin)
        let stranded = CGRect(x: 2000, y: 100, width: 800, height: 600)
        XCTAssertEqual(StageParkingEngine.restoreOrigin(for: stranded, displayFrames: [main], fallbackArea: mainVisible),
                       CGPoint(x: 320, y: 162.5))
        let huge = CGRect(x: 2000, y: 0, width: 2000, height: 1200)
        XCTAssertEqual(StageParkingEngine.restoreOrigin(for: huge, displayFrames: [main], fallbackArea: mainVisible),
                       CGPoint(x: 0, y: 25))
        XCTAssertEqual(StageParkingEngine.restoreOrigin(for: stranded, displayFrames: [], fallbackArea: nil), stranded.origin)
    }

    @MainActor
    func testStripTakesClicksOnlyOverItsCardRows() {
        let strip = CGRect(x: 6, y: 100, width: 175, height: 800)
        let rowHeight = StageStripLook.cardSize.height + StageStripLook.spacing
        let rows = StageStripController.cardRowsFrame(in: strip, visibleCount: 3)
        XCTAssertEqual(rows.height, 3 * rowHeight + StageStripLook.spacing, accuracy: 0.001)
        XCTAssertEqual(rows.midY, strip.midY, accuracy: 0.001)
        XCTAssertEqual(rows.width, strip.width)
        XCTAssertTrue(rows.contains(CGPoint(x: strip.midX, y: strip.midY)))
        XCTAssertFalse(rows.contains(CGPoint(x: strip.midX, y: strip.maxY - 1)))
        XCTAssertTrue(StageStripController.cardRowsFrame(in: strip, visibleCount: 0).isNull)
        XCTAssertEqual(StageStripController.cardRowsFrame(in: strip, visibleCount: 50).height, strip.height)
    }

    func testMatchMacOSOverridesStripLook() throws {
        var saved = StageManagerConfig()
        saved.maxVisibleSets = 6
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        json["matchesMacOS"] = nil
        json["stripWindowContrast"] = nil
        let old = try JSONDecoder().decode(StageManagerConfig.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.maxVisibleSets, 6)
        XCTAssertEqual(old.stripStyle.windowContrast, 0.9)

        var config = StageManagerConfig()
        config.stripWindowContrast = 0.1
        config.clamped()
        XCTAssertEqual(config.stripStyle.windowContrast, 0.4)
        XCTAssertEqual(config.stripStyle.contrast(hovered: true), 1)
        config.matchesMacOS = true
        XCTAssertEqual(config.stripStyle, .macOS)
        XCTAssertEqual(config.stripStyle.tilt(hovered: true), config.stripStyle.tilt(hovered: false))
        XCTAssertNotEqual(StageManagerConfig().stripStyle, .macOS, "Match macOS must change the look at default settings")
    }

    func testFlyingWindowLandsOnItsCardSpot() {
        let slot = CGRect(x: 10, y: 200, width: 152, height: 124)
        let tall = StageStripLook.windowFrame(inSlot: slot, windowSize: CGSize(width: 400, height: 800), edge: .left)
        XCTAssertEqual(tall, CGRect(x: 10, y: 200, width: 62, height: 124))
        let wide = StageStripLook.windowFrame(inSlot: slot, windowSize: CGSize(width: 1520, height: 760), edge: .left)
        XCTAssertEqual(wide, CGRect(x: 10, y: 200, width: 248, height: 124), "a wide window overflows toward the screen")
        let rightStrip = StageStripLook.windowFrame(inSlot: slot, windowSize: CGSize(width: 600, height: 800), edge: .right)
        XCTAssertEqual(rightStrip, CGRect(x: 69, y: 200, width: 93, height: 124))
        let rightWide = StageStripLook.windowFrame(inSlot: slot, windowSize: CGSize(width: 1520, height: 760), edge: .right)
        XCTAssertEqual(rightWide, CGRect(x: -86, y: 200, width: 248, height: 124), "the outer edge stays put")
        let ultrawide = StageStripLook.windowFrame(inSlot: slot, windowSize: CGSize(width: 5120, height: 1440), edge: .left)
        XCTAssertEqual(ultrawide.height, 124, accuracy: 0.001, "a 32:9 window is never fitted to a width limit")
        XCTAssertEqual(ultrawide.width / ultrawide.height, 5120.0 / 1440.0, accuracy: 0.001)
        XCTAssertEqual(StageStripLook.windowFrame(inSlot: slot, windowSize: .zero, edge: .left), slot)
    }

    /// Fitted inside the slot, wide windows came out shorter and tilted flatter; each card's own camera made narrow
    /// ones tilt steeper (owner report, 2026-12-13). Every card now has the slot height and one camera.
    func testWindowsOfEveryShapeShowTheSameEdgeAngle() {
        let slotSize = StageStripLook.cardSize
        let turn = StageFlyAnimator.stripTransform(edge: .left, isHovered: false, style: StageStripStyle(), slotWidth: slotSize.width)
        func topSlope(_ frame: CGRect) -> CGFloat {
            let w = frame.width * turn.m14 + turn.m44
            return (frame.height / 2) * (1 - 1 / w) / (frame.width * turn.m11 / w)
        }
        let cardSlot = CGRect(origin: .zero, size: slotSize)
        let landingSlot = CGRect(x: 17, y: 400, width: slotSize.width, height: slotSize.height)
        let frames = [0.5, 0.8, 1.6, 2.4, 32.0 / 9.0].map { aspect in
            let window = CGSize(width: 900 * aspect, height: 900)
            let card = StageStripLook.windowFrame(inSlot: cardSlot, windowSize: window, edge: .left)
            let landing = StageStripLook.windowFrame(inSlot: landingSlot, windowSize: window, edge: .left)
            XCTAssertEqual(landing, card.offsetBy(dx: landingSlot.minX, dy: landingSlot.minY), "the copy lands on its card")
            return card
        }
        for frame in frames {
            XCTAssertEqual(frame.height, slotSize.height, accuracy: 0.001)
            XCTAssertEqual(topSlope(frame), topSlope(frames[0]), accuracy: 0.0001)
        }
        XCTAssertGreaterThan(frames[4].width, slotSize.width, "a 32:9 window overflows its slot")
        XCTAssertEqual(StageStripLook.turnedWidth(flatWidth: 200, hovered: false),
                       200 * turn.m11 / (200 * turn.m14 + turn.m44), accuracy: 0.001,
                       "the card's reach uses the same camera as the flight copy")
    }

    func testCommonWindowShapesFitInsideTheStripPanelWhenHovered() {
        let slot = CGRect(origin: .zero, size: StageStripLook.cardSize)
        for aspect in [1.6, 16.0 / 9.0, 21.0 / 9.0] {
            let flat = StageStripLook.windowFrame(inSlot: slot, windowSize: CGSize(width: 1000 * aspect, height: 1000), edge: .left).width
            let reach = StageStripLook.hoveredReach(flatWidths: Array(repeating: flat, count: StageStripLook.maxStackedWindows))
            XCTAssertLessThanOrEqual(StageStripLook.outerPadding + reach, StageStripLook.stripWidth)
        }
    }

    func testHoveredReachCoversTheFurthestWindow() {
        let slotWide = StageStripLook.visibleCardWidth
        XCTAssertEqual(StageStripLook.hoveredReach(flatWidths: [20]), slotWide)
        let flat = StageStripLook.cardSize.height * 2.4
        let front = StageStripLook.hoveredReach(flatWidths: [flat])
        let stack = StageStripLook.hoveredReach(flatWidths: [20, 20, flat])
        XCTAssertGreaterThan(front, slotWide)
        let expectedBack = StageStripLook.turnedWidth(flatWidth: flat, hovered: true)
            * pow(StageStripLook.backWindowScale, 2) + StageStripStyle.macOS.backShift(hovered: true) * StageStripStyle.macOS.hoverScale * 2
        XCTAssertEqual(stack, expectedBack, accuracy: 0.001)
    }

    func testCardHitWidthCoversTheReachUpToThePanelEdge() {
        let height = StageStripLook.cardSize.height
        let room = StageStripLook.stripWidth - StageStripLook.outerPadding
        let common = [height * 1.6]
        XCTAssertEqual(StageStripLook.cardHitWidth(flatWidths: common), StageStripLook.hoveredReach(flatWidths: common))
        let ultrawide = [height * 32 / 9]
        XCTAssertGreaterThan(StageStripLook.hoveredReach(flatWidths: ultrawide), room)
        XCTAssertEqual(StageStripLook.cardHitWidth(flatWidths: ultrawide), room)
    }

    func testWindowPictureKeepsTheWindowShape() {
        let thumb = CGSize(width: 360, height: 240)
        // A tall window was padded into a 360 x 240 box, so its copy flew smaller than the real window.
        XCTAssertEqual(StageThumbnailStore.pixelSize(for: CGSize(width: 600, height: 1000), maxPixelSize: thumb, pixelsPerPoint: 2),
                       CGSize(width: 144, height: 240))
        XCTAssertEqual(StageThumbnailStore.pixelSize(for: CGSize(width: 1600, height: 1000), maxPixelSize: thumb, pixelsPerPoint: 2),
                       CGSize(width: 360, height: 225))
        let flight = StageThumbnailStore.flightMaxPixelSize
        XCTAssertEqual(StageThumbnailStore.pixelSize(for: CGSize(width: 1200, height: 800), maxPixelSize: flight, pixelsPerPoint: 2),
                       CGSize(width: 2400, height: 1600), "the flight picture is the window's full Retina size")
    }

    func testFarEdgeIsElevenPercentShorterLikeApple() {
        let width: CGFloat = 300
        let turn = StageFlyAnimator.stripTransform(edge: .left, isHovered: false, style: StageStripStyle(), slotWidth: width)
        let w = width * turn.m14 + turn.m44
        XCTAssertEqual(1 / w, 0.886, accuracy: 0.01, "a slot-wide window's far edge must shrink like Apple's (310 of 350 px)")
    }

    /// One camera for the whole strip, at its vertical middle (owner, 2026-12-14): a card above the middle narrows
    /// downward toward its far edge, a card below narrows upward, a card on the middle stays level, as in macOS.
    func testStripCardsTurnTowardOneCameraAtTheStripMiddle() {
        let size = StageStripLook.cardSize
        let turn = StageFlyAnimator.stripTransform(edge: .left, isHovered: false, style: StageStripStyle(),
                                                   slotWidth: size.width)
        let cameraY: CGFloat = 500
        // AppKit y (up). Returns how far the far edge's top and bottom corners moved up from the near edge.
        func farEdgeRise(cardMinY: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
            let anchorY = StageStripLook.cameraAnchorY(windowMinY: cardMinY, windowHeight: size.height, cameraY: cameraY)
            let pivotY = cardMinY + anchorY * size.height
            XCTAssertEqual(pivotY, cameraY, accuracy: 0.001, "every card turns about the same point")
            let w = size.width * turn.m14 + turn.m44
            let project = { (y: CGFloat) in pivotY + (y - pivotY) * turn.m22 / w }
            return (project(cardMinY + size.height) - (cardMinY + size.height), project(cardMinY) - cardMinY)
        }
        let above = farEdgeRise(cardMinY: cameraY + 200)
        XCTAssertLessThan(above.top, -1)
        XCTAssertLessThan(above.bottom, -1, "a card above the camera converges downward")
        let below = farEdgeRise(cardMinY: cameraY - 200 - size.height)
        XCTAssertGreaterThan(below.top, 1)
        XCTAssertGreaterThan(below.bottom, 1, "a card below the camera converges upward")
        XCTAssertEqual(above.bottom, -below.top, accuracy: 0.001, "cards mirrored about the middle mirror their angles")
        let middle = farEdgeRise(cardMinY: cameraY - size.height / 2)
        XCTAssertEqual(middle.top, -middle.bottom, accuracy: 0.001, "a card on the middle narrows evenly")
    }

    /// A window dragged in from another display takes the stage; the set that was there flies to the strip.
    func testFocusMovingToAnotherSetHandsTheOldOneToTheStrip() {
        let displayID: StageDisplayID = "D"
        func set(_ id: CGWindowID) -> StageSet {
            StageSet(id: UUID(), displayID: displayID, windowIDs: [id], bundleIDs: ["app\(id)"], primaryBundleID: "app\(id)",
                     primaryAppName: "App \(id)", primaryTitle: "App \(id)", lastActiveAt: Date())
        }
        let old = set(10), dragged = set(20)
        var previous = StageDisplayState(displayID: displayID)
        previous.sets = [old]
        previous.activeSetID = old.id
        var current = previous
        current.sets = [dragged, old]
        current.activeSetID = dragged.id
        let plan = StageManagerRules.focusHandoff(previous: previous, current: current, parking: [10])
        XCTAssertEqual(plan?.outgoingSet?.id, old.id)
        XCTAssertEqual(plan?.incomingSet?.id, dragged.id)
        XCTAssertEqual(plan?.showWindowIDs, [], "the dragged window is already on screen; only the old set flies")
        XCTAssertEqual(plan?.parkWindowIDs, [10])
        XCTAssertNil(StageManagerRules.focusHandoff(previous: previous, current: current, parking: []),
                     "a set that stays on screen does not fly")
        XCTAssertNil(StageManagerRules.focusHandoff(previous: previous, current: previous, parking: [10]),
                     "no focus change, no flight")
    }

    func testSameHeightCardsShareOneEdgeAngle() {
        let slot: CGFloat = 152, height: CGFloat = 100
        let turn = StageFlyAnimator.stripTransform(edge: .left, isHovered: false, style: StageStripStyle(), slotWidth: slot)
        // Slope of the top edge from the near (anchored) edge to the far edge, after the perspective divide.
        func topSlope(width: CGFloat) -> CGFloat {
            let w = width * turn.m14 + turn.m44
            return (height / 2) * (1 - 1 / w) / (width * turn.m11 / w)
        }
        XCTAssertEqual(topSlope(width: 132), topSlope(width: 120), accuracy: 0.0005,
                       "a narrow window must not tilt steeper than a wide one of the same height")
    }

    func testShadowFollowsTheWindowCorner() throws {
        let size = 200, radius: CGFloat = 20
        let ctx = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: size, height: size), cornerWidth: radius,
                           cornerHeight: radius, transform: nil))
        ctx.fillPath()
        let rounded = try XCTUnwrap(ctx.makeImage())
        XCTAssertEqual(try XCTUnwrap(StageFlyAnimator.cornerRadius(of: rounded)), radius, accuracy: 2)

        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size / 2))
        XCTAssertNil(StageFlyAnimator.cornerRadius(of: try XCTUnwrap(ctx.makeImage())),
                     "a see-through top is not a plain rounded window, so the shadow follows the picture")
    }

    @MainActor
    func testReadingThumbnailNeverInvalidatesObservation() {
        let store = StageThumbnailStore()
        store.storeForTesting(NSImage(size: NSSize(width: 16, height: 16)), for: 42)
        store.storeForTesting(NSImage(size: NSSize(width: 16, height: 16)), for: 43)

        var invalidated = false
        withObservationTracking {
            _ = store.revision
            _ = store.image(for: 42)
            _ = store.image(for: 43)
            _ = store.image(for: 42)
        } onChange: {
            invalidated = true
        }
        XCTAssertFalse(invalidated, "Reading cached thumbnails inside SwiftUI body must never mutate observed state")
    }

    // MARK: - Remembered groups

    private func makeSet(_ windows: [StageWindowInfo], active: Date = Date()) -> StageSet {
        StageSet(id: UUID(), displayID: display1, windowIDs: windows.map(\.windowID),
                 bundleIDs: Array(NSOrderedSet(array: windows.map(\.bundleID))) as? [String] ?? [],
                 primaryBundleID: windows[0].bundleID, primaryAppName: windows[0].appName,
                 primaryTitle: windows[0].title, lastActiveAt: active)
    }

    private let savedMailFrame = CGRect(x: 900, y: 60, width: 700, height: 900)

    private func notesMailRecord(mailWindowID: CGWindowID = 2) -> StageGroupRecord {
        StageGroupRecord(members: [
            StageGroupMember(windowID: 1, bundleID: "com.apple.Notes", title: "Shopping", frame: CGRect(x: 0, y: 30, width: 800, height: 900)),
            StageGroupMember(windowID: mailWindowID, bundleID: "com.apple.mail", title: "Inbox", frame: savedMailFrame),
        ], savedAt: Date())
    }

    func testRelaunchedAppRejoinsItsGroupAtItsSavedSpot() {
        let notes = makeWindow(id: 1, pid: 10, bundleID: "com.apple.Notes", appName: "Notes", title: "Shopping", displayID: display1)
        let mail = makeWindow(id: 20, pid: 30, bundleID: "com.apple.mail", appName: "Mail", title: "Inbox", displayID: display1)
        let notesSet = makeSet([notes])
        var state = StageDisplayState(displayID: display1, activeSetID: notesSet.id, sets: [notesSet, makeSet([mail])])

        let restored = StageGroupMemory.restore(records: [notesMailRecord()], state: &state, windows: [notes, mail],
                                                newWindowIDs: [20], groupingMode: .oneAppAtATime)

        XCTAssertEqual(state.sets.count, 1)
        XCTAssertEqual(state.sets[0].windowIDs, [1, 20], "Notes first, as saved")
        XCTAssertEqual(state.activeSetID, state.sets[0].id, "The group stays on stage")
        XCTAssertEqual(restored.frames, [20: savedMailFrame])
    }

    func testGroupSplitWhileBothAppsStayOpenIsNotForcedBack() {
        let notes = makeWindow(id: 1, pid: 10, bundleID: "com.apple.Notes", appName: "Notes", title: "Shopping", displayID: display1)
        let mail = makeWindow(id: 2, pid: 30, bundleID: "com.apple.mail", appName: "Mail", title: "Inbox", displayID: display1)
        var state = StageDisplayState(displayID: display1, sets: [makeSet([notes]), makeSet([mail])])

        let restored = StageGroupMemory.restore(records: [notesMailRecord()], state: &state, windows: [notes, mail],
                                                newWindowIDs: [], groupingMode: .oneAppAtATime)
        XCTAssertEqual(state.sets.count, 2)
        XCTAssertTrue(restored.mergedSetIDs.isEmpty)

        let records = StageGroupMemory.updated([notesMailRecord()], sets: state.sets, windows: [notes, mail], savedFrame: \.frame)
        XCTAssertTrue(records.isEmpty, "A group the user split is forgotten")
    }

    func testMacPowerToysRelaunchRegroupsWithoutMovingWindows() {
        let notes = makeWindow(id: 1, pid: 10, bundleID: "com.apple.Notes", appName: "Notes", title: "Shopping", displayID: display1)
        let mail = makeWindow(id: 2, pid: 30, bundleID: "com.apple.mail", appName: "Mail", title: "Renamed", displayID: display1)
        var state = StageDisplayState(displayID: display1, sets: [makeSet([notes]), makeSet([mail])])

        let restored = StageGroupMemory.restore(records: [notesMailRecord()], state: &state, windows: [notes, mail],
                                                newWindowIDs: [1, 2], groupingMode: .oneAppAtATime)
        XCTAssertEqual(state.sets.map(\.windowIDs), [[1, 2]])
        XCTAssertTrue(restored.frames.isEmpty, "Windows that never closed stay where the user has them")
    }

    func testGroupRecordWaitsForClosedAppAndIsReplacedByLiveGroup() {
        let notes = makeWindow(id: 1, pid: 10, bundleID: "com.apple.Notes", appName: "Notes", title: "Shopping", displayID: display1)
        let kept = StageGroupMemory.updated([notesMailRecord()], sets: [makeSet([notes])], windows: [notes], savedFrame: \.frame)
        XCTAssertEqual(kept.map(\.members), [notesMailRecord().members], "Mail is closed; the group waits for it")

        let mail = makeWindow(id: 20, pid: 30, bundleID: "com.apple.mail", appName: "Mail", title: "Inbox", frame: savedMailFrame, displayID: display1)
        let live = StageGroupMemory.updated([notesMailRecord()], sets: [makeSet([notes, mail])], windows: [notes, mail], savedFrame: \.frame)
        XCTAssertEqual(live.count, 1)
        XCTAssertEqual(live[0].members.map(\.windowID), [1, 20])

        let stale = StageGroupRecord(members: notesMailRecord().members, savedAt: Date().addingTimeInterval(-StageGroupMemory.maxAge - 1))
        XCTAssertTrue(StageGroupMemory.updated([stale], sets: [], windows: [], savedFrame: \.frame).isEmpty)
    }

    func testDuplicateTitlesPairEachWindowOnce() {
        let record = StageGroupRecord(members: [
            StageGroupMember(windowID: 7, bundleID: "com.apple.Terminal", title: "zsh", frame: .zero),
            StageGroupMember(windowID: 8, bundleID: "com.apple.Terminal", title: "zsh", frame: .zero),
        ], savedAt: Date())
        let windows = [40, 41].map { makeWindow(id: $0, pid: 5, bundleID: "com.apple.Terminal", appName: "Terminal", title: "zsh", displayID: display1) }
        XCTAssertEqual(Set(StageGroupMemory.match(record, windows: windows).values), [40, 41])
    }

    func testSavedSpotOffEveryDisplayIsSkipped() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertNil(StageGroupMemory.usableFrame(CGRect(x: 3000, y: 0, width: 800, height: 600), displayFrames: [display]))
        XCTAssertNotNil(StageGroupMemory.usableFrame(CGRect(x: 1000, y: 0, width: 800, height: 600), displayFrames: [display]))
    }
}

/// Stands in for one app: `answers` false is an app that does not reply to window calls.
private final class StageWindowStub: @unchecked Sendable {
    var answers = false
    var exists = true
    var origin: CGPoint?
    var minimized = true

    var moves: StageWindowMoves {
        StageWindowMoves(
            frame: { [self] _, _ in answers ? CGRect(origin: origin ?? CGPoint(x: 90_000, y: 90_000), size: CGSize(width: 800, height: 600)) : nil },
            setOrigin: { [self] _, _, point in if answers { origin = point }; return answers },
            setMinimized: { [self] _, _, value in if answers { minimized = value }; return answers },
            raise: { _, _ in },
            exists: { [self] _, _ in exists })
    }
}

@MainActor
final class StageParkingRecoveryTests: XCTestCase {
    private func park(_ method: StageParkingMethod, stub: StageWindowStub) async -> StageParkingEngine {
        let engine = StageParkingEngine(moves: stub.moves)
        engine.acceptsParking = true
        let window = StageWindowInfo(windowID: 7, pid: getpid(), bundleID: Bundle.main.bundleIdentifier ?? "", appName: "App", title: "W",
                                     frame: CGRect(x: 40, y: 60, width: 800, height: 600), displayID: "D",
                                     isMinimized: false, isStandard: true, isFullScreen: false)
        await engine.park(windows: [window], methods: [method], displayID: "D")
        return engine
    }

    func testAnAppThatDoesNotAnswerKeepsItsSavedPlaceUntilItDoes() async {
        let stub = StageWindowStub()
        let engine = await park(.tuckCorner(7, CGPoint(x: 90_000, y: 90_000)), stub: stub)
        await engine.restoreAll()
        XCTAssertFalse(engine.isParked(7), "The window must not count as parked, or the next pass hides it again.")
        XCTAssertEqual(engine.missed[7]?.originalFrame.origin, CGPoint(x: 40, y: 60))
        await engine.returnMissed()
        XCTAssertNotNil(engine.missed[7])
        stub.answers = true
        await engine.returnMissed()
        XCTAssertEqual(stub.origin, CGPoint(x: 40, y: 60))
        XCTAssertTrue(engine.missed.isEmpty)
    }

    func testAWindowTheUserAlreadyMovedBackStaysThere() async {
        let stub = StageWindowStub()
        let engine = await park(.tuckCorner(7, CGPoint(x: 90_000, y: 90_000)), stub: stub)
        await engine.restoreAll()
        stub.answers = true
        let main = StageDisplayTracker.enumerateDisplays().first?.axFrame ?? .zero
        let placed = CGPoint(x: main.minX + 100, y: main.minY + 100)
        stub.origin = placed
        await engine.returnMissed()
        XCTAssertEqual(stub.origin, placed)
        XCTAssertTrue(engine.missed.isEmpty)
    }

    func testAMinimizedWindowComesBackAndAClosedOneIsForgotten() async {
        let stub = StageWindowStub()
        let engine = await park(.minimizeWindow(7), stub: stub)
        await engine.restoreAll()
        stub.answers = true
        await engine.returnMissed()
        XCTAssertFalse(stub.minimized)

        let gone = StageWindowStub()
        let other = await park(.minimizeWindow(7), stub: gone)
        await other.restoreAll()
        gone.exists = false
        await other.returnMissed()
        XCTAssertTrue(other.missed.isEmpty)
    }
}

final class StageSwitchOrderTests: XCTestCase {
    private func parked(_ id: CGWindowID, pid: pid_t, _ kind: ParkedWindowKind) -> (CGWindowID, ParkedWindowRecord) {
        (id, ParkedWindowRecord(windowID: id, pid: pid, bundleID: "com.example.\(pid)", displayID: "D",
                                originalFrame: CGRect(x: 0, y: 0, width: 800, height: 600), kind: kind))
    }

    func testSwitchLeavesPreviouslyParkedSiblingsAlone() {
        var state = stripOfFour(activeAt: 0)
        let target = state.sets[1].id
        let plan = StageManagerRules.switchToSet(setID: target, state: &state)
        XCTAssertEqual(plan?.windowsToPark(excluding: [2, 3, 4, 5]), [1])
        XCTAssertEqual(plan?.windowsToPark(excluding: [2, 4, 5]), [1, 3])
    }

    func testLandingShadowFollowsTheFirstUnhideOfTheLeadApp() {
        var records = Dictionary(uniqueKeysWithValues: [
            parked(10, pid: 100, .hiddenApp), parked(11, pid: 100, .hiddenApp),
            parked(12, pid: 200, .hiddenApp), parked(13, pid: 100, .minimized)
        ])
        let ids: [CGWindowID] = [10, 11, 12, 13]
        XCTAssertEqual(StageParkingEngine.leadRevealID(in: ids, parked: records), 11)
        records[10] = parked(10, pid: 100, .tuckedCorner).1
        XCTAssertEqual(StageParkingEngine.leadRevealID(in: ids, parked: records), 10)
        XCTAssertEqual(StageParkingEngine.leadRevealID(in: ids, parked: [:]), 10)
        XCTAssertNil(StageParkingEngine.leadRevealID(in: [], parked: records))
    }

    func testStripClickAlwaysFliesIn() {
        let records = Dictionary(uniqueKeysWithValues: [parked(10, pid: 100, .hiddenApp)])
        XCTAssertTrue(StageManagerRules.incomingFlies(showWindowIDs: [10], broughtForwardPID: nil, parked: records))
        XCTAssertTrue(StageManagerRules.incomingFlies(showWindowIDs: [10], broughtForwardPID: nil, parked: [:]))
    }

    /// The app unhides itself on Cmd-Tab while `isHidden` can still read true: only the record decides.
    func testCmdTabToAppWeHidNeverFliesIn() {
        let records = Dictionary(uniqueKeysWithValues: [parked(10, pid: 100, .hiddenApp)])
        XCTAssertFalse(StageManagerRules.incomingFlies(showWindowIDs: [10], broughtForwardPID: 100, parked: records))
    }

    func testCmdTabToSecondAppOfASetNeverFliesIn() {
        let records = Dictionary(uniqueKeysWithValues: [parked(10, pid: 200, .hiddenApp), parked(11, pid: 100, .hiddenApp)])
        XCTAssertFalse(StageManagerRules.incomingFlies(showWindowIDs: [10, 11], broughtForwardPID: 100, parked: records),
                       "the brought-forward app's window is already shown even though the lead belongs to another app")
    }

    func testCmdTabToTuckedOrMinimizedWindowStillFliesIn() {
        for kind in [ParkedWindowKind.tuckedCorner, .minimized] {
            let records = Dictionary(uniqueKeysWithValues: [parked(10, pid: 100, kind)])
            XCTAssertTrue(StageManagerRules.incomingFlies(showWindowIDs: [10], broughtForwardPID: 100, parked: records))
        }
    }

    func testCmdTabToWindowNotParkedNeverFliesIn() {
        XCTAssertFalse(StageManagerRules.incomingFlies(showWindowIDs: [10], broughtForwardPID: 100, parked: [:]))
        XCTAssertFalse(StageManagerRules.incomingFlies(showWindowIDs: [], broughtForwardPID: nil, parked: [:]))
    }

    func testOutgoingCopyPassesBehindTheWholeShownIncomingSet() {
        XCTAssertEqual(StageManagerRules.backmostShown([7, 9, 11], onScreen: [5, 7, 3, 9, 2]), 9)
        XCTAssertNil(StageManagerRules.backmostShown([11], onScreen: [5, 7]), "not shown yet: the copy stays on top")
    }

    private func flightCopy() -> (flight: CALayer, copy: CALayer) {
        let flight = CALayer(), copy = CALayer()
        copy.shadowOpacity = 0.67
        let fly = CABasicAnimation(keyPath: "shadowOpacity")
        fly.fromValue = 0.38
        fly.toValue = 0.67
        fly.duration = StageStripLook.flyDuration
        copy.add(fly, forKey: "stageFly")
        flight.addSublayer(copy)
        return (flight, copy)
    }

    /// Two equal shadows stacked read darker; the copy's must be gone once the real window's is drawn.
    @MainActor
    func testDroppedShadowWinsOverTheFlightAnimation() {
        let (flight, copy) = flightCopy()
        StageFlyAnimator().dropShadow(flight)
        XCTAssertEqual(copy.shadowOpacity, 0)
        XCTAssertEqual(copy.animationKeys(), ["stageFly", StageFlyAnimator.shadowOffKey],
                       "the hold must be added after the flight so it wins for the rest of the flight")
        let hold = copy.animation(forKey: StageFlyAnimator.shadowOffKey) as? CABasicAnimation
        XCTAssertEqual(hold?.toValue as? Int, 0)
        XCTAssertEqual(hold?.isRemovedOnCompletion, false, "a hold that ends early lets the flight's shadow come back")
    }

    /// Darkness 6 pt under the window, measured on real windows: 0.52 active, 0.26 inactive. Whatever the real window
    /// casts at each step, the copy adds what is missing, so the eye sees one steady shadow.
    @MainActor
    func testTheTwoShadowsAddUpToTheActiveOneAtEveryStep() {
        let active: Float = 0.52, inactive: Float = 0.26
        func total(_ shadow: StageLandingShadow, real: Float) -> Float { 1 - (1 - active * shadow.strength) * (1 - real) }
        var shadow = StageLandingShadow.flying
        XCTAssertEqual(total(shadow, real: 0), active, accuracy: 0.01)
        XCTAssertEqual(shadow.next(isShown: false, isActive: true), .flying)
        shadow = shadow.next(isShown: true, isActive: false)
        XCTAssertEqual(total(shadow, real: inactive), active, accuracy: 0.01)
        XCTAssertEqual(shadow.next(isShown: false, isActive: false), shadow)
        shadow = shadow.next(isShown: true, isActive: true)
        XCTAssertEqual(total(shadow, real: active), active, accuracy: 0.01)
        XCTAssertEqual(shadow.next(isShown: true, isActive: false), .handedOff)
        XCTAssertEqual(StageLandingShadow.flying.next(isShown: true, isActive: true), .handedOff)

        let (flight, copy) = flightCopy()
        StageFlyAnimator().dropShadow(flight, to: StageLandingShadow.overInactive.strength, over: StageStripLook.shadowHandoff)
        XCTAssertEqual(copy.shadowOpacity, 0.67 * 0.68, accuracy: 0.001)
        XCTAssertEqual(copy.animation(forKey: StageFlyAnimator.shadowOffKey)?.duration, StageStripLook.shadowHandoff)
    }

    /// The real window is shown before the copy stops, so by then the copy must cover it to within a point.
    func testTheWindowIsRevealedUnderACopyThatHasAllButLanded() {
        let c = StageStripLook.flyCurve
        let curve = CAMediaTimingFunction(controlPoints: c.0, c.1, c.2, c.3)
        var p1: [Float] = [0, 0], p2: [Float] = [0, 0]
        curve.getControlPoint(at: 1, values: &p1)
        curve.getControlPoint(at: 2, values: &p2)
        func bezier(_ a: Float, _ b: Float, _ t: Float) -> Float { 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t }
        let elapsed = Float(1 - StageStripLook.unparkLead / .seconds(StageStripLook.flyDuration))
        var low: Float = 0, high: Float = 1
        for _ in 0..<30 { let mid = (low + high) / 2; if bezier(p1[0], p2[0], mid) < elapsed { low = mid } else { high = mid } }
        XCTAssertLessThan((1 - bezier(p1[1], p2[1], low)) * 2000, 1, "points left of a 2000 pt flight")
    }

    /// A released copy never fades its shadow over the real window's or the card's: it goes in the same commit.
    @MainActor
    func testReleaseDropsTheShadowAtOnceAndFadesOnlyTheBody() {
        let (flight, copy) = flightCopy()
        StageFlyAnimator().release(flight, on: "D")
        XCTAssertEqual(copy.shadowOpacity, 0)
        XCTAssertNotNil(copy.animation(forKey: StageFlyAnimator.shadowOffKey))
        XCTAssertEqual(flight.opacity, 0)
        XCTAssertNotNil(flight.animation(forKey: "release"))
    }

    // MARK: - The outgoing set takes the clicked card's slot

    /// One window per set; the active set sits at `activeAt` in the array, last use deliberately out of strip order.
    private func stripOfFour(activeAt: Int) -> StageDisplayState {
        let t0 = Date(timeIntervalSince1970: 1000)
        let sets = (0..<5).map { index in
            StageSet(id: UUID(), displayID: "D", windowIDs: [CGWindowID(index + 1)], bundleIDs: ["app\(index)"],
                     primaryBundleID: "app\(index)", primaryAppName: "App \(index)", primaryTitle: "App \(index)",
                     lastActiveAt: t0.addingTimeInterval(Double([3, 1, 4, 0, 2][index])))
        }
        var state = StageDisplayState(displayID: "D")
        state.sets = sets
        state.activeSetID = sets[activeAt].id
        return state
    }

    private func expectSwap(_ before: [UUID], clicked: Int, outgoing: UUID, after: [UUID],
                            file: StaticString = #filePath, line: UInt = #line) {
        var expected = before
        expected[clicked] = outgoing
        XCTAssertEqual(after, expected, "only the clicked slot changes, to the set leaving the stage", file: file, line: line)
    }

    func testClickedCardHandsItsSlotToTheOutgoingSetAndNothingElseMoves() {
        for activeAt in [0, 2, 4] {
            for clicked in 0..<4 {
                var state = stripOfFour(activeAt: activeAt)
                let outgoing = state.activeSetID!
                let before = state.recentSets.map(\.id)
                let plan = StageManagerRules.switchToSet(setID: before[clicked], state: &state)
                XCTAssertEqual(plan?.outgoingSet?.id, outgoing)
                XCTAssertEqual(state.activeSetID, before[clicked])
                expectSwap(before, clicked: clicked, outgoing: outgoing, after: state.recentSets.map(\.id))
            }
        }
    }

    /// Cmd-Tab, the Dock and links go through the same switch; a focus change the next pass sees does the same swap.
    func testCmdTabAndFocusFollowSwapTheSameWay() {
        for clicked in 0..<4 {
            var state = stripOfFour(activeAt: 1)
            let outgoing = state.activeSetID!
            let before = state.recentSets.map(\.id)
            let windows = state.sets.map { set in
                StageWindowInfo(windowID: set.windowIDs[0], pid: pid_t(set.windowIDs[0]) * 100, bundleID: set.primaryBundleID,
                                appName: set.primaryAppName, title: set.primaryTitle,
                                frame: CGRect(x: 200, y: 120, width: 1200, height: 800), displayID: "D",
                                isMinimized: false, isStandard: true, isFullScreen: false)
            }
            var config = StageManagerConfig()
            config.groupingMode = .oneWindowAtATime
            StageManagerRules.reconcile(windows: windows, focusedWindowID: state.sets.first { $0.id == before[clicked] }!.windowIDs[0],
                                        displayID: "D", config: config, ourParkedWindowIDs: [], state: &state)
            XCTAssertEqual(state.activeSetID, before[clicked])
            expectSwap(before, clicked: clicked, outgoing: outgoing, after: state.recentSets.map(\.id))
        }
    }

    @MainActor
    func testOutgoingCopyFliesIntoTheClickedCardsFrame() {
        let strip = StageStripController(displayID: "D")
        for clicked in 0..<4 {
            var state = stripOfFour(activeAt: 0)
            let outgoing = state.activeSetID!
            let before = state.recentSets
            _ = StageManagerRules.switchToSet(setID: before[clicked].id, state: &state)
            let after = state.recentSets
            let landing = StageManagerRules.landingSlot(of: outgoing, in: after)
            XCTAssertEqual(landing, clicked)
            XCTAssertEqual(after.count, before.count)
            XCTAssertEqual(strip.cardAppKitFrame(at: landing, visibleCount: after.count, edge: .left),
                           strip.cardAppKitFrame(at: clicked, visibleCount: before.count, edge: .left))
        }
    }

    func testNewAndSplitSetsStillOpenAtTheTop() {
        var state = stripOfFour(activeAt: 0)
        let info = StageWindowInfo(windowID: 1, pid: 100, bundleID: "app0", appName: "App 0", title: "", frame: .zero,
                                   displayID: "D", isMinimized: false, isStandard: true, isFullScreen: false)
        state.sets[0].windowIDs = [1, 9]
        _ = StageManagerRules.sendWindowToStrip(windowID: 9, windowInfo: info, state: &state)
        XCTAssertEqual(state.recentSets.first?.windowIDs, [9])
    }

    func testCyclingStillGoesByLastUse() {
        var state = stripOfFour(activeAt: 2)
        var visited: [UUID] = []
        for _ in 0..<4 {
            let next = StageManagerRules.nextSetID(in: state, forward: false)!
            visited.append(next)
            _ = StageManagerRules.switchToSet(setID: next, state: &state,
                                               now: Date(timeIntervalSince1970: 2000 + Double(visited.count)))
        }
        XCTAssertEqual(Set(visited).count, 4, "backward cycling reaches every set, not just two")
    }
}
