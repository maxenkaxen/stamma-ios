import SwiftUI
import UIKit

/// Ljust, mörkt eller som telefonen. Valet sparas i den här telefonen.
enum Style: String, CaseIterable {
    case light = "ljust", dark = "morkt", phone = "telefonen"
    static let key = "utseende"

    var name: String {
        switch self {
        case .light: "Ljust"
        case .dark: "Mörkt"
        case .phone: "Som telefonen"
        }
    }
    var ui: UIUserInterfaceStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .phone: .unspecified
        }
    }
}

/// Sätter läget på hela fönstret, så att ark, varningar och tangentbordet följer med.
struct WindowStyle: UIViewRepresentable {
    let style: Style

    final class Probe: UIView {
        var style = Style.light { didSet { apply() } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }
        private func apply() {
            guard let window, window.overrideUserInterfaceStyle != style.ui else { return }
            window.overrideUserInterfaceStyle = style.ui
        }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.style = style
        return view
    }
    func updateUIView(_ view: Probe, context: Context) { view.style = style }
}

@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let notch = UISelectionFeedbackGenerator()

    /// Motorn hålls varm till nästa gång, så att trycket känns i samma stund som fingret.
    private static func hit(_ motor: UIImpactFeedbackGenerator, _ force: CGFloat) {
        motor.impactOccurred(intensity: force)
        motor.prepare()
    }

    static func tap() { hit(light, 0.7) }
    static func hold() { hit(medium, 0.8) }
    /// En hake till, när man drar i något.
    static func step() {
        notch.selectionChanged()
        notch.prepare()
    }
    static func landed() { hit(soft, 0.6) }
    /// Ett ja: ett tydligt tryck och ett mjukare efter, som en stämpel.
    static func yes() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.75)
        Task {
            try? await Task.sleep(for: .milliseconds(85))
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.9)
        }
    }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

/// Knappar som ger efter när man trycker.
struct Press: ButtonStyle {
    var scale: CGFloat = 0.94
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.08) : Look.spring, value: configuration.isPressed)
    }
}

struct Pill: View {
    enum Kind { case plain, go, bad }
    let title: String
    var kind = Kind.plain
    var wide = true
    /// Svarar man ja känns det mer.
    var yes = false
    let action: () -> Void

    var body: some View {
        Button {
            if yes { Haptics.yes() } else { Haptics.tap() }
            action()
        } label: {
            Text(title)
                .font(Look.sans(16, .medium, relativeTo: .callout))
                .multilineTextAlignment(.center)
                .foregroundStyle(text)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: wide ? .infinity : nil, minHeight: 44)
                .background(back, in: .capsule)
                .overlay { Capsule().strokeBorder(edge, lineWidth: 1) }
        }
        .buttonStyle(Press())
    }

    private var text: Color {
        switch kind {
        case .plain: Look.ink
        case .go: Look.onInk
        case .bad: Look.red
        }
    }
    private var back: Color { kind == .go ? Look.ink : Look.card }
    private var edge: Color { kind == .go ? Look.ink : Look.edge }
}

/// Bocken på ett kort man har sagt ja till. Den trycks dit när man svarar, annars står den bara där.
struct Stamp: View {
    let live: Bool
    @State private var down = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
                path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.minY + rect.height * 0.88))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.14))
            }
        }
    }

    var body: some View {
        let on = down || !live || calm
        ZStack {
            Circle()
                .fill(Look.accent)
                .scaleEffect(on ? 1 : 0.15)
                .animation(.spring(response: 0.36, dampingFraction: 0.5), value: on)
            Tick()
                .trim(from: 0, to: on ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .padding(11.5)
                .animation(.easeOut(duration: 0.26).delay(0.16), value: on)
        }
        .frame(width: 38, height: 38)
        .onAppear { down = true }
        .accessibilityHidden(true)
    }
}

struct RoundButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 46
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.39, weight: .medium))
                .foregroundStyle(Look.ink)
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 348, alignment: .leading)
            .background(Look.card)
            .clipShape(.rect(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Look.ink.opacity(0.07), lineWidth: 1) }
            .shadow(color: Look.shade.opacity(0.055), radius: 13, y: 7)
    }
}

extension View {
    func cardSurface() -> some View { modifier(CardSurface()) }
}

/// En ljusstrimma som vandrar över text medan något pågår.
struct Shine: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        if calm {
            content
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { time in
                content.mask { band(time.date.timeIntervalSinceReferenceDate) }
            }
        }
    }

    private func band(_ now: Double) -> some View {
        let t = now.truncatingRemainder(dividingBy: 2.1) / 2.1
        let from = UnitPoint(x: t * 2.6 - 1.3, y: 0.5)
        let to = UnitPoint(x: t * 2.6 - 0.5, y: 0.5)
        let stops: [Gradient.Stop] = [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.35), location: 0.5),
            .init(color: .black, location: 1),
        ]
        return LinearGradient(stops: stops, startPoint: from, endPoint: to)
    }
}

enum Clock {
    private static var calendar: Calendar { Calendar.current }
    static func date(_ ms: Double) -> Date {
        guard (-62_135_596_800_000.0...253_402_300_799_999.0).contains(ms) else { return Date(timeIntervalSince1970: 0) }
        return Date(timeIntervalSince1970: ms / 1000)
    }
    static var now: Double { Date().timeIntervalSince1970 * 1000 }

    static func time(_ ms: Double) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date(ms))
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// För filnamn: 2026-12-25 14.30
    static var stamp: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm"
        return format.string(from: Date())
    }

    static func day(_ ms: Double) -> String {
        let day = date(ms)
        if calendar.isDateInToday(day) { return "Idag" }
        if calendar.isDateInYesterday(day) { return "Igår" }
        let days = calendar.dateComponents([.day], from: day, to: Date()).day ?? 0
        return written(day, days < 6 ? "EEEE" : "d MMMM")
    }

    /// Fredag 25 december
    static func long(_ ms: Double) -> String { written(date(ms), "EEEE d MMMM") }

    /// Att skapa en formaterare är dyrt, och varje rad i samtalet frågar efter en.
    nonisolated(unsafe) private static var formats: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    private static func written(_ day: Date, _ pattern: String) -> String {
        let text = lock.withLock {
            let format = formats[pattern] ?? {
                let new = DateFormatter()
                new.locale = Locale(identifier: "sv_SE")
                new.dateFormat = pattern
                formats[pattern] = new
                return new
            }()
            // På resa byter telefonen tidszon.
            format.timeZone = .current
            return format.string(from: day)
        }
        return text.prefix(1).uppercased() + String(text.dropFirst())
    }

    static func ago(_ ms: Double) -> String {
        guard let minutes = Int(exactly: ((now - ms) / 60_000).rounded()) else { return "okänd tid" }
        if minutes < 1 { return "nu" }
        if minutes < 60 { return "för \(minutes) min sedan" }
        if calendar.isDateInToday(date(ms)) { return "kl. " + time(ms) }
        return day(ms).lowercased() + " " + time(ms)
    }
}
