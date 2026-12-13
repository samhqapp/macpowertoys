import Foundation

// The pure URL parsing for deep links, kept apart so `make props` checks it with no app host.

extension DeepLinkHandler {
    nonisolated static func isSupportedScheme(_ scheme: String?) -> Bool {
        scheme == "macpowertoys" || scheme == "powertoys"
    }

    nonisolated static func isResourceCountsDiagnosticsURL(_ url: URL) -> Bool {
        url.scheme == "macpowertoys"
            && url.host == "diagnostics"
            && url.path == "/resource-counts"
            && url.query == nil
            && url.fragment == nil
            && url.user == nil
            && url.password == nil
            && url.port == nil
    }
}

nonisolated struct OpenToolRoute: Equatable, Sendable {
    let tool: String
    let page: String?

    static func parse(_ url: URL) -> Self? {
        guard DeepLinkHandler.isSupportedScheme(url.scheme), url.host == "open",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return nil }
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              path.hasPrefix("/"), path.utf8.count <= 8_192 else { return nil }
        var values: [String] = []
        for part in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            guard let value = String(part).removingPercentEncoding,
                  !value.isEmpty, value != ".", value != "..", value.utf8.count <= 255,
                  !value.contains("/"), !value.contains("\\"),
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            values.append(value)
        }
        guard let tool = values.first, tool.utf8.count <= 80, tool.utf8.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        }) else { return nil }
        // Bound the decoded page, while allowing any number of path segments.
        let page = values.dropFirst().joined(separator: "/")
        guard page.utf8.count <= 2_048 else { return nil }
        return Self(tool: tool, page: values.count > 1 ? page : nil)
    }
}

enum ToolActionID: String, CaseIterable, Codable, Sendable {
    case rulerOpen = "ruler.open"
    case rulerSettings = "ruler.settings"
    case awakeOpen = "awake.open"
    case awakeToggle = "awake.toggle"
    case awakeIndefinite = "awake.indefinite"
    case awakeTimed = "awake.timed"
    case awakeUntil = "awake.until"
    case colorPickerPick = "color-picker.pick"
    case colorPickerHistory = "color-picker.history"
    case colorPickerCopyLast = "color-picker.copy-last"
    case colorPickerQuick = "color-picker.quick"
    case textExtractorCapture = "text-extractor.capture"
    case textExtractorOpen = "text-extractor.open"
    case portmanOpen = "portman.open"
    case stageManagerToggle = "stage-manager.toggle"
    case stageManagerNext = "stage-manager.next"
    case stageManagerPrevious = "stage-manager.previous"
    case stageWindowLeftHalf = "stage-manager.window.left-half"
    case stageWindowRightHalf = "stage-manager.window.right-half"
    case stageWindowTopHalf = "stage-manager.window.top-half"
    case stageWindowBottomHalf = "stage-manager.window.bottom-half"
    case stageWindowTopLeft = "stage-manager.window.top-left"
    case stageWindowTopRight = "stage-manager.window.top-right"
    case stageWindowBottomLeft = "stage-manager.window.bottom-left"
    case stageWindowBottomRight = "stage-manager.window.bottom-right"
    case stageWindowMaximize = "stage-manager.window.maximize"
    case stageWindowCenter = "stage-manager.window.center"
    case stageWindowLeft80 = "stage-manager.window.left-80"
    case stageWindowRight80 = "stage-manager.window.right-80"
    case stageWindowCenterHalf = "stage-manager.window.center-half"
    case stageWindowNextDisplay = "stage-manager.window.next-display"

    var toolID: String {
        rawValue.split(separator: ".").first.map(String.init) ?? rawValue
    }

    var opensWindow: Bool {
        switch self {
        case .awakeOpen, .colorPickerHistory, .textExtractorOpen:
            true
        default:
            false
        }
    }
}

struct ToolActionRequest: Equatable, Sendable {
    let action: ToolActionID
    var parameters: [String: String] = [:]
    var activateApp = true
}

extension ToolActionRouter {
    private static let windowAliases: [String: String] = [
        "cloud-sync": "rclone",
        "cloudsync": "rclone",
        "rsync": "rclone",
        "settings": "main",
        "home": "main",
        "window-control": "stage-manager",
        "input-control": "input-devices"
    ]

    static func resolvedWindowID(_ toolID: String) -> String {
        windowAliases[toolID] ?? toolID
    }

    nonisolated static func windowIdentifier(_ identifier: String?, matches toolID: String) -> Bool {
        guard toolID != "ruler", let identifier else { return false }
        return identifier == toolID || identifier.hasPrefix("\(toolID)-")
    }

    nonisolated static func request(from url: URL) -> ToolActionRequest? {
        guard DeepLinkHandler.isSupportedScheme(url.scheme), url.host == "run" else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count == 1, let value = components.first,
              let action = ToolActionID(rawValue: value)
        else { return nil }

        var parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .reduce(into: [String: String]()) { result, item in
                if let value = item.value { result[item.name] = value }
            } ?? [:]
        // A launcher (Raycast) asks for the picker or capture itself; plain background links only open the applet.
        let activateApp = parameters.removeValue(forKey: "activate") == "1"
        return ToolActionRequest(action: action, parameters: parameters, activateApp: activateApp)
    }
}
