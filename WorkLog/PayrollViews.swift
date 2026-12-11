import SwiftUI

struct ShiftDetailTarget: Identifiable {
    let id = UUID()
    let shift: J
}

/// Values are returned by the server, not recomputed using current phone settings.
struct ShiftSalaryDetailView: View {
    @EnvironmentObject private var store: WorkLogStore
    @Environment(\.dismiss) private var dismiss
    let initialShift: J
    @State private var updated: J?
    @State private var editor: EditorTarget?
    @State private var removed = false
    private var shift: J { updated ?? initialShift }
    var body: some View {
        NavigationStack {
            Form {
                if removed {
                    Section { Text("该记录已删除。").foregroundStyle(.secondary) }
                } else {
                    Section("班次") {
                        value("日期", shift["date"].string + " " + shift["week"].string)
                        value("开始", shift["start"].string)
                        value("结束", shift["open"].bool ? "尚未下班" : shift["end"].string)
                        value("来源", shift["manual"].bool ? "手动补卡" : "打卡")
                        value("日期类型", ["workday":"工作日", "weekend":"周末", "holiday":"节假日"][shift["kind"].string] ?? shift["kind"].string)
                    }
                    Section {
                        value("原休息", "\(shift["brk"].int) 分钟")
                        value("额外餐时", "\(shift["dinner_brk"].int) 分钟")
                        value("合计扣除", "\(shift["total_brk"].int) 分钟")
                        value("扣休息后、取整前", number(shift["raw_hours"].double) + " 小时")
                        value("结算工时", number(shift["hours"].double) + " 小时")
                        value("其中加班", number(shift["ot"].double) + " 小时")
                    } header: { Text("工时计算") } footer: {
                        Text("取整前工时已经扣除原休息和额外餐时，不是上下班间隔。晚于18:00结束（含跨夜）额外扣餐时30分钟，结算按半小时向下取整。")
                    }
                    Section {
                        value("正常工时折合", cash(shift["work_pay"].double))
                        value("加班费", cash(shift["ot_pay"].double))
                        value("当日折合合计", cash(shift["pay"].double))
                    } header: { Text(shift["open"].bool ? "待结算" : "金额明细") } footer: {
                        Text(shift["open"].bool ? "班次尚未结束，以上工时和金额未结算，不代表实时计时。" : "以上为服务器按当前设置计算的当日折合金额。月薪制应发按月度底薪＋加班费－请假扣款计算，不把每日正常工时折合金额重复累加。")
                    }
                    if !shift["note"].string.isEmpty { Section("备注") { Text(shift["note"].string) } }
                }
            }
            .navigationTitle("班次结算明细").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("编辑") { editor = EditorTarget(kind: .shift, record: shift) }.disabled(removed) }
            }
            .sheet(item: $editor, onDismiss: { Task { await reload() } }) { RecordEditor(target: $0) }
        }
    }
    @MainActor private func reload() async {
        let uid = store.state["user"]["id"].int
        guard let result = await store.fetchMonth(String(initialShift["date"].string.prefix(7))), uid > 0, store.state["user"]["id"].int == uid else { return }
        if let latest = result["shifts"].array.first(where: { $0["id"].int == initialShift["id"].int }) { updated = latest } else { removed = true }
    }
    private func number(_ amount: Double) -> String { String(format: "%.2f", amount) }
    private func cash(_ amount: Double) -> String { "¥" + number(amount) }
    private func value(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) { Text(label); Spacer(); Text(text).foregroundStyle(.secondary).multilineTextAlignment(.trailing).monospacedDigit() }
    }
}

private struct PayrollEntry: Codable {
    let uid: Int
    let month: String
    let expected: Double
    let actual: Double
    let note: String
    let savedAt: Date
}

/// Deliberately local-only: no shared UserDefaults key, no salary upload.
/// Each account has a separate protected, backup-excluded directory.
private enum PayrollDisk {
    static func url(uid: Int, month: String) throws -> URL {
        guard uid > 0, month.range(of: "^[0-9]{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil else { throw CocoaError(.fileReadInvalidFileName) }
        var directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("LocalPayroll", isDirectory: true).appendingPathComponent("account-\(uid)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues(); flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        return directory.appendingPathComponent(month + ".json")
    }
    static func load(uid: Int, month: String) throws -> PayrollEntry? {
        let file = try url(uid: uid, month: month)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let entry = try JSONDecoder().decode(PayrollEntry.self, from: Data(contentsOf: file))
        guard entry.uid == uid, entry.month == month else { throw CocoaError(.fileReadCorruptFile) }
        return entry
    }
    static func save(_ entry: PayrollEntry) throws {
        try JSONEncoder().encode(entry).write(to: url(uid: entry.uid, month: entry.month), options: [.atomic, .completeFileProtection])
    }
}

struct PayrollReconciliationView: View {
    @EnvironmentObject private var store: WorkLogStore
    @State private var month = Date()
    @State private var expected: Double?
    @State private var actual = ""
    @State private var note = ""
    @State private var entry: PayrollEntry?
    @State private var loading = false
    @State private var loadedKey = ""
    @State private var notice = ""
    private var uid: Int { store.state["user"]["id"].int }
    private var ym: String { let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = "yyyy-MM"; return f.string(from: month) }
    private var key: String { "\(uid)-\(ym)" }
    private var amount: Double? {
        let normalized = actual.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "，", with: ".").replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value >= 0, value <= 1_000_000_000 else { return nil }
        return value
    }
    var body: some View {
        Form {
            Section {
                HStack {
                    Button { move(-1) } label: { Image(systemName: "chevron.left").padding(8) }.buttonStyle(.borderless).accessibilityLabel("上个月")
                    Spacer(); Text(ym).font(.headline).monospacedDigit(); Spacer()
                    Button { move(1) } label: { Image(systemName: "chevron.right").padding(8) }.buttonStyle(.borderless).accessibilityLabel("下个月")
                }
                if loading { ProgressView("加载服务器应发…") }
                if loadedKey == key, let expected { line("服务器当前应发", cash(expected)) }
                else if !loading { Button("应发加载失败，重试") { Task { await load() } } }
            } header: { Text("核对月份") } footer: { Text("本月未结束时，应发可能继续变化；当前应发不是最终实发工资。") }
            if loadedKey == key && uid > 0 {
                Section("实际到账") {
                    TextField("实发金额（元）", text: $actual).keyboardType(.decimalPad)
                    TextField("差额原因或备注", text: $note, axis: .vertical).lineLimit(3...6)
                    if let amount, let baseline = entry?.expected ?? expected { line("实发－应发", cash(amount - baseline)) }
                    Button(entry == nil ? "保存本机核对" : "更新本机核对") { save() }.disabled(loading || amount == nil || (entry == nil && expected == nil))
                }
                if let entry {
                    Section {
                        line("应发快照", cash(entry.expected)); line("已保存实发", cash(entry.actual)); line("已保存差额", cash(entry.actual - entry.expected))
                        Text("保存于 " + entry.savedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        if let expected, abs(expected - entry.expected) >= 0.005 {
                            Button("将应发快照更新为服务器当前金额") { updateSnapshot(expected) }.disabled(loading)
                        }
                    } header: { Text("已保存核对") } footer: { Text("应发快照保留核对时的金额，不会随服务器设置变化自动改写。更新快照不会覆盖尚未保存的输入。") }
                }
            }
            if !notice.isEmpty { Section { Text(notice).foregroundStyle(.secondary) } }
            Section { Label("仅保存在当前设备，未上传服务器", systemImage: "iphone"); Text("按当前账号分开保存，不向其他账号显示。卸载 App 或更换设备后可能丢失；这不是云端工资条，也不修改服务器工资。") }.font(.caption).foregroundStyle(.secondary)
        }
        .navigationTitle("实发工资核对").navigationBarTitleDisplayMode(.inline)
        .task(id: key) { await load() }
        .refreshable { await load() }
    }
    @MainActor private func load() async {
        let requestedKey = key; let requestedUID = uid; let requestedMonth = ym
        actual = ""; note = ""; entry = nil; expected = nil; notice = ""; loadedKey = ""; loading = true
        guard requestedUID > 0, store.authenticated else { loading = false; return }
        do {
            let saved = try PayrollDisk.load(uid: requestedUID, month: requestedMonth)
            entry = saved; actual = saved.map { String(format: "%.2f", $0.actual) } ?? ""; note = saved?.note ?? ""
        } catch { notice = "本机核对读取失败：" + error.localizedDescription }
        loadedKey = requestedKey
        let result = await store.fetchMonth(requestedMonth)
        guard !Task.isCancelled, key == requestedKey, store.authenticated else { return }
        if let result, !result["month"]["net"].isNull { expected = result["month"]["net"].double }
        loading = false
    }
    private func save() {
        guard uid > 0, store.authenticated, loadedKey == key, let amount, let baseline = entry?.expected ?? expected else { return }
        persist(PayrollEntry(uid: uid, month: ym, expected: baseline, actual: amount, note: note, savedAt: Date()))
    }
    private func updateSnapshot(_ current: Double) {
        guard uid > 0, store.authenticated, loadedKey == key, let entry else { return }
        persist(PayrollEntry(uid: uid, month: ym, expected: current, actual: entry.actual, note: entry.note, savedAt: Date()))
    }
    private func persist(_ value: PayrollEntry) {
        do { try PayrollDisk.save(value); entry = value; notice = "已保存到当前设备" } catch { notice = "保存失败：" + error.localizedDescription }
    }
    private func move(_ amount: Int) {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        month = c.date(byAdding: .month, value: amount, to: month) ?? month
    }
    private func cash(_ value: Double) -> String { String(format: "¥%.2f", value) }
    private func line(_ title: String, _ text: String) -> some View { HStack { Text(title); Spacer(); Text(text).foregroundStyle(.secondary).monospacedDigit() } }
}
