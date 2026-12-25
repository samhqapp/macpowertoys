//
//  RcloneDaemon.swift
//  powertoys
//

import Foundation
import Darwin
import Security
import os

nonisolated struct RcloneStderr {
    private var pending: [UInt8] = []

    mutating func lines(read data: Data) -> [String] {
        let limit = 64 * 1024
        var lines: [String] = []
        // Treat EOF as a final newline for unterminated diagnostics.
        for byte in data.isEmpty ? Data([10]) : data {
            if byte != 10 { pending.append(byte) }
            guard byte == 10 || pending.count == limit else { continue }
            let line = String(decoding: pending, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { lines.append(line) }
            pending.removeAll(keepingCapacity: true)
        }
        return lines
    }
}

@Observable
final class RcloneDaemon {
    enum State: Equatable {
        case stopped
        case starting
        case running(port: Int, version: String)
        case failed(String)
    }

    private(set) var state: State = .stopped
    private var process: Process?
    private var client: RcloneRCClient?
    private var generation = UUID()

    var isRunning: Bool {
        if case .running = state, process?.isRunning == true { return true }
        return false
    }

    // MARK: Binary resolution

    nonisolated static func resolveBinaryPath(preferred: String) -> String? {
        RcloneBinary.resolve(preferred: preferred, support: AppDataLocation.directory)
    }

    // MARK: Stray daemon registry

    private nonisolated static var registryDirectory: URL {
        AppDataLocation.directory.appendingPathComponent("daemons", isDirectory: true)
    }

    static func register(daemonPid: pid_t) {
        let fm = FileManager.default
        try? fm.createDirectory(at: registryDirectory, withIntermediateDirectories: true)
        let marker = registryDirectory.appendingPathComponent(String(daemonPid))
        let pid = ProcessInfo.processInfo.processIdentifier
        let owner = processIdentity(pid) ?? String(pid)
        let text = [owner, processIdentity(daemonPid)].compactMap(\.self).joined(separator: "\n")
        try? Data(text.utf8).write(to: marker)
    }

    // The start time tells a reused pid from the process that was registered.
    private nonisolated static func processIdentity(_ pid: pid_t) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let bytes = withUnsafeMutablePointer(to: &info) { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, size) }
        return bytes == size ? "\(pid) \(info.pbi_start_tvsec)" : nil
    }

    static func unregister(daemonPid: pid_t) {
        try? FileManager.default.removeItem(at: registryDirectory.appendingPathComponent(String(daemonPid)))
    }

    nonisolated enum MarkerState { case inUse, stray, stale }

    /// `marker` holds the owner's identity, then the daemon's. A marker without the second line cannot prove which
    /// process it names, so that process is left alone.
    nonisolated static func markerState(_ marker: String, daemonPid: pid_t, identity: (pid_t) -> String?) -> MarkerState {
        let lines = marker.split(whereSeparator: \.isNewline).map(String.init)
        // An empty marker is one that is being written.
        guard let owner = lines.first else { return .inUse }
        if let ownerPid = owner.split(separator: " ").first.flatMap({ pid_t($0) }), ownerPid > 0,
           identity(ownerPid) == owner {
            return .inUse
        }
        guard lines.count > 1, identity(daemonPid) == lines[1] else { return .stale }
        return .stray
    }

    /// Stops rclone processes that a crashed or force-quit app left running.
    @discardableResult
    nonisolated static func reapStrayDaemons() -> [pid_t] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: registryDirectory.path) else { return [] }
        var reaped: [pid_t] = []
        for entry in entries {
            let marker = registryDirectory.appendingPathComponent(entry)
            guard let daemonPid = pid_t(entry), daemonPid > 0 else {
                try? fm.removeItem(at: marker)
                continue
            }
            guard let text = try? String(contentsOf: marker, encoding: .utf8) else { continue }
            let state = markerState(text, daemonPid: daemonPid, identity: processIdentity)
            guard state != .inUse else { continue }
            defer { try? fm.removeItem(at: marker) }
            guard state == .stray else { continue }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard proc_pidpath(daemonPid, &buffer, UInt32(buffer.count)) > 0,
                  (String(cString: buffer) as NSString).lastPathComponent == "rclone" else { continue }
            kill(daemonPid, SIGTERM)
            reaped.append(daemonPid)
        }
        return reaped
    }

    // MARK: Lifecycle

    func ensureRunning(binaryPath: String) async throws -> RcloneRCClient {
        try Task.checkCancellation()
        if isRunning, let client { return client }
        if DemoMode.blocks("rclone.daemon") { throw RcloneRCError.notReachable }
        stop()
        return try await startDaemon(binaryPath: binaryPath)
    }

    private func startDaemon(binaryPath: String) async throws -> RcloneRCClient {
        state = .starting
        let generation = generation
        defer {
            if generation == self.generation, state == .starting { state = .stopped }
        }

        let startup = await Task.detached(priority: .userInitiated) {
            (Self.resolveBinaryPath(preferred: binaryPath), Self.reapStrayDaemons())
        }.value
        try Task.checkCancellation()
        guard generation == self.generation else { throw CancellationError() }
        for daemonPid in startup.1 {
            LogManager.shared.info("Reaped stray rclone daemon (pid \(daemonPid))", source: "RcloneDaemon")
        }

        guard let resolved = startup.0 else {
            state = .failed(RcloneRCError.binaryNotFound.errorDescription ?? "")
            throw RcloneRCError.binaryNotFound
        }

        var lastError: Error?
        let configIsEncrypted = OSAllocatedUnfairLock(initialState: false)
        for _ in 0..<3 {
            try Task.checkCancellation()
            guard generation == self.generation else { throw CancellationError() }
            guard let port = Self.findFreePort() else { continue }
            guard let credentials = Self.makeCredentials() else {
                state = .failed("Could not secure the local rclone connection.")
                throw RcloneRCError.notReachable
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: resolved)
            proc.arguments = [
                "rcd",
                "--rc-addr", "127.0.0.1:\(port)",
                "--rc-web-gui=false",
                "--rc-job-expire-duration", "168h",
                "--ask-password=false"
            ]
            var environment = ProcessInfo.processInfo.environment
            environment["RCLONE_RC_USER"] = credentials.username
            environment["RCLONE_RC_PASS"] = credentials.password
            proc.environment = environment
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            proc.standardInput = FileHandle.nullDevice
            let stderr = OSAllocatedUnfairLock(initialState: RcloneStderr())
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                let lines = stderr.withLock { $0.lines(read: data) }
                guard !lines.isEmpty else { return }
                if lines.contains(where: RcloneDaemon.isEncryptedConfigError) { configIsEncrypted.withLock { $0 = true } }
                Task { @MainActor in
                    for line in lines {
                        LogManager.shared.log(line, level: RcloneDaemon.logLevel(forStderrLine: line), source: "RcloneDaemon")
                    }
                }
            }

            do {
                try proc.run()
            } catch {
                errPipe.fileHandleForReading.readabilityHandler = nil
                lastError = error
                continue
            }
            Self.register(daemonPid: proc.processIdentifier)
            self.process = proc

            let candidate = RcloneRCClient(port: port, credentials: credentials)
            let version = await healthCheck(client: candidate, process: proc, generation: generation)
            guard !Task.isCancelled, generation == self.generation else {
                errPipe.fileHandleForReading.readabilityHandler = nil
                if proc.isRunning { proc.terminate() }
                Self.unregister(daemonPid: proc.processIdentifier)
                if self.process === proc { stop() }
                throw CancellationError()
            }
            if let version {
                self.process = proc
                self.client = candidate
                state = .running(port: port, version: version)
                LogManager.shared.info("rclone daemon started on port \(port) (\(version))", source: "RcloneDaemon")
                return candidate
            }

            errPipe.fileHandleForReading.readabilityHandler = nil
            if proc.isRunning { proc.terminate() }
            Self.unregister(daemonPid: proc.processIdentifier)
            if self.process === proc { self.process = nil }
            if configIsEncrypted.withLock({ $0 }) {
                state = .failed(RcloneRCError.encryptedConfig.errorDescription ?? "")
                throw RcloneRCError.encryptedConfig
            }
            lastError = RcloneRCError.notReachable
        }

        let message = (lastError as? LocalizedError)?.errorDescription ?? "Failed to start rclone daemon."
        state = .failed(message)
        throw RcloneRCError.http(status: 0, message: message)
    }

    static func logLevel(forStderrLine line: String) -> LogLevel {
        if line.hasPrefix("ERROR : ") || line.contains(" ERROR : ") { return .error }
        if line.hasPrefix("NOTICE: ") || line.contains(" NOTICE: ") { return .info }
        return .debug
    }

    nonisolated static func isEncryptedConfigError(_ line: String) -> Bool {
        let line = line.lowercased()
        return line.contains("decrypt configuration") || line.contains("enter configuration password")
    }

    nonisolated static func makeCredentials() -> RcloneRCCredentials? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let password = bytes.map { String(format: "%02x", $0) }.joined()
        return RcloneRCCredentials(username: "macpowertoys", password: password)
    }

    private func healthCheck(client: RcloneRCClient, process: Process, generation: UUID) async -> String? {
        for _ in 0..<60 {
            guard process.isRunning, !Task.isCancelled, generation == self.generation else { return nil }
            // rclone reads its config on first use, and an encrypted one ends it there, so ask for the remotes too.
            if let version = try? await client.version(), (try? await client.listRemotes()) != nil {
                guard !Task.isCancelled, generation == self.generation else { return nil }
                return version
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    func stop() {
        generation = UUID()
        if let process {
            if process.isRunning {
                process.terminate()
            }
            Self.unregister(daemonPid: process.processIdentifier)
        }
        (process?.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        client = nil
        state = .stopped
    }

    // MARK: Free port

    private static func findFreePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0

        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else { return nil }

        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
