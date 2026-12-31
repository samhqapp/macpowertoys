import Darwin
import Foundation
import os

/// When to restart a stuck `sandboxd`: 40 or more of its 70 workqueue threads busy on two checks in a row, 30 s apart.
/// Pure, so `scripts/test-sandboxd-guard.zsh` can check it.
nonisolated struct SandboxdPolicy {
    struct Target: Equatable {
        let pid: pid_t
        /// Start time, so a reused pid never counts as the same process.
        let started: UInt64
    }

    struct Sample: Equatable {
        let target: Target
        let threads: Int
    }

    /// Kept on disk, so a helper restart never resets the limits.
    struct History: Codable, Equatable {
        var attempts: [Double] = []
        /// The last restart did not help. Only turning recovery on again clears it.
        var suspended = false
    }

    enum Decision: String { case healthy, watching, limited, suspended, restart }

    static let stuckThreads = 40
    static let ticks = 2
    static let interval = 30.0
    /// A longer gap between checks (sleep, a stalled helper) starts the count again.
    static let maximumGap = 75.0
    static let cooldown = 300.0
    static let hourlyLimit = 3

    private var streak = 0
    private var target: Target?
    private var lastTick: Double?

    /// `uptime` spaces the checks; `now` is wall time, because attempts outlive a restart of the helper.
    mutating func decide(_ sample: Sample?, uptime: Double, now: Double, history: History) -> Decision {
        defer { lastTick = uptime }
        guard let sample, sample.threads >= Self.stuckThreads else {
            streak = 0
            target = nil
            return .healthy
        }
        let continues = target == sample.target && lastTick.map { uptime - $0 <= Self.maximumGap } == true
        streak = continues ? streak + 1 : 1
        target = sample.target
        if history.suspended { return .suspended }
        guard streak >= Self.ticks else { return .watching }
        // An attempt in the future (the clock was set back) also counts as recent, so it blocks.
        let recent = history.attempts.filter { now - $0 < 3600 }
        guard recent.count < Self.hourlyLimit, recent.allSatisfy({ now - $0 >= Self.cooldown }) else { return .limited }
        return .restart
    }
}

/// How the root helper removes itself.
nonisolated enum HelperRemoval {
    static let files = ["/Library/LaunchDaemons/\(MacPowerToysHelperContract.label).plist", MacPowerToysHelperContract.installedPath]

    /// The launchd file first: without it the helper never starts again, whatever happens to the program. Its state goes
    /// last, so a helper that stays keeps the limits of sandboxd recovery. The first file that stays ends the removal, and
    /// the helper keeps running, so the app can ask again: a file that is gone already is no error.
    /// Returns "" or the reason.
    static func deleteFiles(unlink: (String) -> Int32 = { Darwin.unlink($0) == 0 ? 0 : errno },
                            deleteState: () -> String = SandboxdGuard.deleteFolder) -> String {
        for path in files {
            let error = unlink(path)
            guard error == 0 || error == ENOENT else { return "\(path): \(String(cString: strerror(error)))" }
        }
        return deleteState()
    }

    /// Takes the job out of launchd, which then ends this process. Tries again when launchd is busy, and gives up by ending
    /// the process: its files are gone, so nothing starts it again.
    static func leaveLaunchd(attempts: Int = 5, bootout: () -> Bool = bootout, wait: () -> Void = { _ = sleep(1) }, end: () -> Void = { exit(0) }) {
        for _ in 0..<attempts {
            if bootout() { break }
            wait()
        }
        end()
    }

    private static func bootout() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "system/" + MacPowerToysHelperContract.label]
        for output in [\Process.standardInput, \.standardOutput, \.standardError] { process[keyPath: output] = FileHandle.nullDevice }
        do { try process.run() } catch {
            SandboxdGuard.logger.error("launchctl did not start: \(error.localizedDescription)")
            return false
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 { SandboxdGuard.logger.error("launchctl bootout: exit \(process.terminationStatus)") }
        return process.terminationStatus == 0
    }
}

/// Runs inside the root helper while the user has recovery on. It signals only `/usr/libexec/sandboxd`; no caller picks
/// the process, the signal or the limits. It never touches an external volume.
nonisolated final class SandboxdGuard: @unchecked Sendable {
    static let logger = Logger(subsystem: MacPowerToysHelperContract.label, category: "sandboxd")
    private static let executable = "/usr/libexec/sandboxd"
    private static let folder = "/var/db/" + MacPowerToysHelperContract.label
    /// launchd.plist's KeepAlive names this file, so launchd keeps the helper running while recovery is on.
    private static let marker = folder + "/recovery-on"
    private static let historyPath = folder + "/recovery-history.json"

    private let queue = DispatchQueue(label: MacPowerToysHelperContract.label + ".sandboxd", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var policy = SandboxdPolicy()

    init() { queue.sync { if access(Self.marker, F_OK) == 0 { start() } } }

    var isOn: Bool { queue.sync { timer != nil } }

    /// Returns "" or the reason it failed.
    func set(_ on: Bool) -> String {
        queue.sync {
            guard on else {
                // The marker first: while it exists, recovery starts again with the helper, so the status file must stay too.
                guard unlink(Self.marker) == 0 || errno == ENOENT else {
                    return "Recovery stays on: \(String(cString: strerror(errno)))."
                }
                timer?.cancel()
                timer = nil
                unlink(MacPowerToysHelperContract.recoveryStatusPath)
                return ""
            }
            do {
                try FileManager.default.createDirectory(atPath: Self.folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                var history = (try? Self.history()) ?? SandboxdPolicy.History(attempts: [Date().timeIntervalSince1970])
                history.suspended = false
                try Self.save(history)
                try Data().write(to: URL(fileURLWithPath: Self.marker))
            } catch { return "Recovery could not be turned on: \(error.localizedDescription)" }
            if timer == nil { start() }
            return ""
        }
    }

    /// For the helper's own removal, after recovery is off. Returns "" or the reason it failed.
    static func deleteFolder() -> String {
        do { try FileManager.default.removeItem(atPath: folder) } catch CocoaError.fileNoSuchFile {} catch {
            return "\(folder): \(error.localizedDescription)"
        }
        return ""
    }

    private func start() {
        policy = SandboxdPolicy()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: SandboxdPolicy.interval, leeway: .seconds(1))
        timer.setEventHandler { [unowned self] in tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        // An unreadable history blocks every restart: the limits are unknown.
        guard var history = try? Self.history() else { return publish("history-unreadable", nil) }
        let sample = Self.sample()
        let decision = policy.decide(sample, uptime: ProcessInfo.processInfo.systemUptime,
                                     now: Date().timeIntervalSince1970, history: history)
        guard decision == .restart, let sample else { return publish(decision.rawValue, sample?.threads, history) }

        let now = Date().timeIntervalSince1970
        history.attempts = history.attempts.filter { now - $0 < 3600 } + [now]
        // Written before the signal, so a crash in between still counts the attempt.
        do { try Self.save(history) } catch { return publish("history-unwritable", sample.threads) }
        guard let again = Self.sample(), again.target == sample.target, again.threads >= SandboxdPolicy.stuckThreads else {
            return publish("healthy", nil, history)
        }
        let result = kill(again.target.pid, SIGKILL)
        Self.logger.notice("Restarting sandboxd \(again.target.pid) at \(again.threads) threads: \(result == 0 ? 0 : errno)")
        Thread.sleep(forTimeInterval: 2)
        let after = Self.sample()
        // launchd starts sandboxd on demand, so none after 2 s is fine; the cooldown still applies.
        if result != 0 || after.map({ $0.target == again.target || $0.threads >= SandboxdPolicy.stuckThreads }) == true {
            history.suspended = true
            try? Self.save(history)
            Self.logger.error("sandboxd did not recover; recovery is suspended")
        }
        publish(history.suspended ? "suspended" : "recovered", after?.threads, history)
    }

    /// The one root sandboxd, or nil when there is none, more than one, or its numbers cannot be read.
    private static func sample() -> SandboxdPolicy.Sample? {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return nil }
        let found = pids.prefix(Int(count)).compactMap { pid -> SandboxdPolicy.Target? in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == 0,
                  withUnsafeBytes(of: info.pbi_comm, { $0.starts(with: "sandboxd\0".utf8) }) else { return nil }
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0, String(cString: path) == executable else { return nil }
            return .init(pid: pid, started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
        }
        guard found.count == 1, let target = found.first else { return nil }
        var queue = proc_workqueueinfo()
        let size = Int32(MemoryLayout<proc_workqueueinfo>.size)
        guard proc_pidinfo(target.pid, PROC_PIDWORKQUEUEINFO, 0, &queue, size) == size else { return nil }
        return .init(target: target, threads: Int(queue.pwq_nthreads))
    }

    private static func history() throws -> SandboxdPolicy.History {
        try JSONDecoder().decode(SandboxdPolicy.History.self, from: Data(contentsOf: URL(fileURLWithPath: historyPath)))
    }

    private static func save(_ history: SandboxdPolicy.History) throws {
        try JSONEncoder().encode(history).write(to: URL(fileURLWithPath: historyPath), options: .atomic)
    }

    /// World-readable numbers only: the state, the thread count, and when the last restart ran.
    private func publish(_ state: String, _ threads: Int?, _ history: SandboxdPolicy.History = .init()) {
        let status = SandboxRecoveryStatus(state: state, threads: threads, checked: Date().timeIntervalSince1970,
                                           lastRestart: history.attempts.max())
        let url = URL(fileURLWithPath: MacPowerToysHelperContract.recoveryStatusPath)
        try? JSONEncoder().encode(status).write(to: url, options: .atomic)
        chmod(url.path, 0o644)
    }
}
