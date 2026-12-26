import SwiftUI
import WidgetKit

@main
struct RevAMPedWidgets: WidgetBundle {
    var body: some Widget { OfflineLibraryWidget() }
}

private struct LibraryEntry: TimelineEntry {
    let date: Date
}

private struct LibraryProvider: TimelineProvider {
    func placeholder(in context: Context) -> LibraryEntry { LibraryEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (LibraryEntry) -> Void) {
        completion(LibraryEntry(date: .now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LibraryEntry>) -> Void) {
        // This launch widget intentionally contains no account data or purported live state.
        completion(Timeline(entries: [LibraryEntry(date: .now)], policy: .never))
    }
}

struct OfflineLibraryWidget: Widget {
    let kind = "com.revamped.offline-library"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LibraryProvider()) { _ in
            OfflineLibraryWidgetView()
        }
        .configurationDisplayName("Offline Library")
        .description("Open your downloaded music in RevAMPed.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

private struct OfflineLibraryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    private let downloadsURL = URL(string: "revamped://downloads")!

    var body: some View {
        Group {
            if family == .accessoryRectangular {
                Label {
                    VStack(alignment: .leading) {
                        Text("RevAMPed").font(.headline)
                        Text("Open offline library").font(.caption)
                    }
                } icon: {
                    Image(systemName: "arrow.down.circle.fill")
                }
            } else {
                LibraryLaunchContent(showsListenLink: family == .systemMedium)
            }
        }
        .widgetURL(downloadsURL)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

private struct LibraryLaunchContent: View {
    let showsListenLink: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("RevAMPed", systemImage: "waveform")
                .font(.caption.weight(.semibold))
            Spacer(minLength: 0)
            Image(systemName: "arrow.down.circle.fill")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text("Offline Library")
                .font(.headline)
                .lineLimit(2)
            Text("Open your saved music")
                .font(.caption)
            if showsListenLink {
                Link(destination: URL(string: "revamped://listen")!) {
                    Label("Open Listen", systemImage: "play.circle.fill")
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(.white)
    }
}
