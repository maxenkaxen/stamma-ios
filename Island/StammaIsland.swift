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
                    MiniFigure(pose: state.pose, working: state.answer == nil).frame(width: 44, height: 44).padding(.leading, 4)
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
                MiniFigure(pose: state.pose, working: state.answer == nil).frame(width: 24, height: 24)
            } compactTrailing: {
                Text(state.answer == nil ? Self.short(state.doing) : state.needs ? "Fråga" : "Klar")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(state.needs ? Ink.amber : .white)
                    .lineLimit(1)
                    .frame(maxWidth: 64)
            } minimal: {
                MiniFigure(pose: state.pose, working: state.answer == nil).frame(width: 22, height: 22)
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
            MiniFigure(pose: state.pose, working: state.answer == nil).frame(width: 46, height: 46)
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

/// Figuren i miniatyr. Widgets får inte rita fritt hela tiden, men glider själva mellan två former.
private struct MiniFigure: View {
    let pose: Int
    let working: Bool

    var body: some View {
        ZStack {
            Circle().fill(Ink.clay)
            Loop(phase: Double(pose) * 0.9, energy: working ? 1 : 0)
                .stroke(Ink.dark, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        }
        .animation(.smooth(duration: 1), value: pose)
        .animation(.smooth(duration: 0.6), value: working)
        .accessibilityHidden(true)
    }
}

private struct Loop: Shape {
    var phase: Double
    var energy: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(phase, energy) }
        set {
            phase = newValue.first
            energy = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let r = Double(rect.width) / 2
        let gap: Double = r * (0.92 - 0.42 * energy)
        let tall: Double = r * (0.24 + 0.24 * energy)
        var path = Path()
        for i in 0...60 {
            let u: Double = r * 0.62 * (Double(i) / 30 - 1)
            let angle: Double = u / gap * 2 * Double.pi - phase
            let x: Double = r + u + r * 0.2 * energy * sin(angle)
            let y: Double = r + tall / 2 - tall * (1 - cos(angle)) / 2
            let point = CGPoint(x: Double(rect.minX) + x, y: Double(rect.minY) + y)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
