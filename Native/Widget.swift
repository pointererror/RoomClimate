import WidgetKit
import SwiftUI

struct Entry: TimelineEntry {
    var date = Date()
    var data: Snapshot
}
struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(data:Snapshot()) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(data:Snapshot.readWidget()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date()
        let data = Snapshot.readWidget()
        let entries = data.timelineDates(from:now).map { Entry(date:$0,data:data) }
        completion(Timeline(entries:entries,policy:.after(now.addingTimeInterval(900))))
    }
}
struct WidgetFace: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry
    var body: some View {
        ClimateView(data:entry.data,small:family == .systemSmall,now:entry.date)
            .containerBackground(for:.widget) { backdrop }
    }
}
@main
struct RoomWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:widgetKind,provider:Provider()) { entry in WidgetFace(entry:entry) }
            .configurationDisplayName("室内环境")
            .description("米家温湿度计 3 Pro · 二氧化碳、温度和湿度")
            .supportedFamilies([.systemSmall,.systemMedium])
    }
}
