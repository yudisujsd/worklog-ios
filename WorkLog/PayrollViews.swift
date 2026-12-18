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

struct PayrollReconciliationView: View {
    @EnvironmentObject private var store: WorkLogStore
    @State private var month = Date()
    @State private var expected: Int64?
    @State private var insurance = ""
    @State private var housing = ""
    @State private var deductions = PayrollDeductions.zero
    @State private var deductionReadFailed = false
    @State private var entryReadFailed = false
    @State private var loadID = UUID()
    @State private var actual = ""
    @State private var note = ""
    @State private var entry: PayrollEntry?
    @State private var loading = false
    @State private var loadedKey = ""
    @State private var notice = ""
    private var uid: Int { store.state["user"]["id"].int }
    private var ym: String { let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = "yyyy-MM"; return f.string(from: month) }
    private var key: String { "\(uid)-\(ym)" }
    private var amount: Int64? { PayrollMoney.parse(actual) }
    private var ready: Bool { loadedKey == key && uid > 0 && store.authenticated }
    private var deductionInput: PayrollDeductions? {
        guard let a = PayrollMoney.parse(insurance, emptyAsZero: true),
              let b = PayrollMoney.parse(housing, emptyAsZero: true) else { return nil }
        return PayrollDeductions(insuranceCents: a, housingCents: b)
    }
    private var baseline: Int64? { entry.flatMap { PayrollMoney.cents($0.expected) } ?? expected }
    private var changed: Bool { deductionInput != deductions }
    var body: some View {
        Form {
            Section {
                HStack {
                    Button { move(-1) } label: { Image(systemName: "chevron.left").padding(8) }.buttonStyle(.borderless).accessibilityLabel("上个月")
                    Spacer(); Text(ym).font(.headline).monospacedDigit(); Spacer()
                    Button { move(1) } label: { Image(systemName: "chevron.right").padding(8) }.buttonStyle(.borderless).accessibilityLabel("下个月")
                }
                if loading { ProgressView("加载服务器应发…") }
                if ready, let expected { line("服务器当前应发", cash(expected)) }
                else if ready && !loading { Button("应发加载失败，重试") { Task { await fetchExpected() } } }
            } header: { Text("核对月份") } footer: { Text("服务器应发已计入考勤扣款，未扣下方个人缴费。") }
            if ready {
                deductionSection
                Section("实际到账") {
                    TextField("实发金额（元）", text: $actual).keyboardType(.decimalPad)
                    TextField("差额原因或备注", text: $note, axis: .vertical).lineLimit(3...6)
                    if let amount, let baseline, !changed, !deductionReadFailed { line("实发－预计到账", cash(amount - (baseline - deductions.total))) }
                    Button(entry == nil ? "保存本机核对" : "更新本机核对") { save() }
                        .disabled(amount == nil || baseline == nil || changed || entryReadFailed || deductionReadFailed)
                    if changed { Text("请先保存本月扣款，再保存实发核对。").font(.footnote).foregroundStyle(.secondary) }
                }
                if let entry {
                    Section {
                        if let gross = PayrollMoney.cents(entry.expected), let received = PayrollMoney.cents(entry.actual) {
                            line("应发快照", cash(gross)); line("已保存实发", cash(received))
                            if let deductions = entry.deductions {
                                line("个人扣款快照", cash(deductions.total))
                                line("预计到账快照", cash(gross - deductions.total))
                                line("已保存差额", cash(received - (gross - deductions.total)))
                            } else { line("旧记录差额（未计个人缴费）", cash(received - gross)) }
                        }
                        Text("保存于 " + entry.savedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        if let expected, PayrollMoney.cents(entry.expected) != expected {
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
        .refreshable { await fetchExpected() }
    }
    private var deductionSection: some View {
        Section {
            LabeledContent("医社保") {
                TextField("0.00", text: $insurance).keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel("医社保个人扣款")
            }
            LabeledContent("住房公积金") {
                TextField("0.00", text: $housing).keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel("住房公积金个人扣款")
            }
            if let input = deductionInput, !deductionReadFailed {
                line("扣款合计", cash(input.total))
                if let expected { line(changed ? "预计到账（预览）" : "预计到账", cash(expected - input.total)) }
            } else if !deductionReadFailed { Text("请输入非负金额，最多两位小数。") }
            Button("保存本月扣款") { saveDeductions() }.disabled(deductionInput == nil || !changed)
        } header: { Text("个人扣款（元）") } footer: { Text("只填个人承担部分，空白按 0 元。不计算个税或其他扣款。") }
        .disabled(deductionReadFailed)
    }
    private func saveDeductions() {
        guard ready, !deductionReadFailed, let input = deductionInput else { return }
        do {
            try PayrollDisk.saveDeductions(input, uid: uid, month: ym)
            deductions = input; notice = "本月扣款已保存到当前设备"
        } catch { notice = "扣款保存失败：" + error.localizedDescription }
    }
    @MainActor private func load() async {
        let requestedKey = key; let requestedUID = uid; let requestedMonth = ym
        loadID = UUID(); loading = false; loadedKey = ""
        actual = ""; note = ""; entry = nil; expected = nil; notice = ""
        insurance = ""; housing = ""; deductions = .zero
        deductionReadFailed = false; entryReadFailed = false
        guard requestedUID > 0, store.authenticated else { return }
        do {
            let saved = try PayrollDisk.load(uid: requestedUID, month: requestedMonth)
            entry = saved; actual = saved.flatMap { PayrollMoney.cents($0.actual) }.map(PayrollMoney.decimal) ?? ""; note = saved?.note ?? ""
        } catch { entryReadFailed = true; notice = "本机核对读取失败，已保留原记录。" }
        do {
            if let saved = try PayrollDisk.loadDeductions(uid: requestedUID, month: requestedMonth) {
                deductions = saved
                insurance = PayrollMoney.decimal(saved.insuranceCents)
                housing = PayrollMoney.decimal(saved.housingCents)
            }
        } catch { deductionReadFailed = true; notice += (notice.isEmpty ? "" : "\n") + "本月扣款读取失败，已保留原记录。" }
        loadedKey = requestedKey
        await fetchExpected()
    }
    @MainActor private func fetchExpected() async {
        guard ready else { return }
        let id = UUID(), requestedKey = key, requestedMonth = ym
        loadID = id; loading = true
        defer { if loadID == id { loading = false } }
        let result = await store.fetchMonth(requestedMonth)
        guard !Task.isCancelled, loadID == id, key == requestedKey, ready else { return }
        if let result, !result["month"]["net"].isNull { expected = PayrollMoney.cents(result["month"]["net"].double) }
    }
    private func save() {
        guard ready, !entryReadFailed, !deductionReadFailed, !changed, let amount, let baseline else { return }
        persist(PayrollEntry(uid: uid, month: ym, expected: Double(baseline) / 100, actual: Double(amount) / 100,
                             note: note, savedAt: Date(), deductions: deductions))
    }
    private func updateSnapshot(_ current: Int64) {
        guard ready, let entry else { return }
        persist(PayrollEntry(uid: uid, month: ym, expected: Double(current) / 100, actual: entry.actual,
                             note: entry.note, savedAt: Date(), deductions: entry.deductions))
    }
    private func persist(_ value: PayrollEntry) {
        do { try PayrollDisk.save(value); entry = value; notice = "已保存到当前设备" } catch { notice = "保存失败：" + error.localizedDescription }
    }
    private func move(_ amount: Int) {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        month = c.date(byAdding: .month, value: amount, to: month) ?? month
    }
    private func cash(_ value: Int64) -> String { PayrollMoney.cash(value) }
    private func line(_ title: String, _ text: String) -> some View { HStack { Text(title); Spacer(); Text(text).foregroundStyle(.secondary).monospacedDigit() } }
}
