import SwiftUI
import UIKit
import Combine

private let accent = Color.blue
private func hours(_ n: Double) -> String { String(format: n.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f 小时" : "%.1f 小时", n) }
private func money(_ n: Double) -> String { String(format: "¥%.2f", n) }
private func feedback(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) { UIImpactFeedbackGenerator(style: style).impactOccurred() }
private func monthString(_ date: Date) -> String { let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = "yyyy-MM"; return f.string(from: date) }
private func dateString(_ date: Date) -> String { let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date) }

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28).stroke(.primary.opacity(0.05), lineWidth: 1))
    }
}
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.65), value: configuration.isPressed)
    }
}
struct WorkLogRootView: View {
    @StateObject private var store = WorkLogStore()
    @AppStorage("nativeAppearance") private var appearance = "auto"
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.blue.opacity(0.12), Color(uiColor: .systemGroupedBackground), Color.purple.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            if store.restoringSession || store.startupFailed {
                VStack(spacing: 20) {
                    Image(systemName: "clock.fill").font(.system(size: 48)).foregroundStyle(.blue.gradient)
                    Text("工时").font(.largeTitle.bold())
                    if store.startupFailed {
                        Text("暂时无法连接服务器").foregroundStyle(.secondary)
                        Button("重新连接") { Task { await store.bootstrap() } }.buttonStyle(.borderedProminent)
                    } else {
                        ProgressView().controlSize(.regular)
                        Text("正在恢复会话").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.authenticated {
                VStack(spacing: 0) {
                    ZStack {
                        TodayView().opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0).accessibilityHidden(tab != 0)
                        RecordsView().opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1).accessibilityHidden(tab != 1)
                        CalendarScreen().opacity(tab == 2 ? 1 : 0).allowsHitTesting(tab == 2).accessibilityHidden(tab != 2)
                        ProfileView().opacity(tab == 3 ? 1 : 0).allowsHitTesting(tab == 3).accessibilityHidden(tab != 3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    // The dock is a layout sibling, never an overlay on scroll content.
                    FloatingGlassNavigation(selection: $tab)
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                        .padding(.bottom, 6)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else { LoginScreen().transition(.opacity) }
            if !store.toast.isEmpty {
                VStack { Label(store.toast, systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 20).padding(.vertical, 12).background(.ultraThinMaterial, in: Capsule()).shadow(radius: 12); Spacer() }.padding(.top, 8).allowsHitTesting(false).transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .environmentObject(store)
        .preferredColorScheme(appearance == "auto" ? nil : appearance == "dark" ? .dark : .light)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: store.authenticated)
        .animation(.spring(response: 0.35), value: store.toast)
        .task(id: store.toast) {
            let current = store.toast
            guard !current.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled && store.toast == current { store.toast = "" }
        }
        .onChange(of: tab) { _ in feedback(.soft) }
        .onChange(of: scenePhase) { phase in if phase == .active && store.authenticated { Task { await store.refresh() } } }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("WorkLogOpenToday"))) { _ in tab = 0 }
        .onOpenURL { url in if url.scheme == "worklog" && url.host == "today" { tab = 0 } }
        .task { await store.bootstrap(); await ReminderManager.shared.reconcile(state: store.state) }
        .alert("操作提示", isPresented: Binding(get: { !store.error.isEmpty }, set: { if !$0 { store.error = "" } })) { Button("好") { store.error = "" } } message: { Text(store.error) }
    }
}
struct LoginScreen: View {
    @EnvironmentObject var store: WorkLogStore
    @State private var user = ""
    @State private var password = ""
    @State private var remember = true
    @State private var appeared = false
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image(systemName: "clock.fill").font(.system(size: 48)).foregroundStyle(.white).frame(width: 100, height: 100).background(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 30)).shadow(color: .blue.opacity(0.25), radius: 20, y: 12)
                VStack(spacing: 10) { Text("工时").font(.system(size: 38, weight: .bold, design: .rounded)); Text("每一份付出，都值得被记录").foregroundStyle(.secondary) }
                GlassCard {
                    VStack(spacing: 18) {
                        TextField("账号", text: $user).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                        SecureField("密码", text: $password).textContentType(.password).padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                        Toggle("保持登录", isOn: $remember).font(.subheadline)
                        Button { feedback(); Task { await store.login(user: user, password: password, remember: remember) } } label: { HStack { Spacer(); if store.busy { ProgressView().tint(.white) } else { Text("开启今天").fontWeight(.semibold); Image(systemName: "arrow.right") }; Spacer() }.padding(16).background(accent, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(.white) }.buttonStyle(PressStyle()).disabled(store.busy || user.isEmpty || password.isEmpty)
                    }
                }
                Text("安全连接 · 工时服务器").font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth: 460).frame(maxWidth: .infinity).padding(.top, 70).offset(y: appeared ? 0 : 24).opacity(appeared ? 1 : 0)
        }.onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.8)) { appeared = true } }
    }
}
struct Metric: View {
    let title: String
    let value: String
    let icon: String
    let color: Color
    var body: some View { VStack(alignment: .leading, spacing: 10) { Image(systemName: icon).foregroundStyle(color); Text(value).font(.system(.title3, design: .rounded).weight(.bold)).minimumScaleFactor(0.7).lineLimit(1); Text(title).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 20)) }
}
struct TodayView: View {
    @EnvironmentObject var store: WorkLogStore
    @State private var confirmOut = false
    @State private var confirmedShiftState = J()
    @State private var pulse = false
    private let ticker = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(store.state["today"].string + " · " + store.state["week"].string).font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if store.loading { ProgressView().controlSize(.small) }
                        Image(systemName: store.offline ? "wifi.slash" : "checkmark.icloud")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.loading ? "正在同步 · 暂显示上次数据" : store.offline ? "离线缓存 · 只读" : "数据已同步").font(.caption.weight(.semibold))
                            Text(store.widgetSyncStatus).font(.caption2)
                            if let date = store.lastSync { Text("最近同步 " + date.formatted(date: .abbreviated, time: .standard)).font(.caption2) }
                        }
                        Spacer()
                        Button("刷新") { Task { await store.refresh() } }.font(.caption).disabled(store.loading || store.punching)
                    }.foregroundStyle(.secondary)
                    if store.state["shifts"].array.contains(where: { $0["open"].bool && $0["date"].string < store.state["today"].string }) {
                        Label("上一班尚未结束，请核对记录；跨夜工作可继续计时。", systemImage: "exclamationmark.clock").font(.caption).foregroundStyle(.orange)
                    }
                    GlassCard {
                        VStack(spacing: 22) {
                            HStack { Label(store.state["running"].bool ? "正在工作" : "准备开始", systemImage: store.state["running"].bool ? "circle.fill" : "sun.max.fill").font(.caption.weight(.semibold)).foregroundStyle(store.state["running"].bool ? .green : .blue); Spacer(); Text(store.state["user"]["name"].string).font(.subheadline).foregroundStyle(.secondary) }
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let value = runningValues(context.date)
                                VStack(spacing: 10) {
                                    ZStack {
                                        Circle().stroke(accent.opacity(0.08), lineWidth: 10)
                                        Circle().trim(from: 0, to: min(1, value.seconds / 28800)).stroke(AngularGradient(colors: [.cyan, .blue, .purple], center: .center), style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90)).animation(.easeInOut(duration: 0.8), value: value.seconds)
                                        VStack(spacing: 8) { Text(store.state["running"].bool ? timeText(value.seconds) : "未在计时").font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1); Text(store.state["running"].bool ? "有效工时" : "今天也要从容开始").font(.caption).foregroundStyle(.secondary) }.padding(18)
                                    }.frame(width: 220, height: 220)
                                    Text("今日折合收入 " + money(value.pay)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                }
                            }
                            Button {
                                feedback(.medium)
                                let displayed = store.state
                                if displayed["running"].bool {
                                    confirmedShiftState = displayed
                                    confirmOut = true
                                } else {
                                    Task { await store.punch(.in, from: displayed) }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    if store.punching {
                                        ProgressView().tint(.white)
                                        Text("正在提交或核对打卡…").fontWeight(.semibold)
                                    } else {
                                        Image(systemName: store.state["running"].bool ? "stop.fill" : "play.fill")
                                        Text(store.state["running"].bool ? "下班打卡" : "上班打卡").fontWeight(.semibold)
                                    }
                                }.frame(maxWidth: .infinity).padding(18).background(store.state["running"].bool ? Color.indigo : accent, in: Capsule()).foregroundStyle(.white)
                            }.buttonStyle(PressStyle()).disabled(store.punchDisabled).opacity(store.punchDisabled && !store.punching ? 0.55 : 1)
                            if !store.punchReviewMessage.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label(store.punchReviewMessage, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.orange)
                                    if store.canAcknowledgePunchReview {
                                        Button("已核对记录，解除打卡锁定") { store.acknowledgePunchReview() }
                                            .font(.footnote).disabled(store.busy || store.loading || store.offline)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text("晚于18:00另扣晚餐30分钟 · 半小时取整结算").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    HStack { Text("本月概览").font(.headline); Spacer(); Text(store.state["month"]["ym"].string).font(.caption).foregroundStyle(.secondary) }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        Metric(title: "累计工时", value: hours(store.state["month"]["hours"].double), icon: "clock", color: .blue)
                        Metric(title: "出勤天数", value: "\(store.state["month"]["days"].int) 天", icon: "sun.max", color: .orange)
                        Metric(title: "加班工时", value: hours(store.state["month"]["ot"].double), icon: "moon.stars", color: .purple)
                        Metric(title: "加班收入", value: money(store.state["month"]["ot_pay"].double), icon: "banknote", color: .green)
                    }
                    GlassCard { VStack(alignment: .leading, spacing: 12) { HStack { Text("本月目标"); Spacer(); Text(hours(store.state["month"]["target"].double)).foregroundStyle(.secondary) }; ProgressView(value: min(1, store.state["month"]["hours"].double / max(1, store.state["month"]["target"].double))).tint(.blue); HStack { Text("应发合计").foregroundStyle(.secondary); Spacer(); Text(money(store.state["month"]["net"].double)).fontWeight(.semibold) } }.font(.subheadline) }
                    Button { feedback(.soft); withAnimation(.spring(response: 0.25)) { pulse = true }; Task { _ = await store.mutate("/api/moyu", body: [:]); pulse = false } } label: { Label("休息一下 · 今日 \(store.state["moyu"]["today"].int) 次", systemImage: "cup.and.saucer.fill").frame(maxWidth: .infinity).padding(16).background(.regularMaterial, in: Capsule()).scaleEffect(pulse ? 1.06 : 1) }.buttonStyle(PressStyle()).disabled(store.busy)
                }.padding(20).padding(.bottom, 24).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }.navigationTitle("今日").background(Color(uiColor: .systemGroupedBackground).opacity(0.4)).refreshable { await store.refresh() }
                .toolbar { Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }.disabled(store.punching) }
                .confirmationDialog("确认下班打卡？", isPresented: $confirmOut, titleVisibility: .visible) {
                    Button("确认下班") {
                        let displayed = confirmedShiftState
                        Task { await store.punch(.out, from: displayed) }
                    }.disabled(store.punchDisabled)
                } message: { Text("将按服务器规则结算工时、休息时间和收入。") }
        }.onReceive(ticker) { _ in Task { await store.refresh() } }
    }
    private func timeText(_ n: Double) -> String { let s = max(0, Int(n)); return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
    private func runningValues(_ date: Date) -> (seconds: Double, pay: Double) {
        let e = store.state["earn"]
        guard store.state["running"].bool else { return (0, e["today_closed"].double) }
        // Server sample timestamp avoids using the phone timezone for the 18:00 rule.
        let elapsed = store.offline ? 0 : max(0, date.timeIntervalSince(store.sampledAt))
        let raw = e["secs"].double + elapsed
        let dinner = e["start_min"].double + floor(raw / 60) > e["dinner_after_min"].double ? e["dinner_break_min"].double : 0
        let net = max(0, raw - (e["brk"].double + dinner) * 60)
        let h = net / 3600
        let kind = e["kind"].string
        let pay: Double
        if kind == "workday" { pay = min(h, e["daily_hours"].double) * e["rate"].double + max(0, h - e["daily_hours"].double) * e["ot_rate"].double * e["ot_wd"].double }
        else { pay = h * e["ot_rate"].double * e[kind == "holiday" ? "ot_hol" : "ot_we"].double }
        return (net, e["today_closed"].double + pay)
    }
}
