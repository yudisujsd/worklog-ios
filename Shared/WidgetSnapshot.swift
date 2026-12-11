import Foundation

/// Shared data deliberately excludes credentials, identity and payroll amounts.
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
    static let appGroup = "group.8429d3d57d343b13.3"
    static let widgetKind = "WorkLogSnapshot"
    // Unique filename avoids collisions with other apps authorized for this group.
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("com.worklog.mobile.widget.snapshot-v2.json")
    }
    static var available: Bool { file != nil }
    static func read() -> WidgetSnapshot? {
        guard let url = file, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
    @discardableResult static func write(_ snapshot: WidgetSnapshot) -> Bool {
        guard let url = file else { return false }
        do {
            let sanitized = WidgetSnapshot(userName: "", running: snapshot.running, startDate: nil,
                todaySeconds: snapshot.todaySeconds, monthHours: snapshot.monthHours,
                sampledAt: snapshot.sampledAt, stale: snapshot.stale)
            let data = try JSONEncoder().encode(sanitized)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return (try? Data(contentsOf: url)) == data
        } catch { return false }
    }
    static func clear() { if let url = file { try? FileManager.default.removeItem(at: url) } }
}
