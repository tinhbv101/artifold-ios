import SwiftUI
import WidgetKit

struct PinsEntry: TimelineEntry {
    let date: Date
    let state: WidgetState
}

struct PinsProvider: TimelineProvider {
    func placeholder(in context: Context) -> PinsEntry {
        PinsEntry(date: .now, state: WidgetState(signedIn: true, pins: [WidgetPin(id: "p", title: "Quarterly plan", kind: "board")]))
    }

    func getSnapshot(in context: Context, completion: @escaping (PinsEntry) -> Void) {
        completion(PinsEntry(date: .now, state: SharedStore.shared.widget))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PinsEntry>) -> Void) {
        completion(Timeline(entries: [PinsEntry(date: .now, state: SharedStore.shared.widget)], policy: .never))
    }
}

struct PinsWidgetView: View {
    let entry: PinsEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pinned pages").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if !entry.state.signedIn {
                message("Sign in")
            } else if entry.state.pins.isEmpty {
                message("No pinned pages yet")
            } else {
                ForEach(entry.state.pins.prefix(widgetPinCount)) { pin in
                    Link(destination: pageLink(pin.id)) {
                        Label(pin.title, systemImage: kindSymbol(pin.kind))
                            .font(.subheadline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "artifold://open"))
        .containerBackground(.background, for: .widget)
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.headline).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@main
struct PinsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PinsWidget", provider: PinsProvider()) { PinsWidgetView(entry: $0) }
            .configurationDisplayName("Pinned pages")
            .description("Open up to 4 of your pinned pages.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}
