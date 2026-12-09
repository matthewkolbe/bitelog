import SwiftUI
import WidgetKit

/// A watch-face slot for Bite Log. It never changes, so its timeline is one
/// entry; a tap opens the watch app already recording.
@main
struct BiteLogComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BiteLogRecord", provider: Provider()) { _ in
            ComplicationView()
                .widgetURL(WatchLink.recordURL)
                .containerBackground(for: .widget) {}
        }
        .configurationDisplayName("Bite Log")
        .description("Say what you ate.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct Provider: TimelineProvider {
    struct Entry: TimelineEntry {
        let date: Date
    }

    func placeholder(in context: Context) -> Entry { Entry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

/// The glyph is accentable: on a tinted face (Modular in a color) it takes the
/// face's color like other apps' complications, instead of staying white.
struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCorner:
            Image(systemName: "fork.knife")
                .font(.title2)
                .widgetAccentable()
                .widgetLabel("Log food")
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "fork.knife").font(.title2).widgetAccentable()
                VStack(alignment: .leading) {
                    Text("Bite Log").font(.headline).widgetAccentable()
                    Text("Log food")
                }
                Spacer(minLength: 0)
            }
        case .accessoryInline:
            Label("Log food", systemImage: "fork.knife")
        default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "fork.knife").font(.title3).widgetAccentable()
            }
        }
    }
}
