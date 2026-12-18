import SwiftUI
import UIKit

private func h(_ v: Double) -> String { String(format: "%.1f h", v) }
private func yen(_ v: Double) -> String { String(format: "¥%.2f", v) }
private func ds(_ d: Date, _ format: String = "yyyy-MM-dd") -> String { let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = format; return f.string(from: d) }
private func row(_ title: String, _ value: String) -> some View { HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).monospacedDigit() }.font(.subheadline).padding(.vertical, 6) }

struct ShiftItemView: View {
    let shift: J
    var body: some View {
        HStack(spacing: 14) {
            VStack { Text(String(shift["date"].string.suffix(2))).font(.system(.title2, design: .rounded).weight(.bold)); Text(shift["week"].string).font(.caption2).foregroundStyle(.secondary) }.frame(width: 42)
            VStack(alignment: .leading, spacing: 6) { Text(shift["start"].string + " → " + (shift["open"].bool ? "计时中" : shift["end"].string)).font(.subheadline.weight(.medium)); Text(shift["note"].string.isEmpty ? shift["date"].string : shift["note"].string).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) { Text(h(shift["hours"].double)).font(.subheadline.weight(.bold)); Text(yen(shift["pay"].double)).font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 6).contentShape(Rectangle())
    }
}
struct RecordsView: View {
    @EnvironmentObject var store: WorkLogStore
    @State private var category = 0
    @State private var month = Date()
    @State private var search = ""
    @State private var filter = 0
    @State private var data = J()
    @State private var loading = false
    @State private var failed = false
    @State private var loadedDataKey = ""
    @State private var editor: EditorTarget?
    @State private var detail: ShiftDetailTarget?
    private var monthKey: String { ds(month, "yyyy-MM") }
    private var requestKey: String { "\(store.state["user"]["id"].int)-\(monthKey)" }
    private var records: [J] {
        guard loadedDataKey == requestKey else { return [] }
        return data[category == 0 ? "shifts" : "leaves"].array.filter { item in
            let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = term.isEmpty || (item["date"].string + " " + item["note"].string + " " + item["kind"].string).localizedCaseInsensitiveContains(term)
            let status = category != 0 || filter == 0 || (filter == 1 && item["manual"].bool) || (filter == 2 && item["open"].bool)
            return matches && status
        }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button { move(-1) } label: { Image(systemName: "chevron.left").padding(8) }.buttonStyle(.borderless).accessibilityLabel("上个月")
                        Spacer()
                        Text(monthKey).font(.headline).monospacedDigit()
                        Spacer()
                        Button { move(1) } label: { Image(systemName: "chevron.right").padding(8) }.buttonStyle(.borderless).accessibilityLabel("下个月")
                    }
                    Picker("记录类型", selection: $category) { Text("打卡").tag(0); Text("请假 / 调休").tag(1) }.pickerStyle(.segmented)
                    if category == 0 {
                        Picker("筛选", selection: $filter) { Text("全部").tag(0); Text("手动补卡").tag(1); Text("未结束").tag(2) }.pickerStyle(.segmented)
                    }
                }
                if loading { HStack { ProgressView(); Text("正在加载 \(monthKey)…").foregroundStyle(.secondary) } }
                else if failed { Button("加载失败，点击重试") { Task { await reload() } } }
                else {
                    Section("\(records.count) 条记录") {
                        if records.isEmpty { Label("没有符合条件的记录", systemImage: "magnifyingglass").foregroundStyle(.secondary) }
                        ForEach(Array(records.enumerated()), id: \.offset) { _, item in
                            if category == 0 {
                                Button { detail = ShiftDetailTarget(shift: item) } label: { ShiftItemView(shift: item) }.tint(.primary)
                            } else {
                                Button { editor = EditorTarget(kind: .leave, record: item) } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack { Text(item["kind"].string).fontWeight(.semibold); Spacer(); Text(h(item["hours"].double)) }
                                        Text(item["date"].string + "  " + item["note"].string).font(.caption).foregroundStyle(.secondary)
                                    }.padding(.vertical, 8)
                                }.tint(.primary)
                            }
                        }
                    }
                }
                Section { Color.clear.frame(height: 24).listRowBackground(Color.clear).listRowSeparator(.hidden) }
            }
            .listStyle(.insetGrouped).navigationTitle("记录")
            .searchable(text: $search, prompt: "搜索日期、备注或类型")
            .toolbar {
                Menu {
                    Button { editor = EditorTarget(kind: .shift, initialDate: monthKey + "-01") } label: { Label("补打卡", systemImage: "clock.badge.checkmark") }
                    Button { editor = EditorTarget(kind: .leave, initialDate: monthKey + "-01") } label: { Label("记请假 / 调休", systemImage: "leaf") }
                } label: { Image(systemName: "plus.circle.fill") }
            }
            .task(id: requestKey + (store.offline ? "-offline" : "-online")) { await reload() }
            .refreshable { await reload() }
            .sheet(item: $editor, onDismiss: { Task { await reload() } }) { RecordEditor(target: $0) }
            .sheet(item: $detail, onDismiss: { Task { await reload() } }) { ShiftSalaryDetailView(initialShift: $0.shift) }
        }
    }
    @MainActor private func reload() async {
        let requested = monthKey
        let identity = requestKey
        loading = true; failed = false; data = J(); loadedDataKey = ""
        let result = await store.fetchMonth(requested)
        guard !Task.isCancelled, requestKey == identity else { return }
        data = result ?? J(); loadedDataKey = identity; failed = result == nil; loading = false
    }
    private func move(_ amount: Int) {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        month = calendar.date(byAdding: .month, value: amount, to: month) ?? month
    }
}
struct EditorTarget: Identifiable {
    enum Kind { case shift, leave }
    let id = UUID()
    let kind: Kind
    var record = J([:])
    var initialDate: String = ""
}
struct RecordEditor: View {
    @EnvironmentObject var store: WorkLogStore
    @Environment(\.dismiss) var dismiss
    let target: EditorTarget
    @State private var date = Date()
    @State private var start = "08:00"
    @State private var end = "17:00"
    @State private var rest = "60"
    @State private var note = ""
    @State private var leaveKind = "请假"
    @State private var leaveHours = "8"
    @State private var open = false
    @State private var confirmDelete = false
    var body: some View {
        NavigationStack {
            Form {
                Section("日期") { DatePicker("日期", selection: $date, displayedComponents: .date).environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!) }
                if target.kind == .shift {
                    Section { TextField("上班 HH:mm", text: $start).keyboardType(.numbersAndPunctuation); Toggle("尚未下班", isOn: $open); if !open { TextField("下班 HH:mm", text: $end).keyboardType(.numbersAndPunctuation) }; TextField("原休息分钟", text: $rest).keyboardType(.numberPad) } header: { Text("班次") } footer: { Text("晚于18:00下班（含跨夜）自动另扣晚餐30分钟，不要重复填写。") }
                } else {
                    Section("请假信息") { Picker("类型", selection: $leaveKind) { ForEach(["请假", "调休", "缺勤"], id: \.self) { Text($0) } }; TextField("小时", text: $leaveHours).keyboardType(.decimalPad) }
                }
                Section("备注") { TextField("可选备注", text: $note, axis: .vertical).lineLimit(3...5) }
                if target.record["id"].int > 0 { Section { Button("删除记录", role: .destructive) { confirmDelete = true } } }
            }.navigationTitle(target.kind == .shift ? "编辑班次" : "请假 / 调休").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { await save() } }.disabled(store.busy) } }
                .confirmationDialog("确认删除这条记录？", isPresented: $confirmDelete, titleVisibility: .visible) { Button("删除", role: .destructive) { Task { if await store.mutate(target.kind == .shift ? "/api/shift/delete" : "/api/leave/delete", body: ["id":target.record["id"].int]) { dismiss() } } } }
        }.presentationDetents([.large]).presentationDragIndicator(.visible).onAppear { populate() }
    }
    private func populate() {
        let r = target.record
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = "yyyy-MM-dd"
        date = f.date(from: r["date"].string.isEmpty ? target.initialDate : r["date"].string) ?? Date()
        if r["id"].int > 0 { start = r["start"].string; end = r["end"].string; rest = String(r["brk"].int); note = r["note"].string; open = r["open"].bool; leaveKind = r["kind"].string; leaveHours = String(r["hours"].double) }
    }
    private func save() async {
        var body: [String: Any] = ["date":ds(date), "note":note]
        if target.record["id"].int > 0 { body["id"] = target.record["id"].int }
        if target.kind == .shift {
            let valid: (String) -> Bool = { $0.range(of: "^([01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) != nil }
            guard valid(start), open || valid(end), let minutes = Int(rest), (0...600).contains(minutes) else { store.error = "请输入正确的HH:mm时间和0～600分钟的休息时间"; return }
            body["start"] = start; body["end"] = open ? "" : end; body["brk"] = minutes
        } else { guard let value = Double(leaveHours), value > 0 else { store.error = "请填写有效的请假小时数"; return }; body["kind"] = leaveKind; body["hours"] = value }
        if await store.mutate(target.kind == .shift ? "/api/shift" : "/api/leave", body: body) { dismiss() }
    }
}
struct CalendarScreen: View {
    @EnvironmentObject var store: WorkLogStore
    @State private var month = Date()
    @State private var selected = ds(Date())
    @State private var editor: EditorTarget?
    private var monthKey: String { ds(month, "yyyy-MM") }
    private var days: [String] {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!; c.firstWeekday = 2
        let components = c.dateComponents([.year,.month], from: month)
        guard let first = c.date(from: components), let range = c.range(of: .day, in: .month, for: first) else { return [] }
        let offset = (c.component(.weekday, from: first) + 5) % 7
        return Array(repeating: "", count: offset) + range.map { String(format: "%@-%02d", monthKey, $0) }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    HStack { Button { move(-1) } label: { Image(systemName: "chevron.left").padding(12) }; Spacer(); Text(monthKey).font(.title3.bold()).monospacedDigit(); Spacer(); Button { move(1) } label: { Image(systemName: "chevron.right").padding(12) } }
                    GlassCard {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 12) {
                            ForEach(["一","二","三","四","五","六","日"], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                                Button { guard !day.isEmpty else { return }; UISelectionFeedbackGenerator().selectionChanged(); withAnimation(.spring(response: 0.3)) { selected = day } } label: {
                                    VStack(spacing: 6) { Text(day.isEmpty ? " " : String(Int(day.suffix(2)) ?? 0)).font(.subheadline.weight(day == selected ? .bold : .regular)); let shifts = store.monthData["shifts"].array.filter { $0["date"].string == day }; Text(shifts.contains(where: { $0["open"].bool }) ? "计时" : shifts.isEmpty ? " " : String(format: "%.1f", shifts.reduce(0) { $0 + $1["hours"].double })).font(.system(size: 9)).foregroundStyle(day == selected ? Color.white.opacity(0.9) : .green) }.frame(maxWidth: .infinity).frame(height: 48).background(day == selected ? accentColor : .clear, in: RoundedRectangle(cornerRadius: 14)).foregroundStyle(day == selected ? .white : .primary)
                                }.buttonStyle(PressStyle()).disabled(day.isEmpty)
                            }
                        }
                    }.id(monthKey).transition(.opacity)
                    HStack { Text(selected).font(.headline); Spacer(); Button { editor = EditorTarget(kind: .shift, initialDate: selected) } label: { Label("补打卡", systemImage: "plus") }.font(.subheadline) }
                    GlassCard { VStack(spacing: 12) { let shifts = store.monthData["shifts"].array.filter { $0["date"].string == selected }; if shifts.isEmpty { Label("这一天没有打卡记录", systemImage: "sun.max").foregroundStyle(.secondary).padding(.vertical, 12) }; ForEach(Array(shifts.enumerated()), id: \.offset) { _, s in Button { editor = EditorTarget(kind: .shift, record: s) } label: { ShiftItemView(shift: s) }.tint(.primary) } } }
                    Text("本月汇总").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    GlassCard {
                        let m = store.monthData["month"]
                        VStack(spacing: 8) { row("工时 / 出勤", h(m["hours"].double) + " · \(m["days"].int) 天"); Divider(); row("加班 / 加班费", h(m["ot"].double) + " · " + yen(m["ot_pay"].double)); row("工作日加班", h(m["ot_workday"].double)); row("周末加班", h(m["ot_weekend"].double)); row("节假日加班", h(m["ot_holiday"].double)); Divider(); row("请假扣款", yen(m["deduct"].double)); row("应发合计", yen(m["net"].double)); if m["proj"].double > 0 { row("月末预计", yen(m["proj"].double)) } }
                    }
                }.padding(20).padding(.bottom, 24).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }.navigationTitle("日历").task(id: monthKey) { await store.loadMonth(monthKey) }.refreshable { await store.loadMonth(monthKey) }.sheet(item: $editor, onDismiss: { Task { await store.loadMonth(monthKey) } }) { RecordEditor(target: $0) }
        }
    }
    private var accentColor: Color { .blue }
    private func move(_ n: Int) { UISelectionFeedbackGenerator().selectionChanged(); withAnimation(.easeInOut(duration: 0.25)) { month = Calendar.current.date(byAdding: .month, value: n, to: month) ?? month; selected = ds(month, "yyyy-MM") + "-01" } }
}
struct ProfileView: View {
    @EnvironmentObject var store: WorkLogStore
    @AppStorage("nativeAppearance") private var appearance = "auto"
    @State private var confirmLogout = false
    @State private var exportFile: ShareFile?
    @State private var settings = false
    var body: some View {
        NavigationStack {
            List {
                Section { HStack(spacing: 16) { Image(systemName: "person.crop.circle.fill").font(.system(size: 52)).foregroundStyle(.blue.gradient); VStack(alignment: .leading, spacing: 6) { Text(store.state["user"]["name"].string).font(.title3.bold()); Text("每一份付出，都有记录").font(.caption).foregroundStyle(.secondary) } }.padding(.vertical, 14) }
                Section("个性化") { Picker("外观", selection: $appearance) { Text("跟随系统").tag("auto"); Text("浅色").tag("light"); Text("深色").tag("dark") }; Button { settings = true } label: { Label("薪资与考勤设置", systemImage: "slider.horizontal.3") } }
                Section("工具") {
                    NavigationLink { PayrollReconciliationView() } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("实发工资核对")
                                Text("医社保、公积金扣款").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "banknote") }
                    }
                    NavigationLink { WidgetRemoteSettingsView() } label: { Label("小组件自动刷新", systemImage: "arrow.triangle.2.circlepath") }
                    NavigationLink { RemindersSettingsView() } label: { Label("打卡提醒", systemImage: "bell.badge") }
                }
                Section("数据") { Button { Task { if let url = await store.export(ds(Date(), "yyyy-MM")) { exportFile = ShareFile(url: url) } } } label: { Label("导出本月报表", systemImage: "square.and.arrow.up") }; Button { Task { await store.refresh() } } label: { Label("刷新数据", systemImage: "arrow.clockwise") } }
                Section { Label("晚于18:00另扣晚餐30分钟", systemImage: "fork.knife"); Label("工时按半小时向下取整", systemImage: "clock"); Label("服务器负责最终结算", systemImage: "checkmark.shield") }.font(.caption).foregroundStyle(.secondary)
                Section { Button("退出登录", role: .destructive) { confirmLogout = true } }
                Section { Text("工时 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · 原生版").frame(maxWidth: .infinity).font(.caption).foregroundStyle(.secondary) }.listRowBackground(Color.clear)
                Section { Color.clear.frame(height: 24).listRowBackground(Color.clear).listRowSeparator(.hidden) }
            }.listStyle(.insetGrouped).navigationTitle("我的").confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) { Button("退出登录", role: .destructive) { Task { await store.logout() } } }.sheet(isPresented: $settings) { SettingsEditor() }.sheet(item: $exportFile) { ActivitySheet(url: $0.url) }
        }
    }
}
struct ShareFile: Identifiable { let id = UUID(); let url: URL }
struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
struct SettingsEditor: View {
    @EnvironmentObject var store: WorkLogStore
    @Environment(\.dismiss) var dismiss
    @State private var values: [String:String] = [:]
    private let groups: [(String,[(String,String)])] = [("薪资",[("base_salary","月薪"),("ot_base","加班基数"),("work_days","月计薪天数"),("daily_hours","每日标准小时"),("ot_wd","工作日倍率"),("ot_we","周末倍率"),("ot_hol","节假日倍率")]),("考勤",[("target_hours","月目标小时"),("brk_default","默认原休息分钟"),("work_start","上班 HH:mm"),("work_end","下班 HH:mm"),("att_grace","宽限分钟")])]
    var body: some View {
        NavigationStack { Form { ForEach(groups.indices, id: \.self) { i in Section(groups[i].0) { ForEach(groups[i].1, id: \.0) { key,title in HStack { Text(title); TextField(title, text: Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation) } } } } }.navigationTitle("薪资与考勤").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { if await store.mutate("/api/settings", body: values.mapValues { $0 as Any }) { dismiss() } } }.disabled(store.busy) } }.onAppear { for group in groups { for (key,_) in group.1 { values[key] = store.state["settings"][key].string } } } }.presentationDragIndicator(.visible)
    }
}
