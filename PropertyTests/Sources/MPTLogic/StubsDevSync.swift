// App types the linked Dev Sync files only name.
final class LogManager {
    static let shared = LogManager()
    func error(_ message: String, source: String = "App") {}
    func warning(_ message: String, source: String = "App") {}
}
