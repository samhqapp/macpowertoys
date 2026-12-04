import Foundation

// App types the shell files (deep links, Awake, Marketplace) only name. The props never reach real app state.
final class DeepLinkHandler {}
final class ToolActionRouter {}
enum ToolCategory { case dev, text, files, system }

/// Always blocks, so the linked AwakeService never takes a real power assertion during props.
enum DemoMode {
    static func blocks(_ feature: String) -> Bool { true }
}

final class SettingsManager {
    static let shared = SettingsManager()
    func isToolEnabled(_ toolID: String) -> Bool { true }
}

extension Notification.Name {
    static let toolActionRequested = Notification.Name("toolActionRequested")
}
