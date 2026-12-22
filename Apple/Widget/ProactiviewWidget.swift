import SwiftUI
import WidgetKit

private struct ProactiviewWidgetEntry: TimelineEntry {
    let date: Date
}

private struct ProactiviewWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProactiviewWidgetEntry { .init(date: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (ProactiviewWidgetEntry) -> Void) {
        completion(.init(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ProactiviewWidgetEntry>) -> Void) {
        completion(Timeline(entries: [.init(date: Date())], policy: .never))
    }
}

private struct ProactiviewWidgetView: View {
    @Environment(\.widgetFamily) private var family

    private var startURL: URL {
#if DEBUG
        URL(string: "proactiview-debug://start")!
#else
        URL(string: "proactiview://start")!
#endif
    }

    var body: some View {
        Link(destination: startURL) {
            if family == .accessoryCircular {
                Image(systemName: "waveform")
                    .font(.title2)
                    .accessibilityLabel(Text("START_CONVERSATION"))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text("START_CONVERSATION")
                        .font(.headline)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct ProactiviewStartWidget: Widget {
    let kind = "ProactiviewStartWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ProactiviewWidgetProvider()) { _ in
            ProactiviewWidgetView()
        }
        .configurationDisplayName("START_CONVERSATION")
        .description("WIDGET_DESCRIPTION")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

@main
struct ProactiviewWidgetBundle: WidgetBundle {
    var body: some Widget {
        ProactiviewStartWidget()
    }
}
