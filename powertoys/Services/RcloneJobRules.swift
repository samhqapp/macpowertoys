import CryptoKit
import Foundation

extension RcloneDefaults {
    static func parsePatterns(_ raw: String) -> [String] {
        raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

extension RcloneJobManager {
    nonisolated static func previewCacheKey(remoteName: String, entry: RemoteEntry) -> String {
        let identity = "\(remoteName):\(entry.path):\(entry.size):\(entry.modTime?.timeIntervalSince1970.description ?? "unknown")"
        return SHA256.hash(data: Data(identity.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func isValidRemoteName(_ name: String) -> Bool {
        guard !name.isEmpty, let first = name.first, first.isLetter || first.isNumber else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
    }

    enum LocalEndpointIssue: Equatable {
        case offline(volume: String)
        case wrongDrive(volume: String)
    }

    static func localEndpointIssue(
        for job: TransferJob,
        mountExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        fingerprint: (String) -> String? = VolumeIdentity.fingerprint(forMountPoint:)
    ) -> LocalEndpointIssue? {
        let endpoints = [
            (job.sourceFs, job.sourceVolumeFingerprint),
            (job.destinationFs, job.destinationVolumeFingerprint)
        ]
        for (fs, expected) in endpoints {
            guard let mountPoint = VolumeIdentity.mountPoint(forPath: fs) else { continue }
            guard mountExists(mountPoint) else {
                return .offline(volume: mountPoint)
            }
            if let expected,
               let current = fingerprint(mountPoint),
               current != expected {
                return .wrongDrive(volume: mountPoint)
            }
        }
        return nil
    }

    static func orderedReadyJobs(_ jobs: [TransferJob], at now: Date = Date()) -> [TransferJob] {
        jobs
            .filter { job in
                job.state == .queued || (job.state == .retrying && (job.nextRetryAt ?? now) <= now)
            }
            .sorted {
                if $0.effectivePriority != $1.effectivePriority {
                    return $0.effectivePriority.rawValue > $1.effectivePriority.rawValue
                }
                return $0.createdAt < $1.createdAt
            }
    }

    static func fileEndpointComponents(_ full: String) -> (fs: String, remote: String) {
        if !full.hasPrefix("/"), let colon = full.firstIndex(of: ":") {
            return (String(full[...colon]), String(full[full.index(after: colon)...]))
        }
        let path = full as NSString
        return (path.deletingLastPathComponent, path.lastPathComponent)
    }

    static func remoteName(fromFs fs: String) -> String? {
        guard !fs.hasPrefix("/"), let colon = fs.firstIndex(of: ":") else { return nil }
        return String(fs[..<colon])
    }

    static func remoteFolderPath(fromFs fs: String, transferKind: TransferKind) -> String? {
        guard remoteName(fromFs: fs) != nil else { return nil }
        let path = fileEndpointComponents(fs).remote
        return transferKind == .file ? (path as NSString).deletingLastPathComponent : path
    }
}
