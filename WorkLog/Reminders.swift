import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

/// Preferences are global to this device, not attached to a server user.
@MainActor final class ReminderManager: ObservableObject {
    static let shared = ReminderManager()
    @Published private(set) var enabledIn: Bool
    @Published private(set) var enabledOut: Bool
    @Published var inTime: Date { didSet { savePreferences() } }
    @Published var outTime: Date { didSet { savePreferences() } }
    @Published var weekdays: Set<Int> { didSet { savePreferences() } }
    @Published private(set) var permission: UNAuthorizationStatus = .notDetermined
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private var generation = 0
    private static let prefix = "worklog.local.reminder."

    private init() {
        let d = UserDefaults.standard
        enabledIn = d.bool(forKey: "reminder.in.enabled")
        enabledOut = d.bool(forKey: "reminder.out.enabled")
        inTime = Self.time(d.object(forKey: "reminder.in.minute") as? Int ?? 9 * 60)
        outTime = Self.time(d.object(forKey: "reminder.out.minute") as? Int ?? 18 * 60)
        weekdays = Set(d.array(forKey: "reminder.weekdays") as? [Int] ?? [2,3,4,5,6])
    }
    private static func time(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
    }
    private func minutes(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
    private func savePreferences() {
        defaults.set(enabledIn, forKey: "reminder.in.enabled")
        defaults.set(enabledOut, forKey: "reminder.out.enabled")
        defaults.set(minutes(inTime), forKey: "reminder.in.minute")
        defaults.set(minutes(outTime), forKey: "reminder.out.minute")
        defaults.set(weekdays.sorted(), forKey: "reminder.weekdays")
    }
    private var identifiers: [String] {
        (1...7).flatMap { [Self.prefix + "in.\($0)", Self.prefix + "out.\($0)"] }
    }
    private func cancel() {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
    /// Cancels this app's reminder notifications and disables both toggles.
    /// Never cancels unrelated notification identifiers.
    func clear() {
        generation += 1
        enabledIn = false
        enabledOut = false
        cancel()
        savePreferences()
    }
    func inspectPermission() async {
        permission = await center.notificationSettings().authorizationStatus
    }
    /// This is the ONLY permission-requesting entry point; call from user enable.
    func setEnabled(_ value: Bool, forClockIn: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = ""
        if value {
            await inspectPermission()
            if permission == .notDetermined {
                do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
                catch { message = "无法申请通知权限：\(error.localizedDescription)" }
                await inspectPermission()
            }
            guard permission == .authorized || permission == .provisional || permission == .ephemeral else {
                if forClockIn { enabledIn = false } else { enabledOut = false }
                savePreferences()
                await reschedule()
                message = "通知权限未开启，请前往系统设置允许通知。"
                return
            }
        }
        if forClockIn { enabledIn = value } else { enabledOut = value }
        savePreferences()
        await reschedule()
    }
    /// Safe to call after preference edits or entering foreground. Does not prompt.
    func reschedule() async {
        generation += 1
        let token = generation
        cancel()
        await inspectPermission()
        guard token == generation else { return }
        guard permission == .authorized || permission == .provisional || permission == .ephemeral else { return }
        guard !weekdays.isEmpty else { message = "请选择至少一个提醒日期。"; return }
        message = ""
        for (isIn, enabled, date) in [(true, enabledIn, inTime), (false, enabledOut, outTime)] where enabled {
            for day in weekdays.sorted() where (1...7).contains(day) {
                guard token == generation else { return }
                let content = UNMutableNotificationContent()
                content.title = isIn ? "上班时间提醒" : "下班时间提醒"
                content.body = "打开工时，核对今天的打卡记录。此为本机定时提醒，不代表服务器打卡状态。"
                content.sound = .default
                var parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                parts.weekday = day
                let request = UNNotificationRequest(identifier: Self.prefix + (isIn ? "in." : "out.") + String(day), content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: true))
                do { try await center.add(request) }
                catch { message = "提醒设置失败：\(error.localizedDescription)" }
                if token != generation { center.removePendingNotificationRequests(withIdentifiers: [request.identifier]); return }
            }
        }
    }
    /// Notifications are intentionally generic, independent of server status.
    func reconcile(state: J) async { await reschedule() }
}

struct RemindersSettingsView: View {
    @StateObject private var manager = ReminderManager.shared
    @Environment(\.scenePhase) private var scenePhase
    private let days = [(2,"一"),(3,"二"),(4,"三"),(5,"四"),(6,"五"),(7,"六"),(1,"日")]
    var body: some View {
        Form {
            Section {
                Toggle("上班提醒", isOn: Binding(get: { manager.enabledIn }, set: { value in Task { await manager.setEnabled(value, forClockIn: true) } })).disabled(manager.busy)
                DatePicker("上班提醒时间", selection: $manager.inTime, displayedComponents: .hourAndMinute)
                Toggle("下班提醒", isOn: Binding(get: { manager.enabledOut }, set: { value in Task { await manager.setEnabled(value, forClockIn: false) } })).disabled(manager.busy)
                DatePicker("下班提醒时间", selection: $manager.outTime, displayedComponents: .hourAndMinute)
            } header: { Text("本机定时提醒") } footer: { Text("时间跟随设备当前时区。不判断服务器是否已打卡，也不会自动打卡。设置对本机所有账号生效。") }
            Section("提醒日期") {
                ForEach(days, id: \.0) { day, name in
                    Toggle("星期" + name, isOn: Binding(get: { manager.weekdays.contains(day) }, set: { enabled in if enabled { manager.weekdays.insert(day) } else { manager.weekdays.remove(day) } }))
                }
            }
            Section {
                if manager.permission == .denied {
                    Text("系统已拒绝通知权限。开启通知后返回本页即可重新安排提醒。").foregroundStyle(.orange)
                    Link("打开系统设置", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
                if !manager.message.isEmpty { Text(manager.message).font(.footnote).foregroundStyle(.secondary) }
                Button("关闭并取消所有打卡提醒", role: .destructive) { manager.clear() }
            } footer: { Text("首次主动开启提醒时才申请通知权限。关闭提醒会取消已安排和已送达的本应用打卡提醒。系统专注模式等设置可能影响送达。") }
        }
        .navigationTitle("打卡提醒")
        .task { await manager.reschedule() }
        .onChange(of: manager.inTime) { _ in Task { await manager.reschedule() } }
        .onChange(of: manager.outTime) { _ in Task { await manager.reschedule() } }
        .onChange(of: manager.weekdays) { _ in Task { await manager.reschedule() } }
        .onChange(of: scenePhase) { phase in if phase == .active { Task { await manager.reschedule() } } }
    }
}

/// Main-app-only conversion from API JSON; the extension never links J or credentials.
@MainActor enum WidgetBridge {
    @discardableResult static func update(state: J, sampledAt: Date, stale: Bool) -> Bool {
        let e = state["earn"]
        let running = state["running"].bool
        let raw = e["secs"].double
        let dinner = e["start_min"].double + floor(raw / 60) > e["dinner_after_min"].double ? e["dinner_break_min"].double : 0
        let seconds: Double
        if running {
            seconds = max(0, raw - (e["brk"].double + dinner) * 60)
        } else {
            seconds = state["shifts"].array.filter { $0["date"].string == state["today"].string }.reduce(0) { $0 + $1["hours"].double * 3600 }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let start = formatter.date(from: state["today"].string + " " + state["running_start"].string)
        let snapshot = WidgetSnapshot(userName: state["user"]["name"].string, running: running, startDate: running ? start : nil, todaySeconds: seconds.isFinite ? seconds : 0, monthHours: state["month"]["hours"].double, sampledAt: sampledAt, stale: stale)
        let saved = WidgetSnapshotStorage.write(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshotStorage.widgetKind)
        return saved
    }
    static func clear() {
        WidgetSnapshotStorage.clear()
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshotStorage.widgetKind)
    }
}
