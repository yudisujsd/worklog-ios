import SwiftUI

struct WidgetRemoteSettingsView: View {
    @EnvironmentObject var store: WorkLogStore
    @State private var credential = WidgetCredentialStorage.read()
    var body: some View {
        Form {
            Section {
                Label(credential == nil ? "尚未开启" : "本设备已保存只读授权", systemImage: "arrow.triangle.2.circlepath")
                if let value = credential {
                    Text("授权到期：" + Date(timeIntervalSince1970: value.expires).formatted(date: .abbreviated, time: .shortened)).font(.caption)
                }
                Text("小组件向系统申请约20分钟更新一次；iOS可能延迟，不保证固定频率。网络失败时保留上次数据并显示同步时间。").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Text("开启后将可撤销的只读凭据保存在当前签名授权的共享组。该组可能被其他同样获授权的 App 访问，因此凭据仅能读取工作状态、今日工时及本月累计；不能读取工资、账号信息或修改打卡。").font(.footnote).foregroundStyle(.secondary)
                Button(credential == nil ? "开启自动刷新" : "续期 / 重建本设备授权") { configure(true) }
                if credential != nil { Button("关闭并撤销授权", role: .destructive) { configure(false) } }
                if store.widgetRemoteBusy { ProgressView() }
                if !store.widgetRemoteMessage.isEmpty { Text(store.widgetRemoteMessage).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("只读授权") }
            Section { Text("退出登录会尝试撤销本设备服务器授权并清除本机凭据；离线退出时远端凭据可能持续有效至到期。需要撤销时请联网重新登录后关闭此功能。").font(.caption).foregroundStyle(.secondary) }
        }
        .navigationTitle("小组件自动刷新")
        .disabled(store.widgetRemoteBusy)
    }
    private func configure(_ enabled: Bool) {
        Task { await store.configureWidgetRemote(enabled: enabled); credential = WidgetCredentialStorage.read() }
    }
}
