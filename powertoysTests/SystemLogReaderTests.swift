import XCTest
import SwiftData
@testable import powertoys

extension LogPersistence {
    func runsOnMainThread() -> Bool { Thread.isMainThread }
}

final class SystemLogReaderTests: XCTestCase {
    func testSourceSearchAndLevelFiltersCompose() {
        func matches(_ level: LogLevel = .warning, source: String = "Sync", filter: String? = nil,
                     search: String = "", levels: Set<LogLevel> = Set(LogLevel.allCases)) -> Bool {
            LogsPresentation.includes(severity: level.rawValue, source: source, message: "Disk is unavailable",
                                      severities: Set(levels.map(\.rawValue)), sourceFilter: filter, search: search)
        }
        XCTAssertTrue(matches(filter: "Sync", search: "DISK", levels: [.warning]))
        XCTAssertTrue(matches(search: "sync"))
        XCTAssertFalse(matches(filter: "Other"))
        XCTAssertFalse(matches(source: "SyncHelper", filter: "Sync"))
        XCTAssertFalse(matches(search: "missing"))
        XCTAssertFalse(matches(levels: []))
        XCTAssertFalse(matches(.info, levels: [.error, .warning]))
    }

    func testLevelSortsBySeverityAndFaultsFilterApartFromErrors() {
        let internalRows = [LogLevel.debug, .error, .info, .warning].map {
            LogsRow(LogEntryData(id: UUID(), timestamp: .now, level: $0, source: "Fixture", message: ""),
                    time: "", detailTime: "", exportTime: "")
        }
        let systemRows = [SystemLogLine.Level.error, .fault].map {
            LogsRow(SystemLogLine(id: UUID(), timestamp: .now, level: $0, source: "Fixture", message: ""),
                    time: "", detailTime: "", exportTime: "")
        }
        let ascending = LogsPresentation.sortOrder(column: "level", direction: "ascending")
        XCTAssertEqual(internalRows.sorted(using: ascending).map(\.level), ["Error", "Warning", "Info", "Debug"])
        XCTAssertEqual(systemRows.sorted(using: ascending).map(\.level), ["Fault", "Error"])
        let faultsOnly = systemRows.filter {
            LogsPresentation.includes(severity: $0.severity, source: $0.source, message: $0.message,
                                      severities: [SystemLogLine.Level.fault.severity], sourceFilter: nil, search: "")
        }
        XCTAssertEqual(faultsOnly.map(\.level), ["Fault"])
    }

    func testStartupMergeKeepsNewEntriesWithoutDuplicatesAndCapsOldest() {
        let loaded = (0..<1_002).map { index in
            LogEntryData(id: UUID(), timestamp: Date(timeIntervalSince1970: Double(index)),
                         level: .info, source: "Fixture", message: String(index))
        }
        let newest = LogEntryData(id: UUID(), timestamp: Date(timeIntervalSince1970: 1_003),
                                  level: .warning, source: "Startup", message: "New during load")
        let merged = LogManager.merging(loaded, with: [loaded.last!, newest])
        XCTAssertEqual(merged.count, 1_000)
        XCTAssertEqual(merged.first?.message, "3")
        XCTAssertEqual(merged.last?.id, newest.id)
        XCTAssertEqual(Set(merged.map(\.id)).count, merged.count)
        XCTAssertTrue(LogManager.merging([], with: []).isEmpty)
    }

    @MainActor func testPersistenceRoundTripAndRetentionBoundary() async throws {
        let container = try ModelContainer(for: LogEntry.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let store = LogPersistence(modelContainer: container)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 200_000)
        let cutoff = LogManager.retentionCutoff(now: now, calendar: calendar)
        XCTAssertEqual(cutoff, now.addingTimeInterval(-2 * 86_400))
        let entries = [-1.0, 0, 1].map { offset in
            LogEntryData(id: UUID(), timestamp: cutoff.addingTimeInterval(offset),
                         level: .debug, source: "Fixture", message: String(offset))
        }
        try await store.persist(entries)
        try await store.prune(before: cutoff)
        let loaded = try await store.load(since: .distantPast, limit: 1_000)
        XCTAssertEqual(loaded.map(\.id), Array(entries.dropFirst()).map(\.id))
        let limited = try await store.load(since: cutoff, limit: 1)
        XCTAssertEqual(limited.first?.id, entries.last?.id)
        try await store.prune(before: .distantFuture)
        let cleared = try await store.load(since: .distantPast, limit: 1_000)
        XCTAssertTrue(cleared.isEmpty, "Clear Logs must leave nothing to load on the next launch")
    }

    /// Event Viewer opens the store that MacPowerToys keeps writing to.
    @MainActor func testAReadOnlyStoreFollowsWhatItsWriterAdds() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("host-logs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("MacPowerToys.store")
        let schema = Schema([LogEntry.self, TransferRecord.self])
        func open(allowsSave: Bool) throws -> LogPersistence {
            LogPersistence(modelContainer: try ModelContainer(for: schema, configurations:
                ModelConfiguration(schema: schema, url: url, allowsSave: allowsSave, cloudKitDatabase: .none)))
        }
        func entry(_ message: String) -> LogEntryData { LogEntryData(level: .info, source: "Fixture", message: message) }
        let writer = try open(allowsSave: true)
        try await writer.persist([entry("first")])
        let reader = try open(allowsSave: false)
        let before = try await reader.load(since: .distantPast, limit: 10)
        XCTAssertEqual(before.map(\.message), ["first"])
        try await writer.persist([entry("second")])
        let after = try await reader.load(since: .distantPast, limit: 10)
        XCTAssertEqual(after.map(\.message), ["first", "second"])
    }

    /// The macOS 14 way to delete SwiftData history, checked with the history reader that macOS 15 added.
    @MainActor func testCoreDataPurgeEmptiesTheHistoryAndKeepsTheRows() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Reading SwiftData history needs macOS 15") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("log-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema([LogEntry.self, TransferRecord.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(
            schema: schema, url: folder.appendingPathComponent("MacPowerToys.store"), cloudKitDatabase: .none))
        let context = ModelContext(container)
        context.insert(LogEntry(id: UUID(), timestamp: .now, level: LogLevel.info.rawValue, source: "Fixture", message: "Kept"))
        try context.save()
        let history = HistoryDescriptor<DefaultHistoryTransaction>()
        XCTAssertFalse(try context.fetchHistory(history).isEmpty)
        try LogPersistence.purgeHistory(of: container, before: .distantFuture)
        XCTAssertTrue(try context.fetchHistory(history).isEmpty)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<LogEntry>()), 1)
    }

    @MainActor func testCancelStopsDetachedSystemReadAndCloseDropsRows() async throws {
        let started = expectation(description: "Read started")
        let cancelled = expectation(description: "Detached read cancelled")
        let reader = SystemLogReader { _ in
            started.fulfill()
            let deadline = Date().addingTimeInterval(2)
            while !Task.isCancelled && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
            guard Task.isCancelled else { return [] }
            cancelled.fulfill()
            throw CancellationError()
        }
        reader.refresh(range: .oneHour)
        await fulfillment(of: [started], timeout: 3)
        reader.cancel()
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertFalse(reader.isLoading)
        XCTAssertNil(reader.errorMessage)

        let row = SystemLogLine(id: UUID(), timestamp: .now, level: .fault, source: "Fixture", message: "Fault")
        let loaded = SystemLogReader { _ in [row] }
        loaded.refresh(range: .oneDay)
        let deadline = Date().addingTimeInterval(3)
        while loaded.isLoading && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(loaded.isLoading)
        XCTAssertEqual(loaded.entries.first?.id, row.id)
        loaded.close()
        XCTAssertTrue(loaded.entries.isEmpty)
        XCTAssertFalse(loaded.isLoading)
    }

    /// A stand-in for the app's own binary, which `readEntriesInChild` starts.
    private func childScript(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("log-child-\(UUID().uuidString).sh")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testCancelKillsTheRealChildReader() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("log-child-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let child = try childScript("echo $$ > '\(pidFile.path)'\nexec sleep 30")
        let read = Task.detached { try SystemLogReader.readEntriesInChild(range: .oneHour, executable: child) }
        var pid: Int32?
        let deadline = Date().addingTimeInterval(5)
        while pid == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8))
                .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let running = try XCTUnwrap(pid)
        XCTAssertEqual(kill(running, 0), 0)
        let cancelled = Date()
        read.cancel()
        do {
            _ = try await read.value
            XCTFail("A cancelled read returned entries")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 10)
        XCTAssertNotEqual(kill(running, 0), 0, "The child outlived the cancelled read")
    }

    func testChildReaderShowsWhyItFailed() throws {
        let explained = try childScript("echo noise >&2\nprintf 'The store is damaged.'\nexit 1")
        XCTAssertThrowsError(try SystemLogReader.readEntriesInChild(range: .oneHour, executable: explained)) {
            XCTAssertEqual($0.localizedDescription, "The store is damaged.")
        }
        let silent = try childScript("exit 1")
        XCTAssertThrowsError(try SystemLogReader.readEntriesInChild(range: .oneHour, executable: silent)) {
            XCTAssertEqual($0.localizedDescription, "Could not read the system log.")
        }
        let denied = CocoaError(.fileReadNoPermission)
        XCTAssertEqual(SystemLogReader.failureText(denied, isAdministrator: false),
                       "Reading the system log needs an administrator account.")
        XCTAssertTrue(SystemLogReader.failureText(denied, isAdministrator: true).hasSuffix(denied.localizedDescription))
    }

    @MainActor func testLogStoreWorksOffTheMainThread() async throws {
        let container = try ModelContainer(for: LogEntry.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let store = await LogPersistence.open(container)
        let onMain = await store.runsOnMainThread()
        XCTAssertFalse(onMain)
    }

    func testCappedSystemReadSaysHowFarBackItReaches() {
        let start = Date(timeIntervalSince1970: 1_000)
        let lines = (0..<SystemLogReader.maximumEntries).map {
            SystemLogLine(id: UUID(), timestamp: start.addingTimeInterval(Double($0) * 0.02), level: .error,
                          source: "Fixture", message: "")
        }
        let reach = LogsPresentation.readReach(lines)
        XCTAssertTrue(reach?.hasPrefix("last ") == true && reach?.contains("10") == true, reach ?? "nil")
        XCTAssertNil(LogsPresentation.readReach(Array(lines.dropLast())), "A read under the cap covers its whole range")
    }

    func testSystemLogReadsStayBoundedAndUseExplicitRanges() {
        XCTAssertEqual(SystemLogReader.maximumEntries, 500)
        XCTAssertEqual(SystemLogRange.oneHour.rawValue, 60 * 60)
        XCTAssertEqual(SystemLogRange.sixHours.rawValue, 6 * 60 * 60)
        XCTAssertEqual(SystemLogRange.oneDay.rawValue, 24 * 60 * 60)
    }

    func testLocalizedTimesSortRestorationAndPageFallback() throws {
        let timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let first = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 9, day: 29, hour: 13, minute: 39, second: 1
        )))
        let last = first.addingTimeInterval(52)
        for (localeID, time) in [("en_US", "1:39:01"), ("en_GB", "13:39:01"), ("de_DE", "13:39:01")] {
            let locale = Locale(identifier: localeID)
            let row = LogsPresentation.rowTimeFormatter(locale: locale, calendar: calendar, timeZone: timeZone).string(from: first)
            let span = LogsPresentation.span(from: first, to: last, locale: locale, calendar: calendar, timeZone: timeZone)
            XCTAssertTrue(row.contains(time), row)
            XCTAssertTrue(span.contains(time), span)
            XCTAssertEqual(span.components(separatedBy: "2026").count, 2, span)
            let today = LogsPresentation.span(from: first, to: last, now: last, locale: locale, calendar: calendar,
                                              timeZone: timeZone)
            XCTAssertTrue(today.contains(time) && !today.contains("2026"), today)
            let crossDay = LogsPresentation.span(from: first, to: first.addingTimeInterval(86_400),
                                                  locale: locale, calendar: calendar, timeZone: timeZone)
            XCTAssertEqual(crossDay.components(separatedBy: "2026").count, 3, crossDay)
        }
        XCTAssertEqual(LogsPresentation.exportTimeFormatter(timeZone: timeZone).string(from: first), "09-29 13:39:01")
        let shifted = LogsPresentation.rowTimeFormatter(locale: Locale(identifier: "en_GB"), calendar: calendar,
                                                        timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 3_600))).string(from: first)
        XCTAssertTrue(shifted.contains("14:39:01"), shifted)

        for column in ["time", "level", "source", "message"] {
            for direction in ["ascending", "descending"] {
                let restored = try XCTUnwrap(LogsPresentation.sortOrder(column: column, direction: direction).first)
                XCTAssertEqual(LogsPresentation.sortColumn(for: restored), column)
                XCTAssertEqual(restored.order, direction == "ascending" ? .forward : .reverse)
            }
        }
        for (column, direction) in [("removed", "ascending"), ("time", "invalid")] {
            let fallback = try XCTUnwrap(LogsPresentation.sortOrder(column: column, direction: direction).first)
            XCTAssertEqual(fallback.keyPath, \LogsRow.timestamp)
            XCTAssertEqual(fallback.order, .reverse)
        }
        let suite = "audit-logs-test-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set("source", forKey: "logs.sortColumn")
        preferences.set("ascending", forKey: "logs.sortDirection")
        preferences.set("system", forKey: "logs.page")
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        let savedSort = try XCTUnwrap(LogsPresentation.sortOrder(
            column: reopened.string(forKey: "logs.sortColumn") ?? "time",
            direction: reopened.string(forKey: "logs.sortDirection") ?? "descending"
        ).first)
        XCTAssertEqual(savedSort.keyPath, \LogsRow.source)
        XCTAssertEqual(savedSort.order, .forward)
        XCTAssertEqual(LogsPage.restored(reopened.string(forKey: "logs.page") ?? "internal"), .systemIssues)
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = timeZone
        let buddhistSpan = LogsPresentation.span(from: first, to: last, locale: Locale(identifier: "en_US"),
                                                  calendar: buddhist, timeZone: timeZone)
        XCTAssertTrue(buddhistSpan.contains("2569"), buddhistSpan)

        XCTAssertEqual(LogsPage.restored("system"), .systemIssues)
        XCTAssertEqual(LogsPage.restored("settings"), .internalLogs, "Settings live on the main window page")
        XCTAssertEqual(LogsPage.restored("removed"), .internalLogs)
    }
}
