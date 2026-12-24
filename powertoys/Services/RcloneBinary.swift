import Foundation

/// The one place RSync UI and Share Control look for rclone, so a copy either tool has serves both.
nonisolated enum RcloneBinary {
    private static let systemPaths = [
        "/opt/homebrew/bin/rclone",
        "/usr/local/bin/rclone",
        "/usr/bin/rclone",
        "/opt/local/bin/rclone"
    ]

    #if arch(arm64)
    private static let architecture = "arm64"
    #else
    private static let architecture = "x86_64"
    #endif

    /// The first usable rclone: the path set in Settings, the copy downloaded in the app, an installed copy, then the
    /// login shell's own. `support` is the app's data folder.
    static func resolve(preferred: String, support: URL, system: [String] = systemPaths, shell: () -> String? = shellPath,
                        where accepts: (String) -> Bool = { _ in true }) -> String? {
        let preferred = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = [preferred] + downloaded(in: support) + system
        func usable(_ path: String) -> Bool {
            !path.isEmpty && FileManager.default.isExecutableFile(atPath: path) && accepts(path)
        }
        return known.first(where: usable) ?? shell().flatMap { usable($0) ? $0 : nil }
    }

    /// `Tools/rclone/<version>/<architecture>/rclone`, newest version first (Pro's `ToolDownloader` layout).
    static func downloaded(in support: URL) -> [String] {
        let root = support.appending(path: "Tools/rclone")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return versions.filter { number($0) != nil }
            .sorted { isAtLeast($0, $1) && $0 != $1 }
            .map { root.appending(path: $0).appending(path: architecture).appending(path: "rclone").path }
    }

    /// The version `path` reports, such as "1.76.1". Nil when it does not run or is not rclone.
    static func version(at path: String) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["version"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let line = String(decoding: finish(process, pipe), as: UTF8.self).prefix { !$0.isNewline }
        guard process.terminationStatus == 0, line.hasPrefix("rclone v") else { return nil }
        let version = String(line.dropFirst("rclone v".count))
        return number(version) == nil ? nil : version
    }

    static func isAtLeast(_ version: String, _ minimum: String) -> Bool {
        guard let version = number(version), let minimum = number(minimum) else { return false }
        return !version.lexicographicallyPrecedes(minimum)
    }

    private static func number(_ version: String) -> [Int]? {
        let parts = version.prefix { $0.isNumber || $0 == "." }.split(separator: ".").map { Int($0) }
        return parts.count == 3 && !parts.contains(nil) ? parts.compactMap { $0 } : nil
    }

    private static func shellPath() -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-lc", "command -v rclone"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        return String(decoding: finish(process, pipe), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// All output, with the process stopped after 5 seconds.
    private static func finish(_ process: Process, _ pipe: Pipe) -> Data {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
            if process.isRunning { process.terminate() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
}
