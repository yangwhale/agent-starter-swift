import SwiftUI
import WidgetKit

/// 表盘上的 CloseCrab 组件：小圆圈、角落、长条、一行字四种，点一下就打开手表上的 CloseCrab
/// （Chris 2026-12-10：「在表盘上直接一点就可以把它启动了」）。
///
/// 只做「启动入口」，不显示状态 —— 状态要靠手机推时间线，表盘组件刷新有配额，
/// 而按住说话这件事本来就要进 App 才能做。点组件 watchOS 会直接拉起所属的 App，不用 widgetURL。
@main
struct CloseCrabWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        CloseCrabLauncherWidget()
    }
}

struct CloseCrabLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CloseCrabLauncher", provider: CCLauncherProvider()) { _ in
            CCLauncherView()
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("CloseCrab")
        .description("点一下打开 CloseCrab，按住说话")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct CCLauncherEntry: TimelineEntry {
    let date: Date
}

/// 内容不变，一条记录、永不刷新。
struct CCLauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> CCLauncherEntry { CCLauncherEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (CCLauncherEntry) -> Void) {
        completion(CCLauncherEntry(date: .now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CCLauncherEntry>) -> Void) {
        completion(Timeline(entries: [CCLauncherEntry(date: .now)], policy: .never))
    }
}

struct CCLauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryRectangular:
            HStack(spacing: 6) {
                Text(verbatim: "🦀").font(.system(size: 28))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "CloseCrab").font(.headline).widgetAccentable()
                    Text(verbatim: "点一下，按住说话").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        case .accessoryInline:
            Text(verbatim: "🦀 CloseCrab")
        case .accessoryCorner:
            Text(verbatim: "🦀")
                .font(.system(size: 22))
                .widgetLabel { Text(verbatim: "CloseCrab") }
        default:
            ZStack {
                AccessoryWidgetBackground()
                Text(verbatim: "🦀").font(.system(size: 24))
            }
        }
    }
}
