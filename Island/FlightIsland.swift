import ActivityKit
import SwiftUI
import WidgetKit

/// Flygningen på låsskärmen och i ön. Allt som rör sig är tidräknare, så att det går även i flygläge när appen är stängd.
struct FlightIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightActivity.self) { context in
            FlightCard(state: context.state, stage: context.state.shown(stale: context.isStale))
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .widgetURL(context.attributes.link)
                .activityBackgroundTint(Ink.page)
                .activitySystemActionForegroundColor(Ink.dark)
        } dynamicIsland: { context in
            let flight = context.state.flight
            let stage = context.state.shown(stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PortTime(port: flight.fran, at: flight.lyfter, edge: .leading, soft: .white.opacity(0.65)).padding(.leading, 8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PortTime(port: flight.till, at: flight.landar, edge: .trailing, soft: .white.opacity(0.65)).padding(.trailing, 8)
                }
                DynamicIslandExpandedRegion(.center) {
                    MiniFigure(since: Self.since(flight, stage), working: stage == .air).frame(width: 46, height: 46)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 9) {
                        FlightBar(flight: flight, stage: stage, rest: .white.opacity(0.22))
                        FlightWords(flight: flight, stage: stage, next: context.state.next, soft: .white.opacity(0.65))
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                MiniFigure(since: Self.since(flight, stage), working: stage == .air).frame(width: 31, height: 31)
            } compactTrailing: {
                switch stage {
                case .before: Countdown(to: flight.takeoff).foregroundStyle(.white).frame(width: 62)
                case .air: Countdown(to: flight.landing).foregroundStyle(.white).frame(width: 62)
                case .landed:
                    if let next = context.state.next { Countdown(to: next.takeoff).foregroundStyle(.white).frame(width: 62) } else { Text(flight.till.kod).font(.system(size: 14, weight: .medium)) }
                }
            } minimal: {
                MiniFigure(since: Self.since(flight, stage), working: stage == .air).frame(width: 29, height: 29)
            }
            .widgetURL(context.attributes.link)
        }
    }

    /// Öglans bildväxling räcker åtta timmar från sin start.
    static func since(_ flight: Flight, _ stage: Flight.Stage) -> Date { stage == .air ? flight.takeoff : flight.takeoff.addingTimeInterval(-3600) }
}

/// Räknar ner av sig själv.
struct Countdown: View {
    let to: Date
    var size: CGFloat = 14

    var body: some View {
        Text(timerInterval: to.addingTimeInterval(-24 * 3600)...to, countsDown: true)
            .font(.system(size: size, weight: .medium).monospacedDigit())
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }
}

private struct PortTime: View {
    let port: Flight.Port
    let at: Double
    let edge: HorizontalAlignment
    let soft: Color

    var body: some View {
        VStack(alignment: edge, spacing: 0) {
            Text(port.kod).font(.system(size: 20, weight: .medium, design: .serif))
            Text(Flight.clock(at, port)).font(.system(size: 13).monospacedDigit()).foregroundStyle(soft)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(port.ort) klockan \(Flight.clock(at, port))")
    }
}

/// Strecket fylls i takt med tiden.
private struct FlightBar: View {
    let flight: Flight
    let stage: Flight.Stage
    let rest: Color

    var body: some View {
        Group {
            switch stage {
            case .before: ProgressView(value: 0)
            case .air: ProgressView(timerInterval: flight.takeoff...max(flight.landing, flight.takeoff.addingTimeInterval(60)), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            case .landed: ProgressView(value: 1)
            }
        }
        .progressViewStyle(.linear)
        .tint(Ink.clay)
        .background(alignment: .center) { Capsule().fill(rest).frame(height: 4) }
        .accessibilityHidden(true)
    }
}

/// Raden under strecket: hur länge det är kvar, och vad klockan är där man landar.
private struct FlightWords: View {
    let flight: Flight
    let stage: Flight.Stage
    let next: Flight?
    let soft: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch stage {
            case .before:
                Text("Lyfter om")
                Countdown(to: flight.takeoff, size: 15).frame(width: 66, alignment: .leading)
            case .air:
                // Appen sover i luften, så orden måste stämma även efter landningen: "om 3 timmar" blir "för 20 minuter sedan".
                Text("Landning \(Text(.currentDate, format: .reference(to: flight.landing, allowedFields: [.hour, .minute], maxFieldCount: 1, thresholdField: .day)))")
            case .landed:
                if let next {
                    Text("Nästa flyg om")
                    Countdown(to: next.takeoff, size: 15).frame(width: 66, alignment: .leading)
                } else { Text("Framme i \(flight.till.ort)") }
            }
            Spacer(minLength: 4)
            if stage == .before {
                Text(Self.door(flight)).foregroundStyle(soft)
            } else if stage == .landed, let next {
                Text(Self.door(next)).foregroundStyle(soft)
            } else if let next {
                Text("Nästa " + Flight.clock(next.lyfter, next.fran) + (next.gate.isEmpty ? "" : ", gate " + next.gate)).foregroundStyle(soft)
            } else {
                PlaceClock(name: flight.till.ort, zone: flight.till.zone).foregroundStyle(soft).monospacedDigit()
            }
        }
        .font(.system(size: 15, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .environment(\.locale, Locale(identifier: "sv_SE"))
    }

    static func door(_ flight: Flight) -> String {
        if !flight.gate.isEmpty { return "Gate " + flight.gate }
        if !flight.terminal.isEmpty { return "Terminal " + flight.terminal }
        return flight.nr
    }
}

private struct FlightCard: View {
    let state: FlightActivity.ContentState
    let stage: Flight.Stage

    var body: some View {
        let flight = state.flight
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                PortTime(port: flight.fran, at: flight.lyfter, edge: .leading, soft: Ink.muted)
                Spacer()
                MiniFigure(since: FlightIsland.since(flight, stage), working: stage == .air, ink: Ink.dark).frame(width: 54, height: 54)
                Spacer()
                PortTime(port: flight.till, at: flight.landar, edge: .trailing, soft: Ink.muted)
            }
            FlightBar(flight: flight, stage: stage, rest: Ink.dark.opacity(0.1))
            FlightWords(flight: flight, stage: stage, next: state.next, soft: Ink.muted)
        }
        .foregroundStyle(Ink.dark)
    }
}
