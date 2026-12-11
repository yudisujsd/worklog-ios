import Foundation

/// Deliberately contains no credentials, payroll amounts, JSON wrappers or network code.
struct WidgetSnapshot: Codable {
    let userName: String
    let running: Bool
    let startDate: Date?
    let todaySeconds: Double
    let monthHours: Double
    let sampledAt: Date
    let stale: Bool

    var needsRefresh: Bool { stale || Date().timeIntervalSince(sampledAt) > 15 * 60 }
}

enum WidgetSnapshotStorage {
    static let appGroup = "group.com.worklog.mobile"
    static let widgetKind = "WorkLogSnapshot"
    private static let key = "worklog.widget.snapshot.v1"

    /// A missing/mismatched App Group must not crash or silently write to a
    /// non-shared suite. The widget displays its unconfigured state instead.
    private static var suite: UserDefaults? {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) != nil else { return nil }
        return UserDefaults(suiteName: appGroup)
    }
    static var available: Bool { suite != nil }
    static func read() -> WidgetSnapshot? {
        guard let data = suite?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
    @discardableResult static func write(_ snapshot: WidgetSnapshot) -> Bool {
        guard let defaults = suite, let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: key)
        return true
    }
    static func clear() { suite?.removeObject(forKey: key) }
}
