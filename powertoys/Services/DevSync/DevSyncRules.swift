import Darwin
import Foundation

nonisolated enum DevSyncRules {
    static func availableCapacity(important: Int64?, plain: Int?) -> Int64 {
        if let important, important > 0 { return important }
        return Int64(plain ?? 0)
    }

    static func requiredBytes(_ amounts: [Int64]) -> Int64 {
        amounts.reduce(Int64(0)) { total, amount in
            let (sum, overflow) = total.addingReportingOverflow(max(0, amount))
            return overflow ? Int64.max : sum
        }
    }

    /// The smallest known positive capacity minus the reserve; an unknown capacity counts as zero.
    static func usableBytes(measured: Int64?, probed: Int64?, reserve: Int64) -> Int64 {
        let available = [measured, probed].compactMap { ($0 ?? 0) > 0 ? $0 : nil }.min() ?? 0
        return max(0, available - max(0, reserve))
    }

    /// A due generation that produced no plan waits again only when a later turn can plan it.
    static func requeuesUnplanned(_ project: DevProject?, rootsAvailable: Bool) -> Bool {
        guard rootsAvailable, let project else { return false }
        return !project.explicitlyExcluded && project.residency != .externalResident
    }

    static func nanoseconds(_ time: timespec) -> Int64 {
        let (scaled, overflow) = Int64(time.tv_sec).multipliedReportingOverflow(by: 1_000_000_000)
        if overflow { return time.tv_sec < 0 ? Int64.min : Int64.max }
        let (total, sumOverflow) = scaled.addingReportingOverflow(Int64(time.tv_nsec))
        return sumOverflow ? (time.tv_nsec < 0 ? Int64.min : Int64.max) : total
    }
}
