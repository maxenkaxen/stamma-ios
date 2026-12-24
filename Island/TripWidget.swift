import SwiftUI
import WidgetKit

struct TripEntry: TimelineEntry {
    let date: Date
    let trip: TripNow
}

/// Läser det appen har lagt undan. Inget nät behövs, så det stämmer även på planet.
struct TripProvider: TimelineProvider {
    func placeholder(in context: Context) -> TripEntry { TripEntry(date: Date(), trip: .demo) }

    func getSnapshot(in context: Context, completion: @escaping (TripEntry) -> Void) {
        completion(TripEntry(date: Date(), trip: context.isPreview ? .demo : Common.read(TripNow.self, TripNow.file) ?? TripNow()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TripEntry>) -> Void) {
        let trip = Common.read(TripNow.self, TripNow.file) ?? TripNow()
        let entries = trip.moments(from: Date()).map { TripEntry(date: $0, trip: trip) }
        completion(Timeline(entries: entries, policy: .after(Date().addingTimeInterval(12 * 3600))))
    }
}

struct TripWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "se.stamma.resan", provider: TripProvider()) { entry in TripWidgetView(entry: entry) }
            .configurationDisplayName("Resan")
            .description("Flyget före och i luften. På plats klockan hemma och vad dagen har kostat.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

private struct TripWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TripEntry

    private var phase: TripNow.Phase { entry.trip.phase(at: entry.date.timeIntervalSince1970 * 1000) }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: inline
            case .accessoryRectangular: lock
            case .systemMedium: TripFace(trip: entry.trip, date: entry.date, wide: true)
            default: TripFace(trip: entry.trip, date: entry.date)
            }
        }
        .containerBackground(Look.page, for: .widget)
        .widgetURL(URL(string: page))
    }

    private var page: String {
        switch phase {
        case .none: "stamma://trad/allt"
        case .before(let flight), .air(let flight): "stamma://flyg/" + flight.id
        case .there: "stamma://kassan"
        }
    }

    private static let home = TimeZone(identifier: TripNow.home) ?? .current

    @ViewBuilder private var inline: some View {
        switch phase {
        case .none: Label("Ingen resa på gång", systemImage: "airplane")
        case .before(let flight): Label("Lyfter " + Flight.clock(flight.lyfter, flight.fran), systemImage: "airplane.departure")
        case .air(let flight): Label(flight.till.ort + " " + Flight.clock(flight.landar, flight.till), systemImage: "airplane.arrival")
        case .there: Label { Text("Hemma \(Text(entry.date, style: .time))").environment(\.timeZone, Self.home) } icon: { Image(systemName: "house") }
        }
    }

    private var lock: some View {
        VStack(alignment: .leading, spacing: 1) {
            switch phase {
            case .none:
                Label("Resan", systemImage: "airplane").font(.headline).widgetAccentable()
                Text("Skicka biljetten till Duet").font(.subheadline)
            case .before(let flight):
                Label(flight.fran.kod + " till " + flight.till.kod, systemImage: "airplane.departure").font(.headline).widgetAccentable()
                Text("Lyfter om \(flight.takeoff, style: .relative)").font(.subheadline)
                ProgressLine(part: 0)
            case .air(let flight):
                Label(flight.till.ort, systemImage: "airplane.arrival").font(.headline).widgetAccentable()
                Text("om \(flight.landing, style: .relative)").font(.subheadline)
                ProgressLine(part: flight.progress(at: entry.date.timeIntervalSince1970 * 1000))
            case .there:
                Text("Hemma \(Text(entry.date, style: .time))").environment(\.timeZone, Self.home).font(.headline).monospacedDigit().widgetAccentable()
                Text(entry.trip.spent(on: entry.date).formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "sv_SE"))) + " kr i dag").font(.subheadline)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.locale, Locale(identifier: "sv_SE"))
        .privacySensitive()
    }
}

private struct ProgressLine: View {
    let part: Double

    var body: some View {
        GeometryReader { area in
            Capsule().fill(.white.opacity(0.28))
            Capsule().fill(.white).frame(width: max(5, area.size.width * part)).widgetAccentable()
        }
        .frame(height: 5)
        .padding(.top, 4)
    }
}
