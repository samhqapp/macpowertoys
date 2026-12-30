//
//  DemoEventViewer.swift
//  powertoys
//

#if MPT_DEMO && MPT_EXTRAS
import Foundation

/// Sample lines only from tools of the app itself: these pictures are public.
@MainActor
enum DemoEventViewer {
    private struct Line {
        let minutesAgo: Double
        let level: LogLevel
        let source: String
        let message: String
    }

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    private static let lines = [
        Line(minutesAgo: 38, level: .info, source: "App", message: "MacPowerToys \(version) started"),
        Line(minutesAgo: 37, level: .info, source: "Color Picker", message: "Loaded 11 saved colors"),
        Line(minutesAgo: 35, level: .info, source: "Input Control", message: "Found MX Master 3S and Magic Trackpad"),
        Line(minutesAgo: 31, level: .info, source: "RSync UI", message: "Transfer started: Photos → Google Drive"),
        Line(minutesAgo: 27, level: .info, source: "Awake", message: "Keeping this Mac awake for 1 hour"),
        Line(minutesAgo: 22, level: .warning, source: "RSync UI", message: "Retrying 2 files after a network timeout"),
        Line(minutesAgo: 19, level: .info, source: "Color Picker", message: "Copied #3A7BF2 as HEX"),
        Line(minutesAgo: 15, level: .info, source: "RSync UI", message: "Transfer finished: 1,284 files, 2.1 GB"),
        Line(minutesAgo: 11, level: .info, source: "Text Extractor", message: "Recognized 14 lines in 0.31 s"),
        Line(minutesAgo: 8, level: .error, source: "Input Control", message: "Could not read the Magic Mouse battery level"),
        Line(minutesAgo: 5, level: .info, source: "RSync UI", message: "Transfer started: Projects → Backblaze"),
        Line(minutesAgo: 2, level: .debug, source: "Awake", message: "35 minutes left"),
    ]

    private static let warningAt = 1.6
    private static let warning = "Google Drive is slow, trying again in 30 s"

    static func seed() {
        let now = Date()
        LogManager.shared.demoReplace(with: lines.map { line in
            LogEntryData(id: UUID(), timestamp: now.addingTimeInterval(-line.minutesAgo * 60),
                         level: line.level, source: line.source, message: line.message)
        })
    }

    static var scene: DemoScene {
        DemoScene(
            open: {
                seed()
                ToolActionRouter.shared.open(toolID: "logs", activateApp: false)
            },
            steps: [DemoStep(at: warningAt) { LogManager.shared.warning(warning, source: "RSync UI") }]
        )
    }
}
#endif
