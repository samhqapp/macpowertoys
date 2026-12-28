#if MPT_EXTRAS
import AppKit
import Darwin
import SamUI
import OSLog
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum LogsPage: String, CaseIterable, Identifiable, Sendable {
    case internalLogs = "internal"
    case systemIssues = "system"

    static func restored(_ id: String) -> Self { Self(rawValue: id) ?? .internalLogs }

    var id: String { rawValue }
    var title: String {
        switch self {
        case .internalLogs: "Internal Logs"
        case .systemIssues: "System Issues"
        }
    }
    var icon: String {
        switch self {
        case .internalLogs: "app.badge.checkmark"
        case .systemIssues: "desktopcomputer.trianglebadge.exclamationmark"
        }
    }
}

enum SystemLogRange: TimeInterval, CaseIterable, Identifiable, Sendable {
    case oneHour = 3_600
    case sixHours = 21_600
    case oneDay = 86_400

    var id: TimeInterval { rawValue }
    var title: String {
        switch self {
        case .oneHour: "Last Hour"
        case .sixHours: "Last 6 Hours"
        case .oneDay: "Last 24 Hours"
        }
    }
}

struct SystemLogLine: Identifiable, Sendable, Codable {
    enum Level: String, CaseIterable, Sendable, Codable {
        case error = "Error", fault = "Fault"

        /// Shares `LogLevel`'s scale, so a fault sorts just above an error.
        nonisolated var severity: Int { self == .fault ? LogLevel.error.rawValue - 1 : LogLevel.error.rawValue }
        nonisolated var icon: String { self == .fault ? "bolt.trianglebadge.exclamationmark.fill" : "xmark.circle.fill" }
    }
    let id: UUID
    let timestamp: Date
    let level: Level
    let source: String
    let message: String
}

@Observable
@MainActor
final class SystemLogReader {
    nonisolated static let maximumEntries = 500
    private(set) var entries: [SystemLogLine] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private var loadTask: Task<Void, Never>?
    private let read: @Sendable (SystemLogRange) throws -> [SystemLogLine]

    init(read: @escaping @Sendable (SystemLogRange) throws -> [SystemLogLine] = { try SystemLogReader.readEntriesInChild(range: $0) }) {
        self.read = read
    }

    func refresh(range: SystemLogRange) {
        loadTask?.cancel()
        isLoading = true
        errorMessage = nil
        entries = []
        let read = read
        loadTask = Task { [weak self] in
            do {
                let work = Task.detached(priority: .utility) { try read(range) }
                let entries = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                self?.entries = entries
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.errorMessage = error.localizedDescription
            }
            self?.isLoading = false
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    func close() {
        cancel()
        entries = []
        errorMessage = nil
    }

    nonisolated static let childFlag = "--read-system-log"
    nonisolated static let childDeadline: TimeInterval = 30

    /// Every in-process OSLogStore read keeps about 15 MB for good (macOS 27.2), so the app reads in a short-lived
    /// copy of its own binary and the memory goes back when that copy exits.
    nonisolated static func readEntriesInChild(range: SystemLogRange,
                                               executable: URL? = Bundle.main.executableURL) throws -> [SystemLogLine] {
        try Task.checkCancellation()
        guard let executable else { return try readEntries(range: range) }
        let child = Process()
        child.executableURL = executable
        child.arguments = [childFlag, String(Int(range.rawValue))]
        let output = Pipe()
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        let deadline = Date().addingTimeInterval(childDeadline)
        let captured = PipeCapture()
        let reader = DispatchGroup()
        let handle = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async(group: reader) {
            captured.read(handle, maximumBytes: .max, process: child, deadline: deadline.addingTimeInterval(4))
        }
        while child.isRunning, !Task.isCancelled, Date() < deadline { usleep(20_000) }
        let finished = !child.isRunning
        if !finished {
            child.terminate()
            let killDeadline = Date().addingTimeInterval(2)
            while child.isRunning, Date() < killDeadline { usleep(20_000) }
            if child.isRunning { Darwin.kill(child.processIdentifier, SIGKILL) }
        }
        reader.wait()
        try Task.checkCancellation()
        guard finished else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Reading the system log took too long."])
        }
        guard child.terminationStatus == 0 else {
            let reason = String(decoding: captured.data, as: UTF8.self)
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: reason.isEmpty ? "Could not read the system log." : reason
            ])
        }
        return try JSONDecoder().decode([SystemLogLine].self, from: captured.data)
    }

    /// The child side of `readEntriesInChild`: prints the entries as JSON, or why it failed, and exits before the app
    /// starts. The reason goes to stdout too, because macOS writes its own warnings to stderr.
    nonisolated static func runChildReadIfRequested(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.count == 3, arguments[1] == childFlag else { return }
        guard let seconds = TimeInterval(arguments[2]), let range = SystemLogRange(rawValue: seconds) else { exit(1) }
        do {
            FileHandle.standardOutput.write(try JSONEncoder().encode(readEntries(range: range)))
            exit(0)
        } catch {
            FileHandle.standardOutput.write(Data(failureText(error, isAdministrator: isAdministrator).utf8))
            exit(1)
        }
    }

    /// macOS opens the system log only for administrators, and its own error text does not say so.
    nonisolated static func failureText(_ error: any Error, isAdministrator: Bool) -> String {
        isAdministrator ? "Could not read the system log: \(error.localizedDescription)"
            : "Reading the system log needs an administrator account."
    }

    nonisolated private static var isAdministrator: Bool {
        var groups = [gid_t](repeating: 0, count: Int(NGROUPS_MAX))
        let count = getgroups(Int32(groups.count), &groups)
        let admin: gid_t = 80
        return groups.prefix(max(Int(count), 0)).contains(admin)
    }

    nonisolated static func readEntries(range: SystemLogRange) throws -> [SystemLogLine] {
        try Task.checkCancellation()
        let store = try OSLogStore(scope: .system)
        let now = Date()
        let cutoff = now.addingTimeInterval(-range.rawValue)
        let sequence = try store.getEntries(
            with: [.reverse],
            at: store.position(date: now),
            matching: NSPredicate(format: "messageType == error OR messageType == fault")
        )
        var result: [SystemLogLine] = []
        result.reserveCapacity(maximumEntries)
        for case let entry as OSLogEntryLog in sequence {
            try Task.checkCancellation()
            guard entry.date >= cutoff else { break }
            let source = [entry.subsystem, entry.category].filter { !$0.isEmpty }.joined(separator: "/")
            result.append(SystemLogLine(
                id: UUID(),
                timestamp: entry.date,
                level: entry.level == .fault ? .fault : .error,
                source: source.isEmpty ? entry.process : "\(entry.process) · \(source)",
                message: entry.composedMessage
            ))
            if result.count == maximumEntries { break }
        }
        return result
    }
}

nonisolated struct LogsRow: Identifiable, Sendable {
    let id: String
    let timestamp: Date
    let time: String
    let detailTime: String
    let exportTime: String
    let level: String
    /// `LogLevel.rawValue`, or `SystemLogLine.Level.severity`; lower is more severe.
    let severity: Int
    let symbol: String
    let source: String
    let message: String

    init(_ entry: LogEntryData, time: String, detailTime: String, exportTime: String) {
        id = entry.id.uuidString
        timestamp = entry.timestamp
        self.time = time
        self.detailTime = detailTime
        self.exportTime = exportTime
        severity = entry.level.rawValue
        switch entry.level {
        case .error: (level, symbol) = ("Error", "xmark.circle.fill")
        case .warning: (level, symbol) = ("Warning", "exclamationmark.triangle.fill")
        case .info: (level, symbol) = ("Info", "info.circle.fill")
        case .debug: (level, symbol) = ("Debug", "ant.fill")
        }
        source = entry.source
        message = entry.message
    }

    init(_ entry: SystemLogLine, time: String, detailTime: String, exportTime: String) {
        id = entry.id.uuidString
        timestamp = entry.timestamp
        self.time = time
        self.detailTime = detailTime
        self.exportTime = exportTime
        level = entry.level.rawValue
        severity = entry.level.severity
        symbol = entry.level.icon
        source = entry.source
        message = entry.message
    }

    var fileURL: URL? {
        let expanded = NSString(string: source).expandingTildeInPath
        return FileManager.default.fileExists(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
    }
}

nonisolated private struct PreparedLogs: Sendable {
    let rows: [LogsRow]
    let span: String?
    let readReach: String?
    let sources: [String]
}

nonisolated private struct LogsVersion: Equatable, Sendable {
    let count: Int
    /// A full list drops its oldest row when an older one from another log joins it.
    var firstID: UUID?
    let lastID: UUID?
}

nonisolated enum LogsPresentation {
    static func includes(severity: Int, source: String, message: String,
                         severities: Set<Int>, sourceFilter: String?, search: String) -> Bool {
        severities.contains(severity) && (sourceFilter == nil || source == sourceFilter)
            && (search.isEmpty || source.localizedCaseInsensitiveContains(search)
                || message.localizedCaseInsensitiveContains(search))
    }

    static func rowTimeFormatter(locale: Locale = .current, calendar: Calendar = .current,
                                 timeZone: TimeZone = .current) -> DateFormatter {
        formatter("Mdjmmss", locale: locale, calendar: calendar, timeZone: timeZone)
    }

    static func formatter(_ template: String, locale: Locale = .current, calendar: Calendar = .current,
                          timeZone: TimeZone = .current) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    /// Today's span shows only times, so the range fits beside the source filter.
    static func span(from first: Date, to last: Date, now: Date = Date(), locale: Locale = .current,
                     calendar: Calendar = .current, timeZone: TimeZone = .current) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        if calendar.isDate(first, inSameDayAs: last) {
            let time = formatter("jmmss", locale: locale, calendar: calendar, timeZone: timeZone)
            let times = "\(time.string(from: first)) – \(time.string(from: last))"
            if calendar.isDate(first, inSameDayAs: now) { return times }
            let date = formatter("yMMMd", locale: locale, calendar: calendar, timeZone: timeZone).string(from: first)
            return "\(date), \(times)"
        }
        let dateTime = formatter("yMMMdjmmss", locale: locale, calendar: calendar, timeZone: timeZone)
        return "\(dateTime.string(from: first)) – \(dateTime.string(from: last))"
    }

    /// How far back a System Issues read reaches once it stops at the row cap, such as "last 10 sec".
    static func readReach(_ entries: [SystemLogLine]) -> String? {
        guard entries.count >= SystemLogReader.maximumEntries,
              let oldest = entries.lazy.map({ $0.timestamp }).min(),
              let newest = entries.lazy.map({ $0.timestamp }).max() else { return nil }
        let reach = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .abbreviated,
                                              maximumUnitCount: 1)
            .format(.seconds(max(1, newest.timeIntervalSince(oldest).rounded())))
        return "last \(reach)"
    }

    static func exportTimeFormatter(timeZone: TimeZone = .current) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }

    static func sortOrder(column: String, direction: String) -> [KeyPathComparator<LogsRow>] {
        guard direction == "ascending" || direction == "descending" else {
            return [KeyPathComparator(\LogsRow.timestamp, order: .reverse)]
        }
        let order: SortOrder = direction == "ascending" ? .forward : .reverse
        switch column {
        case "time": return [KeyPathComparator(\LogsRow.timestamp, order: order)]
        case "level": return [KeyPathComparator(\LogsRow.severity, order: order)]
        case "source": return [KeyPathComparator(\LogsRow.source, order: order)]
        case "message": return [KeyPathComparator(\LogsRow.message, order: order)]
        default: return [KeyPathComparator(\LogsRow.timestamp, order: .reverse)]
        }
    }

    static func sortColumn(for comparator: KeyPathComparator<LogsRow>) -> String? {
        switch comparator.keyPath {
        case \LogsRow.timestamp: "time"
        case \LogsRow.severity: "level"
        case \LogsRow.source: "source"
        case \LogsRow.message: "message"
        default: nil
        }
    }
}

struct LogsWindowView: View {
    @AppStorage("logs.page") private var storedPage = LogsPage.internalLogs.rawValue
    private var page: LogsPage {
        get { LogsPage.restored(storedPage) }
        nonmutating set { storedPage = newValue.rawValue }
    }
    @State private var selectedLevels = Set(LogLevel.allCases)
    @State private var selectedSystemLevels = Set(SystemLogLine.Level.allCases)
    @State private var systemRange = SystemLogRange.oneHour
    @State private var systemLogs = SystemLogReader()
    @State private var search = ""
    @State private var searchFocus = 0

    var body: some View {
        LinearToolWindow(canvas: .logs, editorial: true) {
            LogsSidebar(
                page: Binding(get: { page }, set: { page = $0 }),
                selectedLevels: $selectedLevels,
                selectedSystemLevels: $selectedSystemLevels,
                systemLogs: systemLogs,
                search: $search,
                searchFocus: searchFocus
            )
        } content: {
            LinearToolPane(page: Binding(get: { page }, set: { page = $0 }), title: page.title) {
                EmptyView()
            } content: {
                content
            }
        }
            .background(WindowAccessor(identifier: "logs"))
            .onAppear {
                storedPage = page.rawValue
                if page == .systemIssues && systemLogs.entries.isEmpty && !systemLogs.isLoading {
                    systemLogs.refresh(range: systemRange)
                }
            }
            .onChange(of: page) { _, newPage in
                if newPage == .systemIssues && systemLogs.entries.isEmpty { systemLogs.refresh(range: systemRange) }
                else if newPage != .systemIssues { systemLogs.cancel() }
            }
            .onChange(of: systemRange) { _, _ in
                if page == .systemIssues { systemLogs.refresh(range: systemRange) }
            }
            .onDisappear { systemLogs.close() }
            .onOpenToolPage("logs") { open(page: $0) }
            .overlay(alignment: .topLeading) {
                Button("") { searchFocus &+= 1 }
                    .keyboardShortcut("f")
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }

    private var content: some View {
        LogsPageView(
            page: page,
            selectedLevels: selectedLevels,
            selectedSystemLevels: selectedSystemLevels,
            systemRange: $systemRange,
            systemLogs: systemLogs,
            search: search,
            clearFilters: clearFilters
        )
    }

    private func clearFilters() {
        search = ""
        selectedLevels = Set(LogLevel.allCases)
        selectedSystemLevels = Set(SystemLogLine.Level.allCases)
    }

    private func open(page pageID: String) {
        guard let requested = LogsPage(rawValue: pageID) else { return }
        page = requested
    }
}

private struct LogsSidebar: View {
    @Binding var page: LogsPage
    @Binding var selectedLevels: Set<LogLevel>
    @Binding var selectedSystemLevels: Set<SystemLogLine.Level>
    let systemLogs: SystemLogReader
    @Binding var search: String
    let searchFocus: Int

    @State private var logManager = LogManager.shared
    @State private var counts: [LogLevel: Int] = [:]
    @State private var countTask: Task<Void, Never>?

    private var version: LogsVersion {
        LogsVersion(count: logManager.logs.count, firstID: logManager.logs.first?.id, lastID: logManager.logs.last?.id)
    }

    var body: some View {
        SamLinearSidebar {
            SamLinearSearchField("Search logs", text: $search, accessibilityIdentifier: "logs.search",
                                     focusTrigger: searchFocus)
        } navigation: {
            SamLinearNavCaption("Sources")
            SamLinearNavRow(
                "Internal",
                systemImage: LogsPage.internalLogs.icon,
                selected: page == .internalLogs,
                count: logManager.logs.count
            ) { page = .internalLogs }
                .keyboardShortcut("1")
            SamLinearNavRow(
                "System issues",
                systemImage: LogsPage.systemIssues.icon,
                selected: page == .systemIssues,
                count: systemLogs.entries.count
            ) { page = .systemIssues }
                .keyboardShortcut("2")

            levelRows
        } bottom: {
            SamLinearNavRow("Settings", systemImage: "gearshape", shortcut: "⌘,") {
                ToolActionRouter.shared.open(toolID: "logs", page: "settings")
            }
                .keyboardShortcut(",")
        }
        .linearSidebarTitle("Event Viewer")
        .task { rebuildCounts() }
        .onChange(of: version) { rebuildCounts() }
        .onDisappear {
            countTask?.cancel()
            countTask = nil
        }
    }

    @ViewBuilder private var levelRows: some View {
        SamLinearNavCaption("Levels")
        if page == .systemIssues {
            ForEach(SystemLogLine.Level.allCases, id: \.self) { level in
                SamLinearNavRow(
                    level.rawValue,
                    systemImage: selectedSystemLevels.contains(level) ? level.icon : "circle",
                    count: systemLogs.entries.count(where: { $0.level == level })
                ) { if selectedSystemLevels.remove(level) == nil { selectedSystemLevels.insert(level) } }
                    .accessibilityValue(selectedSystemLevels.contains(level) ? "Included" : "Excluded")
            }
        } else {
            ForEach(LogLevel.allCases, id: \.self) { level in
                SamLinearNavRow(
                    level.name,
                    systemImage: selectedLevels.contains(level) ? level.icon : "circle",
                    count: counts[level, default: 0]
                ) { toggle(level) }
                    .accessibilityValue(selectedLevels.contains(level) ? "Included" : "Excluded")
            }
        }
    }

    private func toggle(_ level: LogLevel) {
        if selectedLevels.contains(level) { selectedLevels.remove(level) }
        else { selectedLevels.insert(level) }
    }

    private func rebuildCounts() {
        countTask?.cancel()
        let logs = logManager.logs
        countTask = Task {
            let prepared = await Task.detached(priority: .userInitiated) {
                Dictionary(grouping: logs, by: \.level).mapValues(\.count)
            }.value
            guard !Task.isCancelled else { return }
            counts = prepared
        }
    }
}

private struct LogsPageView: View {
    private static let columns: [SamGridColumn] = [
        SamGridColumn("Time", width: 168, textRole: .mono),
        SamGridColumn("Level", width: 96, textColor: SamLinearColor.secondary),
        SamGridColumn("Source", width: 215),
        SamGridColumn("Message", width: 500)
    ]

    let page: LogsPage
    let selectedLevels: Set<LogLevel>
    let selectedSystemLevels: Set<SystemLogLine.Level>
    @Binding var systemRange: SystemLogRange
    let systemLogs: SystemLogReader
    let search: String
    let clearFilters: () -> Void

    @State private var logManager = LogManager.shared
    @State private var selection: Set<String> = []
    @AppStorage("logs.sortColumn") private var sortColumn = "time"
    @AppStorage("logs.sortDirection") private var sortDirection = "descending"
    @State private var sortOrder = [KeyPathComparator(\LogsRow.timestamp, order: .reverse)]
    @State private var visibleRows: [LogsRow] = []
    @State private var visibleSpan: String?
    @State private var readReach: String?
    @State private var rowLoadTask: Task<Void, Never>?
    @State private var queuedRebuild: Task<Void, Never>?
    @State private var detailID: String?
    @State private var confirmClear = false
    @State private var sourceFilter: String?
    @State private var sources: [String] = []
    @State private var isExporting = false
    @State private var exportError: String?
    @AppStorage("logs.fontSize") private var logsFontSize = 11

    private var internalVersion: LogsVersion {
        page == .internalLogs
            ? LogsVersion(count: logManager.logs.count, firstID: logManager.logs.first?.id, lastID: logManager.logs.last?.id)
            : LogsVersion(count: 0, lastID: nil)
    }

    private var systemVersion: LogsVersion {
        page == .systemIssues
            ? LogsVersion(count: systemLogs.entries.count, lastID: systemLogs.entries.last?.id)
            : LogsVersion(count: 0, lastID: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionGap) {
            HStack(spacing: SamLinearMetrics.appletActionGap) {
                if page == .systemIssues {
                    SamLinearSelect(
                        choices: SystemLogRange.allCases.map { ($0, $0.title) },
                        selection: $systemRange,
                        accessibilityLabel: "System log time range",
                        width: SamLinearControlWidth.regular
                    )
                    SamLinearIconButton(systemImage: "arrow.clockwise", help: "Refresh system issues",
                                            size: SamLinearMetrics.toolbarButton) { systemLogs.refresh(range: systemRange) }
                        .disabled(systemLogs.isLoading)
                }
                SamLinearSelect(
                    choices: [(String?.none, "All sources")] + sources.map { (Optional($0), $0) },
                    selection: $sourceFilter,
                    accessibilityLabel: "Log source",
                    width: SamLinearControlWidth.regular
                )
                Spacer(minLength: 0)
                LinearCaption(summary)
                if page == .systemIssues {
                    Image(systemName: "info.circle")
                        .foregroundStyle(SamLinearColor.muted)
                        .help("Reads macOS errors and faults on demand, up to \(SystemLogReader.maximumEntries) entries. System issues are not stored.")
                        .accessibilityLabel("System issues are read on demand, limited to \(SystemLogReader.maximumEntries) entries, and not stored.")
                }
                Button("Copy") { copyRows() }.buttonStyle(SamLinearButtonStyle(.soft)).disabled(visibleRows.isEmpty)
                Button("Export") { exportRows() }.buttonStyle(SamLinearButtonStyle(.soft)).disabled(visibleRows.isEmpty || isExporting)
            }
            if let error = logManager.persistenceError ?? logManager.hostError, page == .internalLogs {
                SamLinearBanner(.error, title: "Internal log storage is unavailable: \(error)") { EmptyView() }
            }
            if let error = systemLogs.errorMessage, page == .systemIssues {
                SamLinearBanner(.error, title: error) {
                    Button("Try Again") { systemLogs.refresh(range: systemRange) }
                }
            }
            if systemLogs.isLoading && page == .systemIssues && systemLogs.entries.isEmpty {
                ProgressView("Reading system issues…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRows.isEmpty && filtersHideEntries {
                SamLinearEmptyState("No matching entries", systemImage: "magnifyingglass") {
                    Button("Clear Filters") {
                        sourceFilter = nil
                        clearFilters()
                    }
                    .buttonStyle(SamLinearButtonStyle(.soft))
                }
                    .frame(maxHeight: .infinity)
            } else if visibleRows.isEmpty {
                SamLinearEmptyState(
                    page == .internalLogs ? "No internal logs" : "No system issues",
                    systemImage: page == .internalLogs ? "doc.text" : "checkmark.circle"
                )
                    .frame(maxHeight: .infinity)
            } else {
                SamLinearAppletGroup {
                    Table(visibleRows, selection: $selection, sortOrder: sortBinding) {
                        TableColumn("Time", value: \LogsRow.timestamp) { row in
                            Text(row.time)
                                .textSelection(.enabled)
                                .samTableCell(Self.columns[0], position: .first)
                        }
                        .width(Self.columns[0].width)
                        TableColumn("Level", value: \LogsRow.severity) { row in
                            HStack(spacing: SamLinearSpace.tight) {
                                Image(systemName: row.symbol)
                                    .foregroundStyle(levelGlyphColor(row))
                                    .accessibilityHidden(true)
                                    .frame(width: SamLinearMetrics.navIcon, alignment: .leading)
                                Text(row.level)
                                    .lineLimit(1)
                            }
                                .textSelection(.enabled)
                                .samTableCell(Self.columns[1])
                        }
                        .width(Self.columns[1].width)
                        TableColumn("Source", value: \LogsRow.source) { row in
                            Text(row.source)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .samTableCell(Self.columns[2])
                        }
                        .width(Self.columns[2].width)
                        TableColumn("Message", value: \LogsRow.message) { row in
                            Text(row.message)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .textSelection(.enabled)
                                .samTableCell(Self.columns[3], position: .last)
                        }
                        .width(min: 300, ideal: Self.columns[3].width)
                    }
                    .contextMenu(forSelectionType: String.self) { selected in
                        logContextMenu(selected)
                    } primaryAction: { selected in
                        detailID = selected.first
                    }
                    .samNativeTable(columns: Self.columns)
                }
                .frame(maxHeight: .infinity)
            }
            if page == .internalLogs {
                Button("Clear Logs", role: .destructive) { confirmClear = true }
                    .buttonStyle(SamLinearButtonStyle(.destructive))
                    .disabled(logManager.logs.isEmpty)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, SamLinearEditorialMetrics.bodyTop)
        .padding(.horizontal, SamLinearEditorialMetrics.gutter)
        .padding(.bottom, SamLinearEditorialMetrics.bottom)
        .accessibilityIdentifier("logs.\(page.rawValue)")
        .task {
            sortOrder = LogsPresentation.sortOrder(column: sortColumn, direction: sortDirection)
            rebuildRows()
        }
        .task(id: page) {
            // Event Viewer follows the log that MacPowerToys writes in its own process.
            while Companion.isActive, page == .internalLogs, !Task.isCancelled {
                await logManager.loadHostLogs()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: page) {
            selection.removeAll()
            sourceFilter = nil
            rebuildRows()
        }
        .onChange(of: search) { rebuildRows() }
        .onChange(of: sourceFilter) { rebuildRows() }
        .onChange(of: selectedLevels) { rebuildRows() }
        .onChange(of: selectedSystemLevels) { rebuildRows() }
        .onChange(of: internalVersion) { queueRebuild() }
        .onChange(of: systemVersion) { rebuildRows() }
        .onChange(of: AppInitializer.shared.formattingRevision) { rebuildRows() }
        .onDisappear {
            rowLoadTask?.cancel()
            rowLoadTask = nil
            queuedRebuild?.cancel()
        }
        .sheet(isPresented: Binding(get: { detailID != nil }, set: { if !$0 { detailID = nil } })) {
            if let detailID, let row = row(for: detailID) {
                LogDetailSheet(row: row, fontSize: logsFontSize) { self.detailID = nil }
            }
        }
        .confirmationDialog("Clear all internal logs?", isPresented: $confirmClear) {
            Button("Clear Logs", role: .destructive) { Task { await logManager.clearLogs() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Companion.isActive ? "This hides every entry up to now. MacPowerToys deletes its own copy after two days."
                 : "This deletes every stored internal log entry.")
        }
        .alert("Could not export logs", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "The file could not be written.") }
    }

    private var filtersHideEntries: Bool {
        let hasEntries = page == .internalLogs ? !logManager.logs.isEmpty : !systemLogs.entries.isEmpty
        let levelsFiltered = page == .internalLogs
            ? selectedLevels.count < LogLevel.allCases.count
            : selectedSystemLevels.count < SystemLogLine.Level.allCases.count
        return hasEntries && (levelsFiltered || sourceFilter != nil || !search.isEmpty)
    }

    private var summary: String {
        guard let visibleSpan else { return "0 entries" }
        guard let readReach else { return "\(visibleRows.count) entries · \(visibleSpan)" }
        let limit = SystemLogReader.maximumEntries
        return visibleRows.count == limit ? "Newest \(limit) · \(readReach)" : "\(visibleRows.count) of newest \(limit) · \(readReach)"
    }

    private var sortBinding: Binding<[KeyPathComparator<LogsRow>]> {
        Binding(
            get: { sortOrder },
            set: {
                guard let comparator = $0.first,
                      let column = LogsPresentation.sortColumn(for: comparator) else { return }
                sortOrder = $0
                sortColumn = column
                sortDirection = comparator.order == .forward ? "ascending" : "descending"
                rebuildRows()
            }
        )
    }

    /// New lines rebuild the rows at most four times a second. A plain debounce would never run under a steady stream.
    private func queueRebuild() {
        guard queuedRebuild == nil else { return }
        queuedRebuild = Task {
            try? await Task.sleep(for: .milliseconds(250))
            queuedRebuild = nil
            guard !Task.isCancelled else { return }
            rebuildRows()
        }
    }

    private func rebuildRows() {
        rowLoadTask?.cancel()
        let internalEntries = page == .internalLogs ? logManager.logs : []
        let systemEntries = page == .systemIssues ? systemLogs.entries : []
        let page = page
        let severities = page == .internalLogs
            ? Set(selectedLevels.map(\.rawValue)) : Set(selectedSystemLevels.map(\.severity))
        let sourceFilter = sourceFilter
        let search = search
        let sortOrder = sortOrder
        let formattingRevision = AppInitializer.shared.formattingRevision

        rowLoadTask = Task {
            let prepared = await Task.detached(priority: .userInitiated) {
                // Snapshot formatting context once per revision, away from rendering.
                let locale = Locale.current
                let calendar = Calendar.current
                let timeZone = TimeZone.current
                let rowTimeFormatter = LogsPresentation.rowTimeFormatter(locale: locale, calendar: calendar, timeZone: timeZone)
                let detailFormatter = LogsPresentation.formatter("yMMMdjmmss", locale: locale, calendar: calendar, timeZone: timeZone)
                let exportFormatter = LogsPresentation.exportTimeFormatter(timeZone: timeZone)
                let source = page == .internalLogs
                    ? internalEntries.map { LogsRow($0, time: rowTimeFormatter.string(from: $0.timestamp),
                                               detailTime: detailFormatter.string(from: $0.timestamp),
                                               exportTime: exportFormatter.string(from: $0.timestamp)) }
                    : systemEntries.map { LogsRow($0, time: rowTimeFormatter.string(from: $0.timestamp),
                                               detailTime: detailFormatter.string(from: $0.timestamp),
                                               exportTime: exportFormatter.string(from: $0.timestamp)) }
                let rows = source
                    .filter {
                        LogsPresentation.includes(severity: $0.severity, source: $0.source, message: $0.message,
                                                  severities: severities, sourceFilter: sourceFilter, search: search)
                    }
                    .sorted(using: sortOrder)
                let firstTimestamp = rows.map(\.timestamp).min()
                let lastTimestamp = rows.map(\.timestamp).max()
                let span: String?
                if let firstTimestamp, let lastTimestamp {
                    span = LogsPresentation.span(from: firstTimestamp, to: lastTimestamp,
                                                 locale: locale, calendar: calendar, timeZone: timeZone)
                } else {
                    span = nil
                }
                return PreparedLogs(rows: rows, span: span, readReach: LogsPresentation.readReach(systemEntries),
                                    sources: Set(source.map(\.source)).sorted())
            }.value
            guard !Task.isCancelled else { return }
            guard formattingRevision == AppInitializer.shared.formattingRevision else { return }
            visibleRows = prepared.rows
            visibleSpan = prepared.span
            readReach = prepared.readReach
            sources = prepared.sources
            // A new range or a cleared log can drop the filtered source; a read in flight has no sources yet.
            if let current = self.sourceFilter, !prepared.sources.contains(current),
               !(page == .systemIssues && systemLogs.isLoading) {
                self.sourceFilter = nil
            }
        }
    }

    private func row(for id: String) -> LogsRow? { visibleRows.first { $0.id == id } }

    @ViewBuilder private func logContextMenu(_ ids: Set<String>) -> some View {
        if let id = ids.first, let row = row(for: id) {
            Button("Copy Row") { copy(rowText(row)) }
            Button("Copy Message") { copy(row.message) }
            Button("Show Details…") { detailID = row.id }
            if let url = row.fileURL {
                Button("Reveal Source") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    private func levelGlyphColor(_ row: LogsRow) -> Color {
        switch LogLevel(rawValue: row.severity) {
        case .warning: return SamLinearColor.warning
        case .info: return SamLinearColor.secondary
        case .debug: return SamLinearColor.muted
        case .error, nil: return SamLinearColor.destructiveText
        }
    }

    private func selectedOrVisibleRows() -> [LogsRow] {
        let chosen = visibleRows.filter { selection.contains($0.id) }
        return chosen.isEmpty ? visibleRows : chosen
    }

    private func rowText(_ row: LogsRow) -> String {
        "[\(row.exportTime)] [\(row.level)] \(row.source): \(row.message)"
    }

    private func copyRows() { copy(selectedOrVisibleRows().map(rowText).joined(separator: "\n")) }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func exportRows() {
        if DemoMode.blocks("logs.export") { return }
        guard !isExporting,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "logs" && $0.isVisible }) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = page == .internalLogs ? "MacPowerToys-Internal-Logs.txt" : "MacPowerToys-System-Issues.txt"
        panel.allowedContentTypes = [.plainText]
        let text = selectedOrVisibleRows().map(rowText).joined(separator: "\n")
        isExporting = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { isExporting = false; return }
            SeparateAppSettings.shared.viewer?.beginWork()
            Task { @MainActor in
                defer { SeparateAppSettings.shared.viewer?.endWork() }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try text.write(to: url, atomically: true, encoding: .utf8)
                    }.value
                } catch { exportError = error.localizedDescription }
                isExporting = false
            }
        }
    }
}

struct LogDetailSheet: View {
    let row: LogsRow
    let fontSize: Int
    let close: () -> Void

    var body: some View {
        SamLinearSheet("Log Entry", width: .large, close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: SamLinearSpace.section) {
                    SamLinearAppletGroup {
                        detailRow("Time", row.detailTime)
                        detailRow("Level", row.level)
                        detailRow("Source", row.source)
                    }
                    Text(row.message)
                        .font(.system(size: CGFloat(fontSize), design: .monospaced))
                        .foregroundStyle(SamLinearColor.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, minHeight: SamLinearSpace.page * 4, alignment: .topLeading)
                        .padding(SamLinearMetrics.appletRowPadding)
                        .background(SamLinearColor.fillGroup,
                                    in: RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius, style: .continuous)
                            .strokeBorder(SamLinearColor.line, lineWidth: 1))
                }
            }
            .samScrollIndicators()
            .frame(maxHeight: SamWindowCanvas.logs.size.height / 2)
        } footer: {
            Button("Copy Message") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.message, forType: .string)
            }
            .buttonStyle(SamLinearButtonStyle(.push))
            Button("Done", action: close)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(SamLinearButtonStyle(.push))
        }
    }

    /// A label and a selectable value, so time, level, and source copy like the message.
    private func detailRow(_ label: String, _ value: String) -> some View {
        SamLinearAppletRow(label) {
            Text(value).linearText(color: SamLinearColor.secondary).textSelection(.enabled)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, SamLinearSpace.tight)
        }
    }
}

struct LogsSettingsView: View {
    @AppStorage("logs.fontSize") private var fontSize = 11

    var body: some View {
        SamLinearAppletSection("Event Viewer") {
            SamLinearAppletRow("Detail text size", systemImage: "textformat.size") {
                SamLinearSelect(
                    choices: [(10, "Small"), (11, "Default"), (12, "Large"), (14, "Extra Large")],
                    selection: $fontSize,
                    accessibilityLabel: "Detail text size",
                    width: SamLinearControlWidth.regular
                )
            }
            .help("Message text size in the Log Entry window. The log table keeps the standard size.")
            SamLinearAppletRow("Retention", value: "\(LogManager.retentionDays) days", systemImage: "calendar")
                .help("Fixed policy for internal logs.")
            SamLinearAppletRow("System issues", value: "Not stored", systemImage: "exclamationmark.triangle")
                .help("Read from macOS only when requested.")
        }
    }
}
#endif
