import ActivityKit
import SwiftUI
import WidgetKit

@main
struct StammaWidgets: WidgetBundle {
    var body: some Widget { TurnActivity() }
}

private enum Ink {
    static let clay = Color(red: 0.855, green: 0.467, blue: 0.337)
    static let dark = Color(red: 0.059, green: 0.059, blue: 0.055)
    static let muted = Color(red: 0.369, green: 0.365, blue: 0.349)
    static let page = Color(red: 0.976, green: 0.976, blue: 0.969)
    static let amber = Color(red: 0.96, green: 0.76, blue: 0.4)
}

struct TurnActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StammaActivity.self) { context in
            LockCard(context: context)
                .padding(16)
                .widgetURL(context.attributes.link)
                .activityBackgroundTint(Ink.page)
                .activitySystemActionForegroundColor(Ink.dark)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MiniFigure(since: context.attributes.since, working: state.answer == nil).frame(width: 50, height: 50).padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if state.answer == nil { Elapsed(since: context.attributes.since).foregroundStyle(.white.opacity(0.65)).padding(.trailing, 6) }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(state.answer ?? state.doing)
                        .font(.system(size: 17, design: .serif))
                        .lineLimit(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                        .contentTransition(.opacity)
                }
            } compactLeading: {
                MiniFigure(since: context.attributes.since, working: state.answer == nil).frame(width: 31, height: 31)
            } compactTrailing: {
                Text(state.answer == nil ? Self.short(state.doing) : state.needs ? "Fråga" : "Klar")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(state.needs ? Ink.amber : .white)
                    .lineLimit(1)
                    .frame(maxWidth: 64)
            } minimal: {
                MiniFigure(since: context.attributes.since, working: state.answer == nil).frame(width: 29, height: 29)
            }
            .widgetURL(context.attributes.link)
        }
    }

    /// Ön har plats för ett ord: ”Söker på webben” blir ”Söker”.
    static func short(_ doing: String) -> String { doing.split(separator: " ").first.map(String.init) ?? "Tänker" }
}

private struct Elapsed: View {
    let since: Date
    var body: some View {
        Text(timerInterval: since...since.addingTimeInterval(7200), countsDown: false)
            .font(.caption.monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: 52, alignment: .trailing)
    }
}

private struct LockCard: View {
    let context: ActivityViewContext<StammaActivity>

    var body: some View {
        let state = context.state
        HStack(alignment: .top, spacing: 14) {
            MiniFigure(since: context.attributes.since, working: state.answer == nil, ink: Ink.dark).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(context.attributes.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if state.answer == nil { Elapsed(since: context.attributes.since).foregroundStyle(Ink.muted) }
                }
                Text(state.answer ?? state.doing)
                    .font(.system(size: 17, design: .serif))
                    .lineLimit(5)
                    .foregroundStyle(state.answer == nil ? Ink.muted : Ink.dark)
                    .contentTransition(.opacity)
            }
        }
        .foregroundStyle(Ink.dark)
    }
}

/// Figuren i miniatyr. Ön får inte rita fritt, så varje steg av öglan är en egen bild som visas i sin tur, se `Blink`.
private struct MiniFigure: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var calm
    let since: Date
    let working: Bool
    var ink = Color.white

    /// Steg per sekund. Ett varv tar två sekunder.
    private static let rate = 8

    var body: some View {
        GeometryReader { area in
            let size = min(area.size.width, area.size.height)
            ZStack {
                Circle().fill(Ink.clay).frame(width: size * 0.6, height: size * 0.6)
                if !working {
                    line(nil, size)
                } else if dimmed || calm || !Blink.works {
                    line(0.42, size)
                } else {
                    ForEach(0..<Self.rate * 2, id: \.self) { step in
                        let start = Double(step) / Double(Self.rate)
                        // Bilderna går omlott en aning, så att linjen aldrig blinkar till.
                        line(start / 2, size)
                            .mask { Blink(start: since.addingTimeInterval(start - 4), size: size * 1.2) }
                            .mask { Blink(start: since.addingTimeInterval(start + 1 / Double(Self.rate) - 4.97), size: size * 1.2) }
                    }
                }
            }
            .frame(width: area.size.width, height: area.size.height)
        }
        .accessibilityHidden(true)
    }

    private func line(_ turn: Double?, _ size: CGFloat) -> some View {
        Loop(turn: turn)
            .stroke(ink, style: StrokeStyle(lineWidth: size * 0.085, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

/// En ruta som syns varannan sekund, räknat från `start`. Det är en tidräknare i ett typsnitt där jämna siffror är fyllda
/// och udda är tomma. Tidräknare är det enda som går av sig självt här. Två rutor på varandra ger ett kort fönster.
private struct Blink: View {
    static let works = UIFont(name: "DuetBlink", size: 12) != nil
    let start: Date
    let size: CGFloat

    var body: some View {
        // Bara den sista siffran får plats, resten hamnar utanför till vänster.
        Text(timerInterval: start...start.addingTimeInterval(8 * 3600), countsDown: false)
            .font(.custom("DuetBlink", fixedSize: size))
            .lineLimit(1)
            .multilineTextAlignment(.trailing)
            .contentTransition(.identity)
            .frame(width: size * 7, height: size, alignment: .trailing)
            .frame(width: size, height: size, alignment: .trailing)
            .clipped()
    }
}

/// Öglan i ett läge, eller vågen när inget läge är satt.
private struct Loop: Shape {
    let turn: Double?

    func path(in rect: CGRect) -> Path {
        let r = Double(rect.width) / 2
        let half: Double = r * 0.88
        var path = Path()
        for i in 0...90 {
            let u: Double = half * (Double(i) / 45 - 1)
            let place: CGPoint = turn.map { Curl.point(u, r: r * 1.2, half: half, turn: $0) } ?? CGPoint(x: u, y: r * 0.13 * sin(u / r * 4))
            let point = CGPoint(x: Double(rect.midX) + Double(place.x), y: Double(rect.midY) + Double(place.y))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
