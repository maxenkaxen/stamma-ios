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

/// Färger, typsnitt och rörelser på ett ställe. Varje färg har en ljus och en mörk variant.
enum Look {
    private static func pair(_ light: UInt32, _ dark: UInt32, _ lightAlpha: CGFloat = 1) -> Color {
        func color(_ hex: UInt32, _ alpha: CGFloat) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }
        let day = color(light, lightAlpha)
        let night = color(dark, 1)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? night : day })
    }

    static let page = pair(0xF9F9F7, 0x141413)
    static let menu = pair(0xEFEEEA, 0x1C1C1A)
    static let bubble = pair(0xEDEDEB, 0x2A2A28)
    /// Bubblornas hörn. En ensam rad blir helt rund.
    static let round: CGFloat = 24
    static let mine = pair(0xEFCBBC, 0x6B3A29)
    static let panel = pair(0xF3F3F1, 0x1F1F1D)
    static let card = pair(0xFFFFFF, 0x232321)
    static let line = pair(0xE6E5E0, 0x363633)
    static let ink = pair(0x0F0F0E, 0xF5F4EF)
    /// Text och symboler ovanpå en yta i `ink`.
    static let onInk = pair(0xFFFFFF, 0x141413)
    static let muted = pair(0x5E5D59, 0xB8B6AC)
    static let faint = pair(0x75746F, 0x98968D)
    static let accent = Color(red: 0.855, green: 0.467, blue: 0.337)
    static let accentText = pair(0xA84A2A, 0xEB9A80)
    static let blue = pair(0x2F5DB3, 0x93B4F0)
    static let green = pair(0x2F6F2A, 0x8FC282)
    static let amber = pair(0x87590D, 0xE0B263)
    static let red = pair(0xA8321C, 0xF28E7A)
    /// Bakom symbolen på korten.
    static let tint = pair(0xF8E6DE, 0x45281D)
    /// Kanten på vanliga knappar.
    static let edge = pair(0xD9D8D2, 0x474743)
    /// Den valda tråden i menyn.
    static let selected = pair(0xFFFFFF, 0x2D2D2A, 0.8)
    /// Skuggor är mörka även på mörk botten, annars lyser korten.
    static let shade = Color(red: 0.059, green: 0.059, blue: 0.055)

    /// Följer textstorleken som är vald i telefonen, men bara så långt att korten håller ihop.
    private static func scaled(_ size: CGFloat, _ style: Font.TextStyle) -> CGFloat {
        let ui: UIFont.TextStyle
        switch style {
        case .largeTitle: ui = .largeTitle
        case .title: ui = .title1
        case .title2: ui = .title2
        case .title3: ui = .title3
        case .headline: ui = .headline
        case .subheadline: ui = .subheadline
        case .callout: ui = .callout
        case .footnote: ui = .footnote
        case .caption: ui = .caption1
        case .caption2: ui = .caption2
        default: ui = .body
        }
        return min(size * 1.6, UIFontMetrics(forTextStyle: ui).scaledValue(for: size))
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .system(size: scaled(size, style), weight: weight)
    }

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .system(size: scaled(size, style), weight: weight, design: .serif)
    }

    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.78)
    static let glide = Animation.spring(response: 0.46, dampingFraction: 0.92)
}

@MainActor
enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7) }
    static func hold() { UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.8) }
    static func landed() { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6) }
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
            .animation(Look.spring, value: configuration.isPressed)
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
    static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }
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
        let format = DateFormatter()
        format.locale = Locale(identifier: "sv_SE")
        format.dateFormat = days < 6 ? "EEEE" : "d MMMM"
        let text = format.string(from: day)
        return text.prefix(1).uppercased() + String(text.dropFirst())
    }

    static func ago(_ ms: Double) -> String {
        let minutes = Int(((now - ms) / 60_000).rounded())
        if minutes < 1 { return "nu" }
        if minutes < 60 { return "för \(minutes) min sedan" }
        if calendar.isDateInToday(date(ms)) { return "kl. " + time(ms) }
        return day(ms).lowercased() + " " + time(ms)
    }
}
