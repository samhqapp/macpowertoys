import AppKit
import Darwin
import IOKit
import os
import ObjectiveC
import SamUI
import Observation
import ServiceManagement
import SwiftUI
import XCTest
@testable import powertoys

/// `Mutex` itself needs macOS 15.
private typealias Mutex = OSAllocatedUnfairLock
private extension OSAllocatedUnfairLock {
    init(_ state: State) { self.init(uncheckedState: state) }
}

final class FanControlTests: XCTestCase {
    func testSMCKeepsKeyInfoSoEachReadIsOneCall() throws {
        // The fan tick reads about 140 keys every second; asking the SMC for each key's info every time doubled the calls.
        let cache = SMCSession.KeyCache(initialState: [:])
        var commands: [UInt8] = []
        func respond(_ request: SMCSession.SMCRequest) -> SMCSession.SMCRequest? {
            commands.append(request.command)
            XCTAssertEqual(request.key, 0x234B4559) // #KEY
            var response = SMCSession.SMCRequest()
            if request.command == 9 {
                response.keyInfo = .init(dataSize: 4, dataType: 0x75693332) // ui32
            } else {
                XCTAssertEqual(request.keyInfo.dataSize, 4)
                XCTAssertEqual(request.keyInfo.dataType, 0x75693332)
                response.bytes.3 = UInt8(commands.count)
            }
            return response
        }
        XCTAssertEqual(SMCSession.read("#KEY", cache: cache, call: respond)?.bytes, [0, 0, 0, 2])
        XCTAssertEqual(SMCSession.read("#KEY", cache: cache, call: respond)?.bytes, [0, 0, 0, 3])
        XCTAssertEqual(commands, [9, 5, 5], "Cache metadata only and fetch a fresh value on every read")
        XCTAssertEqual(cache.withLock { $0.count }, 1)

        // Hosted Macs may expose no AppleSMC. A present service must still open and answer both reads.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        IOObjectRelease(service)
        let smc = try XCTUnwrap(SMCSession(), "AppleSMC failed to open")
        XCTAssertNotNil(smc.read("#KEY"))
        let cached = SMCSession.cachedKeyCount
        XCTAssertGreaterThan(cached, 0)
        XCTAssertNotNil(smc.read("#KEY"))
        XCTAssertEqual(SMCSession.cachedKeyCount, cached)
    }

    func testBlessedHelperNamesAndRequirementsMatchBothInfoPlists() throws {
        // SMJobBless refuses the install when the label, the app's SMPrivilegedExecutables, and the helper's
        // SMAuthorizedClients disagree with the requirements the XPC peers check.
        let contract = MacPowerToysHelperContract.self
        XCTAssertEqual(contract.machServiceName, contract.label)
        XCTAssertEqual(contract.installedPath, "/Library/PrivilegedHelperTools/" + contract.label)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func plist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        // MacPowerToys has no helper. scripts/companion.zsh gives the separate apps this file's own requirement.
        XCTAssertNil(try plist("powertoys/Info.plist")["SMPrivilegedExecutables"])
        let companion = try String(contentsOf: root.appendingPathComponent("scripts/companion.zsh"), encoding: .utf8)
        XCTAssertTrue(companion.contains(contract.helperRequirement))
        let helper = try plist("NetToysHelper/Info.plist")
        XCTAssertEqual(helper["CFBundleIdentifier"] as? String, contract.label)
        // The build fills in the apps of the Pro checkout (Makefile, PRIVATE_HELPER_CLIENTS), or nothing.
        let clients = try XCTUnwrap(helper["SMAuthorizedClients"] as? [String])
        func built(_ added: String) -> [String: Any] {
            ["SMAuthorizedClients": clients.map { $0.replacingOccurrences(of: "$(MPT_PRIVATE_HELPER_CLIENTS)", with: added) }]
        }
        let host = "identifier \"com.surajmandal.macpowertoys\"", fans = "identifier \"com.surajmandal.macpowertoys.fan\""
        XCTAssertEqual(contract.clientRequirement(in: built("")), "(\(host) or \(fans)) and \(contract.teamRequirement)")
        let example = " or identifier \"com.surajmandal.macpowertoys.example\""
        let full = try XCTUnwrap(contract.clientRequirement(in: built(example)))
        XCTAssertEqual(full, "(\(host) or \(fans)\(example)) and \(contract.teamRequirement)")
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(full as CFString, [], &requirement), errSecSuccess)
        // Without a list, or with one that does not ask for our team, nobody may call the helper.
        for loose in [nil, [:], ["SMAuthorizedClients": [String]()], ["SMAuthorizedClients": [host]],
                      ["SMAuthorizedClients": [full, host]], ["SMAuthorizedClients": ["(\(host)) or \(contract.teamRequirement)"]],
                      ["SMAuthorizedClients": ["(\(fans)) or (\(host)) and \(contract.teamRequirement)"]]] as [[String: Any]?] {
            XCTAssertNil(contract.clientRequirement(in: loose))
        }
        // The helper that MacPowerToys installed refuses the separate apps, so they must offer the update.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap((helper["CFBundleVersion"] as? String).flatMap(Int.init)),
                                    FanHelperService.separateAppsVersion)
        XCTAssertEqual(FanHelperService.status(silent: 4), .outdated)
        XCTAssertEqual(FanHelperService.status(silent: 5), .notResponding)
        XCTAssertEqual(FanHelperService.status(silent: nil), .notResponding)
        XCTAssertEqual(FanHelperService.status(running: 3), .ready)
        XCTAssertEqual(FanHelperService.status(running: 2), .outdated)
        let launchd = try plist("NetToysHelper/launchd.plist")
        XCTAssertEqual(launchd["Label"] as? String, contract.label)
        XCTAssertEqual(launchd["MachServices"] as? [String: Bool], [contract.machServiceName: true])
        for name in ["writeFanKey:value:reply:","neighborSnapshotWithReply:", "restartAudioWithReply:",
                     "setSandboxRecovery:reply:", "removeHelperWithReply:"] {
            XCTAssertNotNil(protocol_getMethodDescription(MacPowerToysHelperXPCProtocol.self,
                                                          NSSelectorFromString(name), true, true).name, name)
        }
    }

    @MainActor
    func testFanHelperAndFanRowWorkWithoutNetToys() async throws {
        XCTAssertNil(ToolRegistry.tool(for: "nettoys"))
        // Registration follows the helper's own status, not a tool switch.
        let helper = FanHelperService(refreshOnInit: false, readStatus: { _ in .ready })
        XCTAssertFalse(helper.isEnabled)
        await helper.refresh()
        XCTAssertTrue(helper.isEnabled)

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["powertoys/Core/FanControlService.swift", "powertoys/Core/FanHelperService.swift",
                     "powertoys/Core/MacPowerToysHelperXPC.swift", "NetToysHelper/NetToysHelperApp.swift",
                     "NetToysHelper/FanHelperDaemon.swift", "powertoys.xcodeproj/project.pbxproj"] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertFalse(source.contains("import NetToys"), path)
            XCTAssertFalse(source.contains("nettoys.git"), path)
        }

        // The Fan row reads and applies through its service; the fake keeps every write out of the real helper.
        let applied = Mutex<[FanPreset]>([])
        let service = FanControlService(readSnapshot: {
            FanSnapshot(fans: [FanReading(index: 0, actualRPM: 2400, maximumRPM: 5000, mode: "auto")],
                        profile: "auto", canControl: true)
        }, applyPreset: { preset, completion in applied.withLock { $0.append(preset) }; completion(nil) }, helper: helper)
        service.start(owner: "fan-without-nettoys")
        defer { service.stop(owner: "fan-without-nettoys") }
        await service.refresh()
        XCTAssertTrue(service.isAvailable)
        XCTAssertTrue(service.canControl)
        service.select(.max)
        for _ in 0..<100 where service.isChanging { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(applied.withLock { $0 }, [.max])
        XCTAssertEqual(service.selectedPreset, .max)
    }

    func testHelperRestoresAutoWhenTheManualClientIsLostOrSilent() {
        let store = FakeFanKeys()
        let clock = Mutex(0.0)
        let lease = FanManualLease(openStore: { store }, now: { clock.withLock { $0 } })
        let (appObject, probeObject) = (NSObject(), NSObject())
        defer { withExtendedLifetime((appObject, probeObject)) {} }
        let app = ObjectIdentifier(appObject)
        let probe = ObjectIdentifier(probeObject)

        lease.clientEnded(app)
        XCTAssertTrue(store.writes.isEmpty, "A client lost while Auto must cause no write")

        XCTAssertEqual(lease.write("Ftst", value: 1, client: app), "")
        XCTAssertEqual(lease.write("F0Md", value: 1, client: app), "")
        XCTAssertNotEqual(lease.write("F0Tg", value: 9_000, client: app), "")
        lease.clientEnded(probe)
        XCTAssertTrue(lease.hasOwner, "Another client ending must not touch the fans")
        lease.clientEnded(app)
        XCTAssertFalse(lease.hasOwner)
        XCTAssertEqual(store.values["F0Md"], 0)
        XCTAssertEqual(store.values["Ftst"], 0)

        XCTAssertEqual(lease.write("Ftst", value: 1, client: app), "")
        clock.withLock { $0 = FanManualLease.timeout - 1 }
        lease.expireIfIdle()
        XCTAssertTrue(lease.hasOwner)
        clock.withLock { $0 = FanManualLease.timeout + 1 }
        lease.expireIfIdle()
        XCTAssertFalse(lease.hasOwner, "A silent client loses manual control")
        XCTAssertEqual(store.values["Ftst"], 0)

        store.values["Ftst"] = nil
        for key in ["F0Md", "F1Md"] { XCTAssertEqual(lease.write(key, value: 1, client: app), "") }
        XCTAssertEqual(lease.write("F0Md", value: 0, client: app), "")
        XCTAssertTrue(lease.hasOwner, "Fan 1 is still manual")
        XCTAssertEqual(lease.write("F1Md", value: 0, client: app), "")
        XCTAssertFalse(lease.hasOwner, "Without Ftst, Auto ends with the last mode key")
    }

    /// A Mac without fans knows it before the first frame, never reads fans, and never writes or prompts.
    @MainActor
    func testNoFanMacShowsTemperatureFromTheStartAndNeverWrites() async throws {
        let applied = Mutex<[FanPreset]>([])
        let fanReads = Mutex(0)
        let service = FanControlService(readSnapshot: {
            fanReads.withLock { $0 += 1 }
            return FanSnapshot(fans: [], profile: nil, canControl: false)
        }, readTemperature: { FanTemperatures(cpu: 46, gpu: 41, hottest: 58) },
           applyPreset: { preset, completion in applied.withLock { $0.append(preset) }; completion(nil) }, hasNoFans: true)
        XCTAssertTrue(service.display.hasNoFans, "The first frame already knows there are no fans.")
        service.start(owner: "no-fans")
        defer { service.stop(owner: "no-fans") }
        await service.refresh()
        for preset in FanPreset.allCases { service.select(preset) }
        service.retry()
        await service.selectFromLink(.max)
        for _ in 0..<40 where service.display.temperatures == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(service.display.temperatureLine, "CPU avg 46 °C · warm")
        XCTAssertFalse(service.isChanging)
        XCTAssertEqual(applied.withLock { $0 }, [])
        XCTAssertEqual(fanReads.withLock { $0 }, 0)
    }

    /// Retry while the fans are read only reads them again instead of a selection that would do nothing.
    @MainActor
    func testRetryWhileReadOnlyReadsAgainAndNeverWrites() async throws {
        let applied = Mutex<[FanPreset]>([])
        let reads = Mutex(0)
        let service = FanControlService(readSnapshot: {
            reads.withLock { $0 += 1 }
            return nil
        }, applyPreset: { preset, completion in applied.withLock { $0.append(preset) }; completion(nil) })
        XCTAssertFalse(service.canControl)
        XCTAssertFalse(service.canRestoreAutomatic)
        service.retry()
        for _ in 0..<400 where reads.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(reads.withLock { $0 }, 1)
        XCTAssertFalse(service.isChanging)
        XCTAssertEqual(applied.withLock { $0 }, [])
    }

    @MainActor
    func testPendingManualCommandIsQueuedBeforeExitAuto() async throws {
        let helper = FanHelperService(refreshOnInit: false) { _ in .ready }
        await helper.refresh()
        let requests = Mutex<[(FanPreset, @Sendable (String?) -> Void)]>([])
        let service = FanControlService(readSnapshot: {
            FanSnapshot(fans: [FanReading(index: 0, actualRPM: 3000, maximumRPM: 5000, mode: "auto")],
                        profile: "auto", canControl: true)
        }, applyPreset: { preset, completion in requests.withLock { $0.append((preset, completion)) } }, helper: helper)
        service.start(owner: "pending-exit-test")
        defer { service.stop(owner: "pending-exit-test") }
        await service.refresh()
        service.select(.max)
        XCTAssertEqual(requests.withLock { $0.map { $0.0 } }, [.max])
        let exit = Task { try await service.restoreAutomaticOnExit() }
        for _ in 0..<100 {
            if requests.withLock({ $0.count }) == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let queued = requests.withLock { $0 }
        XCTAssertEqual(queued.map { $0.0 }, [.max, .auto])
        guard queued.count == 2 else { return }
        queued[0].1(nil)
        queued[1].1(nil)
        try await exit.value
        XCTAssertEqual(service.selectedPreset, .auto)
    }

    /// Sleep in the middle of a preset change unlocks the controls, wake applies the saved mode again, and a quit that
    /// was refused does the same.
    @MainActor
    func testSavedPresetComesBackAfterSleepDuringAChangeAndAfterARefusedQuit() async throws {
        let key = FanControlService.savedPresetKey
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(FanPreset.curve.rawValue, forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let helper = FanHelperService(refreshOnInit: false) { _ in .ready }
        await helper.refresh()
        let applied = Mutex<[FanPreset]>([])
        let held = Mutex<(@Sendable (String?) -> Void)?>(nil)
        let service = FanControlService(readSnapshot: {
            FanSnapshot(fans: [FanReading(index: 0, actualRPM: 3000, maximumRPM: 5000, mode: "auto")],
                        profile: "auto", canControl: true)
        }, applyPreset: { preset, completion in
            applied.withLock { $0.append(preset) }
            if preset == .max { held.withLock { $0 = completion } } else { completion(nil) }
        }, helper: helper)
        service.start(owner: "sleep-test")
        defer { service.stop(owner: "sleep-test") }
        await service.refresh()

        service.select(.max)
        XCTAssertTrue(service.isChanging)
        service.pauseForSleep()
        XCTAssertFalse(service.isChanging, "Sleep must not leave the picker locked")
        XCTAssertEqual(applied.withLock { $0 }, [.max, .auto])
        let late = held.withLock { $0 }
        late?(nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotEqual(service.selectedPreset, .max, "The change that sleep replaced no longer counts")

        await service.restoreSavedPreset(afterWake: true)
        XCTAssertEqual(service.selectedPreset, .curve)
        XCTAssertFalse(service.isChanging)

        try await service.restoreAutomaticOnExit()
        XCTAssertEqual(service.selectedPreset, .auto)
        await service.restoreSavedPreset()
        XCTAssertEqual(service.selectedPreset, .curve)
        XCTAssertEqual(applied.withLock { $0 }, [.max, .auto, .curve, .auto, .curve])
    }

    @MainActor
    func testFansGoBackToMacOSWhenTheLicenseEnds() async throws {
        let key = FanControlService.savedPresetKey
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(FanPreset.curve.rawValue, forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let helper = FanHelperService(refreshOnInit: false) { _ in .ready }
        await helper.refresh()
        let applied = Mutex<[FanPreset]>([])
        let service = FanControlService(readSnapshot: {
            FanSnapshot(fans: [FanReading(index: 0, actualRPM: 3000, maximumRPM: 5000, mode: "auto")],
                        profile: "auto", canControl: true)
        }, applyPreset: { preset, completion in
            applied.withLock { $0.append(preset) }
            completion(nil)
        }, helper: helper)
        var allowed = true
        service.isAllowed = { allowed }
        await service.restoreSavedPreset()
        XCTAssertEqual(service.selectedPreset, .curve)

        allowed = false
        await service.licenseChanged()
        XCTAssertEqual(service.selectedPreset, .auto, "The locked page says that macOS runs the fans")
        XCTAssertEqual(FanControlService.savedPreset, .curve, "The saved mode must stay for later")
        await service.restoreSavedPreset(afterWake: true)
        XCTAssertFalse(service.startBoost(), "A heat alert must not take the fans without a license")
        service.select(.max)
        await service.licenseChanged()
        XCTAssertEqual(applied.withLock { $0 }, [.curve, .auto], "Nothing may take the fans while the tool is locked")

        allowed = true
        await service.licenseChanged()
        XCTAssertEqual(applied.withLock { $0 }, [.curve, .auto, .curve], "A license must bring the saved mode back")
    }

    @MainActor
    func testExitRestorationWaitsAndRetainsControlAfterFailure() async throws {
        let helper = FanHelperService(refreshOnInit: false) { _ in .ready }
        await helper.refresh()
        let writes = FanExitWrites()
        let service = FanControlService(readSnapshot: {
            FanSnapshot(fans: [FanReading(index: 0, actualRPM: 3000, maximumRPM: 5000, mode: "auto")],
                        profile: "auto", canControl: true)
        }, applyPreset: { preset, completion in
            Task {
                do { try await writes.apply(preset); completion(nil) }
                catch { completion(error.localizedDescription) }
            }
        }, helper: helper)
        service.start(owner: "exit-test")
        defer { service.stop(owner: "exit-test") }
        await service.refresh()
        service.select(.max)
        for _ in 0..<100 where service.isChanging { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(service.selectedPreset, .max)

        let first = Task { try await service.restoreAutomaticOnExit() }
        for _ in 0..<100 {
            if await writes.hasPendingAuto { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(service.isChanging)
        service.select(.curve)
        XCTAssertEqual(service.selectedPreset, .max)
        await writes.finishAuto(failing: true)
        do { try await first.value; XCTFail("Quit must receive the restore error") }
        catch { XCTAssertEqual(error.localizedDescription, "Auto failed") }
        XCTAssertEqual(service.selectedPreset, .max)
        XCTAssertEqual(service.errorMessage, "Auto failed")

        let retry = Task { try await service.restoreAutomaticOnExit() }
        for _ in 0..<100 {
            if await writes.hasPendingAuto { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        await writes.finishAuto(failing: false)
        try await retry.value
        XCTAssertEqual(service.selectedPreset, .auto)
        XCTAssertFalse(service.isChanging)
        let recorded = await writes.presets
        XCTAssertEqual(recorded, [.max, .auto, .auto])
    }

    @MainActor
    func testFanDisplayCoalescesSamplesAndStopsWithItsOwner() async throws {
        let rpm = Mutex(3_000)
        let publications = Mutex<[ContinuousClock.Instant]>([])
        let service = FanControlService(readSnapshot: {
            let value = rpm.withLock { $0 += 1; return $0 }
            return FanSnapshot(fans: [FanReading(index: 0, actualRPM: Double(value), maximumRPM: 5_000, mode: "auto")],
                               profile: "auto", canControl: true)
        }, applyPreset: { _, completion in completion(nil) })
        @MainActor @Sendable func observe() async {
            withObservationTracking { _ = service.display } onChange: {
                publications.withLock { $0.append(.now) }
                Task { @MainActor in await observe() }
            }
        }
        await observe()
        service.start(owner: "fan-display-cap-test")
        defer { service.stop(owner: "fan-display-cap-test") }
        for _ in 0..<80 {
            await service.refresh()
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(300))
        let times = publications.withLock { $0 }
        XCTAssertGreaterThanOrEqual(times.count, 3)
        for (previous, current) in zip(times, times.dropFirst()) {
            XCTAssertGreaterThanOrEqual(previous.duration(to: current), .milliseconds(250))
        }
        XCTAssertTrue(service.display.status.hasPrefix(rpm.withLock { $0 }.formatted()))
        service.stop(owner: "fan-display-cap-test")
        XCTAssertEqual(service.pollOwnerCount, 0)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(publications.withLock { $0.count }, times.count)
    }

    func testPreparedFanTextAndIndependentAutomaticRecovery() {
        let snapshot = FanSnapshot(fans: [FanReading(index: 0, actualRPM: 3_472, maximumRPM: 5_777, mode: "manual")],
                                   profile: nil, canControl: false)
        let data = FanControlPresentation(snapshot: snapshot, canRestoreAutomatic: true)
        XCTAssertEqual(data.status, 3_472.formatted() + " RPM · 60%")
        XCTAssertNil(data.activePreset)
        XCTAssertTrue(data.canSelect(.auto))
        XCTAssertFalse(data.canSelect(.curve))
        XCTAssertFalse(data.canSelect(.max))
        for canControl in [false, true] {
            for canRestore in [false, true] {
                for changing in [false, true] {
                    for preset in FanPreset.allCases {
                        XCTAssertEqual(FanControlPresentation.canSelect(preset, canControl: canControl,
                                                                       canRestoreAutomatic: canRestore, isChanging: changing),
                                       !changing && (canControl || (preset == .auto && canRestore)))
                    }
                }
            }
        }
        XCTAssertEqual(FanControlPresentation().status, "— RPM · —%")
        XCTAssertEqual(FanControlService.minimumDisplayInterval, .milliseconds(250))
    }

    @MainActor
    func testFanViewStopsPollingWhileItsLayoutStaysMounted() async throws {
        let service = FanControlService.shared
        let owner = "fan-view-visibility-test"
        let host = NSHostingView(rootView: FanControlView(owner: owner)
            .environment(\.samIsVisible, false))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 338, height: 30),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close(); window.contentView = nil; service.stop(owner: owner) }
        for visible in [false, true, false, true, false] {
            host.rootView = FanControlView(owner: owner)
                .environment(\.samIsVisible, visible)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(service.pollOwnerCount, visible ? 1 : 0)
        }
    }

    @MainActor
    func testVisibleOwnersShareAndReleaseOnePoller() {
        let service = FanControlService.shared
        for _ in 0..<25 {
            service.start(owner: "fan-test-home")
            service.start(owner: "fan-test-window")
            XCTAssertEqual(service.pollOwnerCount, 1)

            service.stop(owner: "fan-test-home")
            XCTAssertEqual(service.pollOwnerCount, 1)
            service.stop(owner: "fan-test-window")
            XCTAssertEqual(service.pollOwnerCount, 0)
        }
    }

    @MainActor
    func testFirstFanReadMarksUnavailableDataAsResolved() async {
        let service = FanControlService.shared
        service.start(owner: "fan-test-read")
        await service.refresh()
        XCTAssertTrue(service.hasCompletedRead)
        service.stop(owner: "fan-test-read")
        XCTAssertEqual(service.pollOwnerCount, 0)
    }

    func testRealFanTextReportsRPMAndPercentWithoutClaimingControl() throws {
        let sample = """
        Number of fans: 2.0

        0: Fan #0
        Actual speed: 3462.0
        Minimal speed: 1350.0
        Maximum speed: 5777.0
        Target speed: 3466.0
        Mode: forced

        1: Fan #1
        Actual speed: 3482.0
        Minimal speed: 1350.0
        Maximum speed: 5777.0
        Target speed: 3466.0
        Mode: forced
        """
        let snapshot = try XCTUnwrap(FanCommand.parseStatsFans(sample))

        XCTAssertEqual(snapshot.fans.map(\.index), [0, 1])
        XCTAssertEqual(snapshot.averageRPM, 3_472)
        XCTAssertEqual(snapshot.utilization, 60)
        XCTAssertFalse(snapshot.canControl)
        XCTAssertNil(snapshot.detectedPreset)
        XCTAssertTrue(snapshot.hasExternalManualControl)
    }

    func testReportedFanPresetDistinguishesAutomaticFromExternalControl() {
        func snapshot(_ modes: [String?]) -> FanSnapshot {
            FanSnapshot(fans: modes.enumerated().map {
                FanReading(index: $0.offset, actualRPM: 3_000, maximumRPM: 5_000, mode: $0.element)
            }, profile: nil, canControl: false)
        }
        XCTAssertEqual(FanControlView.reportedPreset(snapshot(["auto", "system"]), selectedPreset: nil), .auto)
        let cases: [[String?]] = [["manual"], ["forced"], ["auto", "manual"], ["unknown 2"], [nil], []]
        for modes in cases {
            XCTAssertNil(FanControlView.reportedPreset(snapshot(modes), selectedPreset: nil))
        }
        XCTAssertEqual(FanControlView.reportedPreset(snapshot(["manual"]), selectedPreset: .curve), .curve)
        XCTAssertNil(FanControlView.reportedPreset(nil, selectedPreset: nil))

        XCTAssertTrue(FanControlPresentation(snapshot: snapshot(["auto"])).ignoresPagePicks, "On Auto the page's picks do nothing")
        XCTAssertFalse(FanControlPresentation(snapshot: snapshot(["manual"]), selectedPreset: .curve).ignoresPagePicks)
        XCTAssertFalse(FanControlPresentation().ignoresPagePicks, "Unknown before the first read")
    }

    func testNativeSMCFanDecodingAndKernelLayout() {
        XCTAssertTrue(NativeFanReader.hasExpectedLayout)
        XCTAssertEqual(NativeFanReader.decodeNumber([2], type: "ui8 "), 2)
        XCTAssertEqual(NativeFanReader.decodeNumber([0x00, 0x60, 0x58, 0x45], type: "flt "), 3_462)
        XCTAssertEqual(NativeFanReader.decodeNumber([0x36, 0x18], type: "fpe2"), 3_462)
        XCTAssertEqual(NativeFanReader.decodeNumber([0x12, 0x34], type: "ui16", littleEndianIntegers: true), 0x3412)
        XCTAssertEqual(NativeFanReader.decodeNumber([0x12, 0x34], type: "ui16", littleEndianIntegers: false), 0x1234)
        XCTAssertNil(NativeFanReader.decodeNumber([0x12], type: "ui16"))
        XCTAssertEqual(NativeFanReader.encodeNumber(3_462, type: "fpe2"), [0x36, 0x18])
        XCTAssertEqual(NativeFanReader.encodeNumber(3_462, type: "flt "), [0x00, 0x60, 0x58, 0x45])
        XCTAssertNil(NativeFanReader.encodeNumber(100_000, type: "fpe2"))
    }

    func testHelperWritesOnlyFanKeysInsideTheFanRange() {
        let store = FakeFanKeys()
        XCTAssertNil(FanKeyPolicy.refusal(for: "Ftst", value: 1, store: store))
        XCTAssertNil(FanKeyPolicy.refusal(for: "F1Md", value: 1, store: store))
        XCTAssertNil(FanKeyPolicy.refusal(for: "F0Tg", value: 5_777, store: store))
        XCTAssertNotNil(FanKeyPolicy.refusal(for: "F0Tg", value: 5_778, store: store))
        XCTAssertNotNil(FanKeyPolicy.refusal(for: "F0Tg", value: 1_000, store: store))
        XCTAssertNotNil(FanKeyPolicy.refusal(for: "F2Md", value: 1, store: store), "Only fans below FNum")
        XCTAssertNotNil(FanKeyPolicy.refusal(for: "F0Md", value: 2, store: store))
        XCTAssertNotNil(FanKeyPolicy.refusal(for: "Ftst", value: .nan, store: store))
        for key in ["CHTE", "F0Mx", "F0Mn", "BCLM", "Ftst0"] {
            XCTAssertNotNil(FanKeyPolicy.refusal(for: key, value: 0, store: store), key)
        }
        XCTAssertEqual(NativeFanReader.encodeNumber(1, type: "ui8 "), [1])
        XCTAssertNil(NativeFanReader.encodeNumber(1.5, type: "ui8 "))
    }

    /// One point at 50 °C: a straight line to the locked end, so expected speeds are easy to read.
    private static let straight = FanCurve(points: [.init(celsius: 50, speed: 0)])

    func testCoolRampsBetweenFanMinimumAndMaximumWithSmoothSteps() {
        let target = { (celsius: Double, previous: Double?) in
            FanDriver.coolTarget(speed: Self.straight.speed(at: celsius), previous: previous, minimum: 1_350, maximum: 5_777)
        }
        XCTAssertEqual(target(40, nil), 1_350)
        XCTAssertEqual(target(50, 1_350), 1_350, "A 50 °C average and below stays at the fan minimum")
        XCTAssertEqual(target(65, 3_500), 3_564, "Halfway between 50 and 80 °C is half the range")
        XCTAssertEqual(target(85, 5_700), 5_777)
        XCTAssertEqual(target(79, 1_350), 1_450, "Rises at most 100 RPM per tick")
        XCTAssertEqual(target(80, 1_350), 2_850, "A full-speed request climbs at Max's 1500 RPM per tick")
        XCTAssertEqual(target(40, 5_777), 5_727, "Falls at most 50 RPM per tick")
        XCTAssertEqual(target(40, 1_400), 1_350)
        XCTAssertEqual(FanDriver.step(toward: 5_777, from: 1_350, rise: FanDriver.maxRise, fall: FanDriver.maxRise,
                                      minimum: 1_350, maximum: 5_777), 2_850, "Max climbs 1500 RPM per tick")
    }

    func testKeepHoldsTheTargetWithoutWindupOrHunting() {
        var hold = FanHold(target: 70)
        XCTAssertEqual(FanHold(target: 99).target, FanHold.range.upperBound, "Targets stay in the safe range")
        XCTAssertEqual(hold.next(celsius: 80), FanHold.ramp, accuracy: 1e-9, "Speed moves at most one ramp step a tick")
        for _ in 0..<600 { _ = hold.next(celsius: 95) }
        XCTAssertEqual(hold.speed, 1, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(hold.integral, 1, "Learning stops at full speed")
        for tick in 1...50 {
            XCTAssertEqual(hold.next(celsius: 60), 1 - Double(tick) * 0.01, accuracy: 1e-9,
                           "Cooling must start immediately and fall one percentage point per tick")
        }
        var cool = FanHold(target: 70)
        for _ in 0..<600 { _ = cool.next(celsius: 50) }
        XCTAssertEqual(cool.speed, 0, accuracy: 1e-9)
        XCTAssertEqual(cool.integral, 0, accuracy: 1e-9, "Below the target the fans rest at minimum")
        XCTAssertEqual(FanDriver.keepTarget(speed: 0, celsius: 81, previous: 5_700, minimum: 1_350, maximum: 5_777),
                       5_777, "The locked full speed from an 80 °C average wins over Keep")
        XCTAssertEqual(FanDriver.keepTarget(speed: 0, celsius: 60, forced: true, previous: 5_700, minimum: 1_350,
                                            maximum: 5_777), 5_777, "The hottest-core safety wins over Keep")
    }

    func testHoldDisplayCurveRisesThroughTheBand() {
        let curve = FanHold.displayCurve(target: 62)
        XCTAssertEqual(curve.speed(at: 56), 0, accuracy: 1e-9)
        XCTAssertEqual(curve.speed(at: 62), 0.5, accuracy: 1e-9)
        XCTAssertEqual(curve.speed(at: 70), 1, accuracy: 1e-9)
        XCTAssertLessThan(curve.speed(at: 58), 0.1, "Eased: still low 4 °C under the target")
        XCTAssertEqual(curve.speed(at: 40), 0, accuracy: 1e-9, "Flat below the band")
        XCTAssertEqual(curve.speed(at: 75), 1, accuracy: 1e-9, "Flat above the band")
        let speeds = stride(from: 30.0, through: 90.0, by: 0.25).map(curve.speed(at:))
        XCTAssertEqual(speeds, speeds.sorted(), "Speed never falls as the temperature rises")
    }

    func testKeepTakesOverHotFansWithoutADip() {
        let (minimum, maximum) = (1_350.0, 5_777.0)
        var hold = FanHold(target: 65, speed: (4_000 - minimum) / (maximum - minimum))
        var rpm = 4_000.0
        for celsius in stride(from: 75.0, to: 65.5, by: -0.05) {
            let next = FanDriver.keepTarget(speed: hold.next(celsius: celsius), celsius: celsius, previous: rpm,
                                            minimum: minimum, maximum: maximum)
            XCTAssertGreaterThanOrEqual(next, 4_000, "Over the target the fans never drop below where they were (\(celsius) °C)")
            rpm = next
        }
        let learned = hold.integral
        hold.retarget(68)
        XCTAssertEqual(hold.integral, learned, "A new target keeps the learned speed")
        XCTAssertEqual(hold.target, 68)
    }

    func testCurveAndKeepAreNeverOnTogether() throws {
        let name = "FanHoldTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        FanHold.save(66, defaults)
        XCTAssertEqual(FanHold.savedTarget(defaults), 66)
        FanCurve(points: [.init(celsius: 60, speed: 0.3)]).save(defaults)
        XCTAssertNil(FanHold.savedTarget(defaults), "Picking a curve turns Keep off")
        FanHold.save(60, defaults)
        FanCurve.standard.save(defaults)
        XCTAssertNil(FanHold.savedTarget(defaults), "Resetting to the standard curve also turns Keep off")
        FanHold.save(60, defaults)
        FanCurvePreset.quiet.pick(defaults)
        XCTAssertNil(FanHold.savedTarget(defaults), "Picking a preset card turns Keep off")
        XCTAssertEqual(FanCurve.load(defaults), FanCurvePreset.quiet.curve, "Cool follows the picked preset")
        FanCurve(points: [.init(celsius: 55, speed: 0.2)]).save(defaults)
        XCTAssertEqual(FanCurvePreset.saved(defaults), .custom, "Editing a point turns the pick into Custom")
        FanCurvePreset.cool.pick(defaults)
        FanCurvePreset.custom.pick(defaults)
        XCTAssertEqual(FanCurve.load(defaults).points.first?.celsius, 55, "Custom keeps the user's own curve")
    }

    func testPresetsStayQuietAtIdleAndRampBeforeTheLockedEnd() throws {
        for preset in FanCurvePreset.allCases {
            guard let curve = preset.curve else { continue }
            XCTAssertEqual(curve.speed(at: 45), 0, "\(preset.name) rests at the minimum at idle")
            XCTAssertGreaterThan(curve.speed(at: 75), 0.25, "\(preset.name) is well up before the locked end")
        }
        let quiet = try XCTUnwrap(FanCurvePreset.quiet.curve)
        XCTAssertEqual(quiet.speed(at: 62), 0, "Quiet rests at the minimum through normal work")
        XCTAssertLessThan(quiet.speed(at: 70), 0.2, "Quiet stays low at 70 °C")
    }

    func testPresetsAreCurvesAndRetiredPicksMove() throws {
        XCTAssertEqual(FanCurvePreset.allCases, [.quiet, .balanced, .cool, .custom], "Silent and Steady are gone")
        let name = "FanPresetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        for preset in FanCurvePreset.allCases {
            preset.pick(defaults)
            XCTAssertNil(FanHold.activeTarget(defaults), "\(preset.name) is a curve, not a Hold")
        }
        FanCurvePreset.balanced.pick(defaults)
        XCTAssertEqual(FanCurve.load(defaults), FanCurve.standard, "A saved Balanced pick gets the new curve")
        FanHold.save(55, defaults)
        XCTAssertEqual(FanHold.activeTarget(defaults), 55, "A Hold the user sets drives the fans")

        FanHold.save(48, defaults)
        XCTAssertEqual(FanHold.savedTarget(defaults), 48, "Hold accepts 48 °C")
        XCTAssertEqual(FanHold(target: 48).target, 48)
        XCTAssertTrue(FanHold.range.contains(48))

        for (old, new) in [("silent", FanCurvePreset.quiet), ("steady", .cool)] {
            defaults.set(old, forKey: FanCurvePreset.storageKey)
            XCTAssertNotNil(FanCurvePreset.migrateRetired(defaults))
            XCTAssertEqual(FanCurvePreset.saved(defaults), new, "\(old) moves to \(new.name)")
            XCTAssertNil(FanCurvePreset.migrateRetired(defaults), "Runs once")
        }
        XCTAssertEqual(FanPreset.allCases.map(\.rawValue), ["Auto", "Curve", "Max"])
        XCTAssertEqual(FanPreset(name: "Cool"), .curve, "A saved Cool or a fan/cool link means Curve")
        XCTAssertEqual(FanPreset(name: "Max"), .max)
    }

    func testFanInputFiltersDropoutsTakesTheHigherRequestAndForcesFullOnlyAfterTenHotSeconds() {
        let reading = FanTemperatures.reading(cpu: [60, 70, -4, 0, 40, 4, 150], gpu: [50, 40, 0])
        XCTAssertEqual(reading, FanTemperatures(cpu: 65, gpu: 50, hottest: 70), "Dropout readings never count")
        let burning = FanTemperatures.reading(["Tp01": 112, "Te01": 111, "TH0a": 129])
        XCTAssertEqual(burning.hottest, 112, "The safety still sees a chip past 110 °C")
        XCTAssertEqual(burning.cpu, 111.5)
        XCTAssertNil(burning.celsius(.ssd), "Only the dies count past 110 °C")

        let curve = FanCurvePreset.quiet.curve ?? .standard
        var input = FanInput()
        input.update(FanTemperatures(cpu: 55, gpu: 68, hottest: 95))
        XCTAssertEqual(input.driving?.name, FanInput.gpuName)
        XCTAssertEqual(input.speed(curve), curve.speed(at: 68), "The higher of the two requests wins")
        for second in 2...9 {
            input.update(FanTemperatures(cpu: 55, gpu: nil, hottest: 95))
            XCTAssertFalse(input.forcesFull, "Not yet at \(second) s")
        }
        input.update(FanTemperatures(cpu: 55, gpu: nil, hottest: 95))
        XCTAssertTrue(input.forcesFull, "10 s in a row at 90 °C or more forces full speed")
        XCTAssertEqual(input.speed(curve), 1)
        input.update(FanTemperatures(cpu: 55, gpu: nil, hottest: 87))
        XCTAssertTrue(input.forcesFull, "Holds until the hottest core is under 85 °C")
        input.update(FanTemperatures(cpu: 55, gpu: nil, hottest: 84))
        XCTAssertFalse(input.forcesFull)

        var spiky = FanInput()
        for celsius in Array(repeating: 95.0, count: 9) + [89] + Array(repeating: 95.0, count: 9) {
            spiky.update(FanTemperatures(cpu: 55, gpu: nil, hottest: celsius))
        }
        XCTAssertFalse(spiky.forcesFull, "One second under 90 °C restarts the count")

        var average = FanInput()
        average.update(FanTemperatures(cpu: 50, gpu: nil, hottest: 50))
        average.update(FanTemperatures(cpu: 70, gpu: nil, hottest: 70))
        XCTAssertEqual(average.cpu ?? 0, 50 + 20 * (1 - exp(-1.0 / 30)), accuracy: 1e-9, "A 30 s average at the 1 s tick")
    }

    func testFullSpeedIsLoggedOnlyWhenItLasts() {
        var input = FanInput()
        var notes: [String] = []
        func tick(_ hottest: Double, times: Int = 1) {
            for _ in 0..<times {
                var next = input
                next.update(FanTemperatures(cpu: 55, gpu: nil, hottest: hottest))
                if let note = FanInput.fullSpeedNote(from: input, to: next) { notes.append(note) }
                input = next
            }
        }
        tick(95, times: 30)
        tick(80)
        XCTAssertEqual(notes, [], "A 20 s full-speed spell is not logged")
        tick(95, times: 75)
        XCTAssertEqual(notes.count, 1, "A full-speed spell is logged once it lasts \(Int(FanInput.lastingSeconds)) s")
        tick(80)
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.last?.contains("back to the curve") == true)
    }

    func testPickedSensorDrivesTheCurveFallsBackWhenMissingAndKeepsTheSafety() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "fan-sensor-test"))
        defer { defaults.removePersistentDomain(forName: "fan-sensor-test") }
        XCTAssertEqual(FanSensor.saved(defaults), .automatic, "Nothing saved means Automatic")
        FanSensor.ssd.save(defaults)
        XCTAssertEqual(FanSensor.saved(defaults), .ssd)
        defaults.set("gone", forKey: FanSensor.storageKey)
        XCTAssertEqual(FanSensor.saved(defaults), .automatic, "An unknown saved name falls back to Automatic")

        let reading = FanTemperatures.reading(["Tp01": 70, "Te01": 50, "Tg01": 60, "TH0a": 36, "TH0b": 38, "TB0T": 33, "TW0P": 0])
        XCTAssertEqual(reading.celsius(.performanceCores), 70)
        XCTAssertEqual(reading.celsius(.ssd), 38, "The hottest SSD key")
        XCTAssertNil(reading.celsius(.wifi), "A dropout reads as no sensor")
        XCTAssertEqual(reading.celsius(.automatic), 60, "Automatic is the hotter of the CPU and GPU averages")

        let curve = FanCurve.standard
        var input = FanInput()
        input.update(reading, sensor: .ssd)
        XCTAssertEqual(input.driving?.name, FanSensor.ssd.name)
        XCTAssertEqual(input.speed(curve), curve.speed(at: 38), "The SSD drives the curve")
        input.update(reading, sensor: .wifi)
        XCTAssertEqual(input.driving?.celsius ?? 0, 60, accuracy: 1, "A sensor with no reading falls back to Automatic")
        for _ in 0..<10 { input.update(FanTemperatures(cpu: 50, gpu: nil, hottest: 95, others: [.ssd: 35]), sensor: .ssd) }
        XCTAssertTrue(input.forcesFull)
        XCTAssertEqual(input.speed(curve), 1, "The hottest-core safety wins over a cool SSD")

        var warm = FanInput()
        warm.update(FanTemperatures(cpu: 79, gpu: nil, hottest: 89, others: [.ssd: 35]), sensor: .ssd)
        XCTAssertEqual(warm.speed(curve), curve.speed(at: 35), "Under the locked end the picked sensor decides")
        var hot = FanInput()
        hot.update(FanTemperatures(cpu: 80, gpu: nil, hottest: 89, others: [.ssd: 35]), sensor: .ssd)
        XCTAssertFalse(hot.forcesFull)
        XCTAssertEqual(hot.speed(curve), 1, "The locked 80 °C end holds whatever is picked")
    }

    func testSavedCurveAndHoldMoveToTheAverageScaleOnce() throws {
        let name = "FanScaleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let old = Data(#"{"points":[{"speed":0.32,"celsius":60},{"speed":0.59,"celsius":83}]}"#.utf8)
        defaults.set(old, forKey: FanCurve.storageKey)
        defaults.set(70.0, forKey: FanHold.storageKey)
        XCTAssertNotNil(FanCurve.migrateToAverageScale(defaults))
        XCTAssertEqual(FanCurve.custom(defaults).points.map(\.celsius), [49, 67])
        XCTAssertEqual(FanCurve.custom(defaults).points.map(\.speed), [0.32, 0.59])
        XCTAssertEqual(FanHold.savedTarget(defaults), 57)
        XCTAssertNil(FanCurve.migrateToAverageScale(defaults), "Runs once")
        XCTAssertEqual(FanCurve.custom(defaults).points.map(\.celsius), [49, 67])
    }

    func testKeepNeverChangesSpeedInsideTheBand() {
        var hold = FanHold(target: 65, speed: 0.4)
        let (speed, integral) = (hold.speed, hold.integral)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<1_000 {
            XCTAssertEqual(hold.next(celsius: .random(in: 62...68, using: &generator)), speed, "Inside ±3 °C the fans hold")
        }
        XCTAssertEqual(hold.integral, integral, "Inside the band nothing is learned")
        XCTAssertGreaterThan(hold.next(celsius: 68.5), speed, "Over the band it corrects")
    }

    func testKeepSettlesOnASimpleHeatModel() {
        var hold = FanHold(target: 70)
        var celsius = 80.0
        var history: [Double] = []
        for _ in 0..<900 {
            let speed = hold.next(celsius: celsius)
            celsius += (85 - celsius) * 0.02 - speed * 0.6 * 0.02 * 40
            history.append(celsius)
        }
        let last = history.suffix(120)
        XCTAssertTrue(last.allSatisfy { abs($0 - 70) <= FanHold.band }, "Settles inside the band")
        XCTAssertLessThan(last.max()! - last.min()!, 0.1, "Does not hunt once settled")
    }

    func testCoolCurveKeepsSpeedRisingAndFollowsEditedPoints() {
        let curve = FanCurve(points: [.init(celsius: 75, speed: 0.4), .init(celsius: 50, speed: 0.6),
                                      .init(celsius: 85, speed: 2), .init(celsius: 50, speed: 0.1)])
        XCTAssertEqual(curve.points.map(\.celsius), [50, 75], "Sorted, repeated and locked-zone temperatures dropped")
        XCTAssertEqual(curve.points.map(\.speed), [0.6, 0.6], "Speed never falls")
        XCTAssertEqual(FanCurve(points: [.init(celsius: 82, speed: 0.5)]), .standard, "No point left falls back to Cool")
        XCTAssertEqual(FanDriver.coolTarget(speed: curve.speed(at: 77.5), previous: 5_777, minimum: 1_350, maximum: 5_777),
                       5_727, "An edited curve still falls at most 50 RPM per tick")
        XCTAssertFalse(FanCurve.standard.isEdited)
    }

    func testCoolCurveIsSmoothRisingAndEndsAtTheLockedPoint() {
        let curve = FanCurve(points: [.init(celsius: 40, speed: 0.33), .init(celsius: 60, speed: 0.35),
                                      .init(celsius: 75, speed: 0.4)])
        let samples = stride(from: 30.0, through: 100.0, by: 0.5).map(curve.speed(at:))
        XCTAssertEqual(samples, samples.sorted(), "Never falls")
        XCTAssertTrue(stride(from: 40.0, through: 75.0, by: 0.5).allSatisfy { (0.33...0.4).contains(curve.speed(at: $0)) },
                      "No overshoot between points")
        XCTAssertTrue((0.4...1).contains(curve.speed(at: 78)), "Rises from the last point to the locked end")
        XCTAssertEqual(curve.speed(at: 80), 1, "Full speed from an 80 °C average whatever the curve says")
        XCTAssertEqual(curve.speed(at: 100), 1)
        XCTAssertEqual(Self.straight.speed(at: 65), 0.5, accuracy: 0.0001, "Two points stay a straight line")
    }

    func testFanCommandBoundsProcessOutputWithoutHardwareAccess() {
        XCTAssertThrowsError(try FanCommand.run("/usr/bin/printf", ["%262145s", "x"])) { error in
            XCTAssertEqual(error.localizedDescription, "The fan helper returned too much data.")
        }
    }

    func testFanCommandStopsProcessThatIgnoresTermination() {
        let started = Date()
        XCTAssertThrowsError(try FanCommand.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 30"]))
        XCTAssertLessThan(Date().timeIntervalSince(started), 9)
    }
}

private actor FanExitWrites {
    var presets: [FanPreset] = []
    private var pendingAuto: CheckedContinuation<Void, any Error>?
    var hasPendingAuto: Bool { pendingAuto != nil }
    func apply(_ preset: FanPreset) async throws {
        presets.append(preset)
        if preset == .auto {
            try await withCheckedThrowingContinuation { pendingAuto = $0 }
        }
    }
    func finishAuto(failing: Bool) {
        if failing { pendingAuto?.resume(throwing: Failure()) }
        else { pendingAuto?.resume() }
        pendingAuto = nil
    }
    private struct Failure: LocalizedError {
        var errorDescription: String? { "Auto failed" }
    }
}

/// Two fans with this Mac's real ranges (M4 Pro: 1350-5777 RPM), all in Auto.
private final class FakeFanKeys: FanKeyStore, @unchecked Sendable {
    var values: [String: Double] = ["FNum": 2, "Ftst": 0, "F0Md": 0, "F1Md": 0, "F0Tg": 1_350, "F1Tg": 1_350,
                                    "F0Mn": 1_350, "F1Mn": 1_350, "F0Mx": 5_777, "F1Mx": 5_777]
    var writes: [String] = []

    func number(_ key: String) -> Double? { values[key] }

    func write(_ key: String, value: Double) -> String? {
        writes.append(key)
        values[key] = value
        return nil
    }
}
