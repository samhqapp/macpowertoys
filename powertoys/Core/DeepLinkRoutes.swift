import Foundation

// The pure URL parsing for deep links, kept apart so `make props` checks it with no app host.

extension DeepLinkHandler {
    nonisolated static func isSupportedScheme(_ scheme: String?, companion: String? = companionScheme) -> Bool {
        scheme == "macpowertoys" || scheme == "powertoys" || (scheme != nil && scheme == companion)
    }

    /// A separate app (`Companion`) answers only its own links, such as `macpowertoys.portman://open/portman`.
    nonisolated static let companionScheme: String? = {
        let id = Bundle.main.bundleIdentifier ?? "", base = "com.surajmandal."
        return Bundle.main.object(forInfoDictionaryKey: "MPTCompanionTool") != nil && id.hasPrefix(base) ? String(id.dropFirst(base.count)) : nil
    }()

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

/// Keep the enum-style allowlist when a build adds IDs at registration time.
nonisolated protocol RegisteredID: RawRepresentable, CaseIterable, Hashable where RawValue: Equatable {}

extension RegisteredID {
    nonisolated init?(rawValue: RawValue) {
        guard let match = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = match
    }
}

nonisolated struct ToolActionID: RegisteredID, Codable, Sendable {
    let rawValue: String
    private init(_ value: String) { rawValue = value }
    static let rulerOpen = Self("ruler.open")
    static let rulerSettings = Self("ruler.settings")
    static let awakeOpen = Self("awake.open")
    static let awakeToggle = Self("awake.toggle")
    static let awakeIndefinite = Self("awake.indefinite")
    static let awakeTimed = Self("awake.timed")
    static let awakeUntil = Self("awake.until")
    static let colorPickerPick = Self("color-picker.pick")
    static let colorPickerHistory = Self("color-picker.history")
    static let colorPickerCopyLast = Self("color-picker.copy-last")
    static let colorPickerQuick = Self("color-picker.quick")
    static let textExtractorCapture = Self("text-extractor.capture")
    static let textExtractorOpen = Self("text-extractor.open")
    static let portmanOpen = Self("portman.open")
    static let stageManagerToggle = Self("stage-manager.toggle")
    static let stageManagerNext = Self("stage-manager.next")
    static let stageManagerPrevious = Self("stage-manager.previous")
    static let stageWindowLeftHalf = Self("stage-manager.window.left-half")
    static let stageWindowRightHalf = Self("stage-manager.window.right-half")
    static let stageWindowTopHalf = Self("stage-manager.window.top-half")
    static let stageWindowBottomHalf = Self("stage-manager.window.bottom-half")
    static let stageWindowTopLeft = Self("stage-manager.window.top-left")
    static let stageWindowTopRight = Self("stage-manager.window.top-right")
    static let stageWindowBottomLeft = Self("stage-manager.window.bottom-left")
    static let stageWindowBottomRight = Self("stage-manager.window.bottom-right")
    static let stageWindowMaximize = Self("stage-manager.window.maximize")
    static let stageWindowCenter = Self("stage-manager.window.center")
    static let stageWindowLeft80 = Self("stage-manager.window.left-80")
    static let stageWindowRight80 = Self("stage-manager.window.right-80")
    static let stageWindowCenterHalf = Self("stage-manager.window.center-half")
    static let stageWindowFirstThird = Self("stage-manager.window.first-third")
    static let stageWindowCenterThird = Self("stage-manager.window.center-third")
    static let stageWindowLastThird = Self("stage-manager.window.last-third")
    static let stageWindowFirstTwoThirds = Self("stage-manager.window.first-two-thirds")
    static let stageWindowLastTwoThirds = Self("stage-manager.window.last-two-thirds")
    static let stageWindowNextDisplay = Self("stage-manager.window.next-display")

    static let allCases: [Self] = {
        var ids: [Self] = [
            .rulerOpen, .rulerSettings, .awakeOpen, .awakeToggle, .awakeIndefinite, .awakeTimed, .awakeUntil,
            .colorPickerPick, .colorPickerHistory, .colorPickerCopyLast, .colorPickerQuick,
            .textExtractorCapture, .textExtractorOpen, .stageManagerToggle, .stageManagerNext,
            .stageManagerPrevious, .stageWindowLeftHalf, .stageWindowRightHalf, .stageWindowTopHalf,
            .stageWindowBottomHalf, .stageWindowTopLeft, .stageWindowTopRight, .stageWindowBottomLeft,
            .stageWindowBottomRight, .stageWindowMaximize, .stageWindowCenter, .stageWindowLeft80,
            .stageWindowRight80, .stageWindowCenterHalf, .stageWindowFirstThird, .stageWindowCenterThird,
            .stageWindowLastThird, .stageWindowFirstTwoThirds, .stageWindowLastTwoThirds, .stageWindowNextDisplay
        ]
        #if MPT_EXTRAS
        ids.append(.portmanOpen)
        #endif
        #if MPT_PRO
        ids += AppletHooks.actions.map { Self($0.id) }
        #endif
        return ids
    }()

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
        "input-control": "input-devices",
        // A removed tool: its old links open the main window.
        "mac-tweaks": "main"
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
        #if MPT_PRO
        if let registered = AppletHooks.actions.first(where: { $0.id == value }), !registered.action.allowsURL {
            return nil
        }
        #endif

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
