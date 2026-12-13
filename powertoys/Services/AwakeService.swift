import Darwin
import Foundation
import IOKit.pwr_mgt
import Observation

@Observable
@MainActor
final class AwakeService {
    static let shared = AwakeService()
    static weak var current: AwakeService?

    private(set) var configuration: AwakeConfiguration
    private(set) var remaining: TimeInterval?
    private(set) var assertionError: String?

    private var assertionID = IOPMAssertionID(0)
    private var timer: Timer?
    private var timedDeadline: ContinuousClock.Instant?
    private let key = "awake.configuration.v1"

    var isActive: Bool { configuration.mode != .passive && assertionID != 0 }
    var statusText: String {
        guard configuration.mode != .passive else { return "Awake is off" }
        if let remaining { return "\(configuration.mode.title) · \(Self.duration(remaining)) remaining" }
        return configuration.mode.title
    }

    /// The one status both menu-bar panel Awake rows show.
    var panelStatus: String {
        guard configuration.mode != .passive else { return "Off" }
        guard isActive else { return "Not active" }
        guard let remaining else { return "On" }
        let seconds = max(Int(remaining), 0)
        return String(format: "%d:%02d:%02d left", seconds / 3_600, seconds / 60 % 60, seconds % 60)
    }

    private init() {
        configuration = Self.restored(UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(AwakeConfiguration.self, from: $0) }
            ?? AwakeConfiguration())
        Self.current = self
        if configuration.mode == .timed, let expiry = configuration.expiresAt {
            timedDeadline = .now.advanced(by: .seconds(max(0, expiry.timeIntervalSinceNow)))
        }
        NotificationCenter.default.addObserver(forName: .toolActionRequested, object: nil, queue: .main) { [weak self] note in
            guard let self, let action = note.object as? ToolActionID else { return }
            let parameters = AwakeService.stringParameters(note.userInfo)
            Task { @MainActor [self, action, parameters] in
                self.handle(action, parameters: parameters)
            }
        }
        if SettingsManager.shared.isToolEnabled("awake") {
            applyConfiguration()
        }
    }

    var timerOwnerCount: Int { timer == nil ? 0 : 1 }
    var assertionOwnerCount: Int { assertionID == 0 ? 0 : 1 }

    /// A saved process ID can name another process after a relaunch or reboot, so a process-bound session ends at launch.
    static func restored(_ saved: AwakeConfiguration) -> AwakeConfiguration {
        guard saved.attachedProcessID != nil else { return saved }
        var configuration = saved
        configuration.mode = .passive
        configuration.expiresAt = nil
        configuration.attachedProcessID = nil
        return configuration
    }

    /// The router adds a Bool `activateApp`, so a cast of the whole dictionary to strings always fails.
    nonisolated static func stringParameters(_ userInfo: [AnyHashable: Any]?) -> [String: String] {
        (userInfo ?? [:]).reduce(into: [String: String]()) { result, entry in
            if let key = entry.key as? String, let value = entry.value as? String { result[key] = value }
        }
    }

    func setMode(_ mode: AwakeMode, duration: TimeInterval? = nil, until date: Date? = nil) {
        switch mode {
        case .passive, .indefinite:
            configuration.expiresAt = nil
            timedDeadline = nil
            if mode == .passive { configuration.attachedProcessID = nil }
        case .timed:
            let requestedSeconds = duration ?? configuration.intervalSeconds
            guard Self.isValidDuration(requestedSeconds) else {
                LogManager.shared.warning("Ignored an invalid Awake duration.", source: "Awake")
                return
            }
            let seconds = max(1, requestedSeconds)
            configuration.intervalSeconds = seconds
            configuration.expiresAt = Date().addingTimeInterval(seconds)
            timedDeadline = .now.advanced(by: .seconds(seconds))
        case .until:
            configuration.expiresAt = date ?? configuration.expiresAt ?? Date().addingTimeInterval(3600)
            timedDeadline = nil
        }
        configuration.mode = mode
        applyConfiguration()
    }

    static func isValidDuration(_ seconds: TimeInterval) -> Bool {
        // ponytail: cap timed intervals at 68 years (Int32.max seconds); use Indefinite for longer sessions. Raise it only when a user asks for a longer timed session.
        seconds.isFinite && (0...TimeInterval(Int32.max)).contains(seconds)
    }

    /// A saved interval under a minute (a 2 s URL or CLI session) would make the picker start a near-instant session.
    static func pickerSeconds(_ saved: TimeInterval) -> Int {
        isValidDuration(saved) && saved >= 60 ? Int(saved) : 1_800
    }

    func setKeepDisplayOn(_ enabled: Bool) {
        configuration.keepDisplayOn = enabled
        applyConfiguration()
    }

    @discardableResult
    func attach(to processID: Int32?) -> Bool {
        if let processID, !Self.canAttach(to: processID) { return false }
        configuration.attachedProcessID = processID
        applyConfiguration()
        return true
    }

    func setPresets(_ presets: [TimeInterval]) {
        configuration.presets = Array(Set(presets.filter { $0 >= 60 && Self.isValidDuration($0) }))
            .sorted().prefix(8).map { $0 }
        save()
    }

    func toggle() {
        setMode(configuration.mode == .passive ? .indefinite : .passive)
    }

    func shutdown() {
        timer?.invalidate()
        timer = nil
        releaseAssertion()
    }

    func resume() {
        applyConfiguration()
    }

    private func applyConfiguration() {
        releaseAssertion()
        assertionError = nil

        if configuration.mode == .timed, timedDeadline == nil {
            timedDeadline = .now.advanced(by: .seconds(max(1, configuration.intervalSeconds)))
            configuration.expiresAt = Date().addingTimeInterval(max(1, configuration.intervalSeconds))
        }

        if configuration.mode == .timed,
           let timedDeadline,
           ContinuousClock.now >= timedDeadline {
            configuration.mode = .passive
            configuration.expiresAt = nil
            configuration.attachedProcessID = nil
            self.timedDeadline = nil
        }

        if configuration.mode == .until, let expiry = configuration.expiresAt, expiry <= Date() {
            configuration.mode = .passive
            configuration.expiresAt = nil
            configuration.attachedProcessID = nil
        }

        guard configuration.mode != .passive else {
            remaining = nil
            save()
            scheduleTimer()
            return
        }

        let assertionType = configuration.keepDisplayOn
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep
            : kIOPMAssertionTypePreventUserIdleSystemSleep
        if DemoMode.blocks("awake.assertion") {
            assertionID = 1
        } else {
            let result = IOPMAssertionCreateWithName(
                assertionType as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "MacPowerToys Awake is active" as CFString,
                &assertionID
            )
            if result != kIOReturnSuccess {
                assertionID = 0
                assertionError = "macOS could not create the power assertion (\(result))."
            }
        }
        updateRemaining()
        save()
        scheduleTimer()
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        if !DemoMode.blocks("awake.release") { IOPMAssertionRelease(assertionID) }
        assertionID = 0
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard Self.requiresTimer(configuration) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor [self] in self.tick() }
        }
        timer?.tolerance = 0.2
    }

    static func requiresTimer(_ configuration: AwakeConfiguration) -> Bool {
        guard configuration.mode != .passive else { return false }
        return configuration.mode != .indefinite || configuration.attachedProcessID != nil
    }

    static func processIsRunning(_ processID: Int32) -> Bool {
        guard processID > 0 else { return false }
        return kill(processID, 0) == 0 || errno == EPERM
    }

    /// launchd (PID 1) never exits, so a session tied to it would never end.
    static func canAttach(to processID: Int32) -> Bool {
        processID > 1 && processIsRunning(processID)
    }

    private func tick() {
        if let processID = configuration.attachedProcessID, !Self.processIsRunning(processID) {
            setMode(.passive)
            return
        }
        switch configuration.mode {
        case .timed:
            if let timedDeadline, ContinuousClock.now >= timedDeadline {
                setMode(.passive)
                return
            }
        case .until:
            if let expiry = configuration.expiresAt, expiry <= Date() {
                setMode(.passive)
                return
            }
        case .passive, .indefinite:
            break
        }
        updateRemaining()
    }

    private func updateRemaining() {
        switch configuration.mode {
        case .timed:
            remaining = timedDeadline.map { deadline in
                let components = ContinuousClock.now.duration(to: deadline).components
                return max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
            }
        case .until:
            remaining = configuration.expiresAt.map { max(0, $0.timeIntervalSinceNow) }
        case .passive, .indefinite:
            remaining = nil
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(configuration), forKey: key)
    }

    func handle(_ action: ToolActionID, parameters: [String: String], toolEnabled: Bool? = nil) {
        // A disabled Awake must never hold a power assertion, whatever URL or Raycast asks.
        guard toolEnabled ?? SettingsManager.shared.isToolEnabled("awake") else { return }
        let seconds = action == .awakeTimed ? parameters["seconds"] : nil
        let date = action == .awakeUntil ? parameters["date"] : nil
        // URL values get the command line's checks, so bad input changes nothing and shows no error.
        guard DeepLinkHandler.awakeArgumentsAreValid(timeLimit: seconds, expireAt: date, displayOn: nil) else {
            LogManager.shared.warning("Ignored \(action.rawValue) with an invalid time or date.", source: "Awake")
            return
        }
        switch action {
        case .awakeToggle: toggle()
        case .awakeIndefinite: setMode(.indefinite)
        case .awakeTimed: setMode(.timed, duration: seconds.flatMap(TimeInterval.init) ?? 1800)
        case .awakeUntil: setMode(.until, until: date.flatMap(DeepLinkHandler.parseDate))
        default: break
        }
    }

    private static let presetFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func presetLabel(_ seconds: TimeInterval) -> String {
        guard isValidDuration(seconds) else { return duration(0) }
        return presetFormatter.string(from: seconds) ?? duration(seconds)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard isValidDuration(seconds) else { return "00:00" }
        let value = max(0, Int(seconds.rounded()))
        let hours = value / 3600
        let minutes = (value % 3600) / 60
        let remainingSeconds = value % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds) }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}
