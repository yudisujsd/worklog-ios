import SwiftUI

struct WidgetRemoteSettingsView: View {
    @EnvironmentObject var store: WorkLogStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var credential = WidgetCredentialStorage.read()
    @State private var diagnostic = WidgetRemote.Diagnostic.read()
    @State private var confirmPay = false

    var body: some View {
        Form {
            Section("同步诊断") {
                LabeledContent("App 写入快照", value: dateText(store.widgetLocalWriteAt))
                LabeledContent("小组件独立联网成功", value: dateText(diagnostic?.lastSuccess))
                LabeledContent("小组件最近检查", value: dateText(diagnostic?.lastAttempt))
                Text(diagnostic?.status ?? "尚无独立刷新记录").foregroundStyle(.secondary)
                Button("重新读取诊断") { reload() }
            }
            Section("只读授权") {
                if let credential {
                    LabeledContent("授权到期", value: dateText(Date(timeIntervalSince1970: credential.expires)))
                    LabeledContent("桌面本班估算收入", value: credential.includePay == true ? "显示" : "隐藏")
                    Button("续期 / 重建本设备授权") { configure(true, pay: credential.includePay == true) }
                    if credential.includePay == true {
                        Button("关闭桌面收入显示") { configure(true, pay: false) }
                    } else {
                        Button("开启桌面收入显示") { confirmPay = true }
                    }
                } else {
                    Button("开启自动刷新（不显示收入）") { configure(true) }
                }
                Button("关闭并撤销本设备授权", role: .destructive) { configure(false) }
                if store.widgetRemoteBusy { ProgressView() }
                if !store.widgetRemoteMessage.isEmpty { Text(store.widgetRemoteMessage).font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Text("小组件向 iOS 申请约20分钟更新一次，实际时间由系统安排。本班收入仅为最近成功刷新时的估算，不是最终工资。网络失败时保留工时快照，不显示收入。")
                Text("只读凭据保存在签名共享组。同组 App 可能读取凭据；开启收入后，该凭据也能读取当前班次估算金额，但不能读取工资报表或修改打卡。退出登录会尝试撤销授权；离线退出时远端可能持续有效至到期。")
            }.font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("小组件自动刷新")
        .disabled(store.widgetRemoteBusy)
        .onAppear { reload() }
        .onChange(of: scenePhase) { if $0 == .active { reload() } }
        .confirmationDialog("在桌面显示本班估算收入？", isPresented: $confirmPay, titleVisibility: .visible) {
            Button("开启收入显示") { configure(true, pay: true) }
        } message: {
            Text("他人可能在桌面看到金额；其他获准访问同一签名共享组的 App 也可能用只读凭据获取这项金额。")
        }
    }

    private func dateText(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .standard) ?? "暂无"
    }
    private func reload() {
        credential = WidgetCredentialStorage.read()
        diagnostic = WidgetRemote.Diagnostic.read()
    }
    private func configure(_ enabled: Bool, pay: Bool = false) {
        Task { await store.configureWidgetRemote(enabled: enabled, includePay: pay); reload() }
    }
}
