import Darwin
import Foundation

nonisolated struct SystemMonitorProcess: Equatable, Identifiable, Sendable {
    let pid: Int32
    let started: UInt64
    let name: String
    let cpuPercent: Double?
    let residentBytes: UInt64
    let virtualBytes: UInt64
    let threads: Int32
    let parentPID: Int32
    let userID: UInt32
    let executablePath: String
    /// What the kernel called a protected row, which has no start time to tell a reused PID by.
    var kernelName: String?

    var id: String { "\(pid):\(started)" }
}

nonisolated enum SystemMonitorProcessUsage {
    static func percent(previous: UInt64, current: UInt64, elapsed: TimeInterval,
                        nanosecondsPerTick: Double) -> Double? {
        guard current >= previous, elapsed > 0 else { return nil }
        return Double(current - previous) * nanosecondsPerTick / 1_000_000_000 / elapsed * 100
    }
}

actor SystemMonitorProcessSampler {
    struct PublicProcessInfo: Sendable {
        let parentPID: Int32
        let userID: UInt32
        let residentBytes: UInt64
        let virtualBytes: UInt64
        let cpuPercent: Double?
        let path: String
    }
    private var previous: [String: UInt64] = [:]
    private var previousTime: Date?
    private var publicInfoCache: [Int32: PublicProcessInfo] = [:]
    private var publicInfoTime: Date?
    private let nanosecondsPerTick: Double
    nonisolated static let publicInfoMaximumAge: TimeInterval = 15

    /// Age alone decides. Protected processes start all the time, so a `ps` for each new one ran on most samples; a new
    /// row waits for its numbers instead.
    nonisolated static func needsPublicRefresh(cachedAt: Date?, now: Date) -> Bool {
        guard let cachedAt else { return true }
        return now.timeIntervalSince(cachedAt) >= publicInfoMaximumAge
    }

    nonisolated static func kernelName(of pid: Int32) -> String? {
        var name = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        return proc_name(pid, &name, UInt32(name.count)) > 0 ? String(cString: name) : nil
    }

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        nanosecondsPerTick = Double(timebase.numer) / Double(max(timebase.denom, 1))
    }

    func sample() async -> [SystemMonitorProcess] {
        let now = Date()
        let estimated = max(Int(proc_listallpids(nil, 0)), 0)
        guard estimated > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: min(estimated + 128, 65_536))
        let count = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<Int32>.size))
        }
        guard count > 0 else { return [] }

        let elapsed = previousTime.map { now.timeIntervalSince($0) } ?? 0
        var current: [String: UInt64] = [:]
        var processes: [SystemMonitorProcess] = []
        var restrictedPIDs = Set<Int32>()
        processes.reserveCapacity(Int(count))
        for pid in pids.prefix(Int(count)) where pid > 0 {
            if Task.isCancelled { break }
            var info = proc_taskallinfo()
            let bytes = withUnsafeMutablePointer(to: &info) {
                proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, $0, Int32(MemoryLayout<proc_taskallinfo>.size))
            }
            guard bytes == MemoryLayout<proc_taskallinfo>.size else {
                restrictedPIDs.insert(pid)
                let kernelName = Self.kernelName(of: pid)
                processes.append(SystemMonitorProcess(
                    pid: pid, started: 0,
                    name: kernelName ?? "PID \(pid)",
                    cpuPercent: nil, residentBytes: 0, virtualBytes: 0, threads: 0,
                    parentPID: 0, userID: UInt32.max, executablePath: "Protected process", kernelName: kernelName
                ))
                continue
            }
            let started = info.pbsd.pbi_start_tvsec * 1_000_000 + info.pbsd.pbi_start_tvusec
            let identity = "\(pid):\(started)"
            let ticks = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system
            let cpu = previous[identity].flatMap {
                SystemMonitorProcessUsage.percent(previous: $0, current: ticks, elapsed: elapsed,
                                                  nanosecondsPerTick: nanosecondsPerTick)
            }
            let name = withUnsafeBytes(of: info.pbsd.pbi_name) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let pathLength = proc_pidpath(pid, &path, UInt32(path.count))
            let executablePath = pathLength > 0 ? String(cString: path) : "Unavailable"
            current[identity] = ticks
            processes.append(SystemMonitorProcess(
                pid: pid, started: started, name: name.isEmpty ? "PID \(pid)" : name,
                cpuPercent: cpu, residentBytes: info.ptinfo.pti_resident_size,
                virtualBytes: info.ptinfo.pti_virtual_size,
                threads: info.ptinfo.pti_threadnum, parentPID: Int32(info.pbsd.pbi_ppid),
                userID: info.pbsd.pbi_uid, executablePath: executablePath
            ))
        }
        if previousTime == nil || !restrictedPIDs.isEmpty {
            let publicInfo: [Int32: PublicProcessInfo]
            if Self.needsPublicRefresh(cachedAt: publicInfoTime, now: now) {
                publicInfo = await Self.publicProcessInfo()
                publicInfoCache = publicInfo
                publicInfoTime = now
            } else {
                publicInfo = publicInfoCache
            }
            processes = processes.map { process in
                guard let info = publicInfo[process.pid] else {
                    return process
                }
                guard restrictedPIDs.contains(process.pid) else {
                    guard process.cpuPercent == nil else { return process }
                    return SystemMonitorProcess(
                        pid: process.pid, started: process.started, name: process.name,
                        cpuPercent: info.cpuPercent, residentBytes: process.residentBytes,
                        virtualBytes: process.virtualBytes, threads: process.threads,
                        parentPID: process.parentPID, userID: process.userID,
                        executablePath: process.executablePath
                    )
                }
                return SystemMonitorProcess(
                    pid: process.pid, started: 0, name: URL(fileURLWithPath: info.path).lastPathComponent,
                    cpuPercent: info.cpuPercent, residentBytes: info.residentBytes,
                    virtualBytes: info.virtualBytes, threads: 0, parentPID: info.parentPID,
                    userID: info.userID, executablePath: info.path, kernelName: process.kernelName
                )
            }
        }
        if !Task.isCancelled {
            previous = current
            previousTime = now
        }
        return processes
    }

    /// Processes of macOS itself hide their numbers from other programs, except from `ps`. MacPowerToys runs no command
    /// for that, so those rows have no numbers there and sort last.
    private static func publicProcessInfo() async -> [Int32: PublicProcessInfo] {
        #if MPT_EXTRAS
        guard let result = try? await SSHProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-A", "-ww", "-o", "pid=,ppid=,uid=,rss=,vsz=,%cpu=,comm="],
            maximumOutputBytes: 2_000_000,
            timeout: 5
        ), result.status == 0 else { return [:] }
        return parsePublicProcessInfo(result.standardOutput)
        #else
        return [:]
        #endif
    }

    nonisolated static func parsePublicProcessInfo(_ text: String) -> [Int32: PublicProcessInfo] {
        var result: [Int32: PublicProcessInfo] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 6, whereSeparator: \.isWhitespace)
            guard fields.count == 7, let pid = Int32(fields[0]),
                  let parentPID = Int32(fields[1]), let userID = UInt32(fields[2]),
                  let residentKiB = UInt64(fields[3]), let virtualKiB = UInt64(fields[4]),
                  let cpuPercent = Double(fields[5]), cpuPercent.isFinite,
                  !fields[6].isEmpty else { continue }
            let (residentBytes, residentOverflow) = residentKiB.multipliedReportingOverflow(by: 1_024)
            let (virtualBytes, virtualOverflow) = virtualKiB.multipliedReportingOverflow(by: 1_024)
            guard !residentOverflow, !virtualOverflow else { continue }
            result[pid] = PublicProcessInfo(parentPID: parentPID, userID: userID,
                                            residentBytes: residentBytes, virtualBytes: virtualBytes,
                                            cpuPercent: cpuPercent, path: String(fields[6]))
        }
        return result
    }
}
