import SwiftUI
import WidgetKit

struct WorkLogEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}
struct WorkLogProvider: TimelineProvider {
    func placeholder(in context: Context) -> WorkLogEntry { WorkLogEntry(date: Date(), snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping (WorkLogEntry) -> Void) {
        completion(WorkLogEntry(date: Date(), snapshot: context.isPreview ? WidgetSnapshot(userName: "工时", running: true, startDate: nil, todaySeconds: 23400, monthHours: 71, sampledAt: Date(), stale: false) : WidgetSnapshotStorage.read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<WorkLogEntry>) -> Void) {
        // Refresh only rereads local snapshot and updates stale wording; no network,
        // no per-second extrapolation or claims of authoritative background timing.
        let now = Date()
        let entry = WorkLogEntry(date: now, snapshot: WidgetSnapshotStorage.read())
        completion(Timeline(entries: [entry], policy: .after(now.addingTimeInterval(15 * 60))))
    }
}
struct WorkLogWidgetView: View {
    let entry: WorkLogEntry
    @Environment(\.widgetFamily) private var family
    private func hours(_ seconds: Double) -> String { String(format: "%.1f h", seconds / 3600) }
    var body: some View {
        Group {
            if let s = entry.snapshot {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("工时", systemImage: "clock.fill").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                        Spacer(minLength: 2)
                        Text(s.running ? "计时中*" : "未在计时*").font(.system(size: 10)).foregroundStyle(s.running ? .green : .secondary)
                    }
                    if family == .systemMedium {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) { Text("今日有效工时").font(.caption).foregroundStyle(.secondary); Text(hours(s.todaySeconds)).font(.system(size: 28, weight: .bold, design: .rounded)).minimumScaleFactor(0.6) }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) { Text("本月累计").font(.caption).foregroundStyle(.secondary); Text(String(format: "%.1f h", s.monthHours)).font(.title3.bold()); Text(s.userName).font(.caption2).lineLimit(1) }
                        }
                    } else {
                        Text(hours(s.todaySeconds)).font(.system(size: 27, weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
                        Text("今日有效工时快照").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 3) { Text("同步"); Text(s.sampledAt, style: .date); Text(s.sampledAt, style: .time) }.font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                    Text(s.needsRefresh ? "数据可能已过期 · 打开同步" : "*截至同步时刻 · 点按打开").font(.system(size: 9)).foregroundStyle(s.needsRefresh ? .orange : .secondary).lineLimit(1).minimumScaleFactor(0.6)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("工时", systemImage: "clock.fill").font(.headline).foregroundStyle(.blue)
                    Text("打开 App 同步数据").font(.subheadline.weight(.semibold))
                    Text("如始终无数据，请检查主应用和小组件的 App Group 签名权限。").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(2)
        .modifier(WidgetBackground())
        // Default WidgetKit tap opens the containing app without a custom URL.
        // Avoid the URL launch path for compatibility with re-signed installations.
    }
}
private struct WidgetBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOSApplicationExtension 17.0, *) {
            content.containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        } else {
            content.padding(12).background(Color(uiColor: .systemBackground))
        }
    }
}
@main struct WorkLogWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshotStorage.widgetKind, provider: WorkLogProvider()) { entry in WorkLogWidgetView(entry: entry) }
            .configurationDisplayName("工时快照")
            .description("查看最近同步的今日工时与本月累计。数据由主应用同步，不代表实时后台结算。")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
