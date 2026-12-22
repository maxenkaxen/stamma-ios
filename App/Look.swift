import SwiftUI
import UIKit

/// Färger, typsnitt och rörelser på ett ställe. Appen är alltid ljus.
enum Look {
    static let page = Color(red: 0.976, green: 0.976, blue: 0.969)
    static let menu = Color(red: 0.937, green: 0.933, blue: 0.918)
    static let bubble = Color(red: 0.929, green: 0.929, blue: 0.922)
    static let mine = Color(red: 0.937, green: 0.796, blue: 0.737)
    static let panel = Color(red: 0.953, green: 0.953, blue: 0.945)
    static let card = Color.white
    static let line = Color(red: 0.902, green: 0.898, blue: 0.878)
    static let ink = Color(red: 0.059, green: 0.059, blue: 0.055)
    static let muted = Color(red: 0.369, green: 0.365, blue: 0.349)
    static let faint = Color(red: 0.459, green: 0.455, blue: 0.435)
    static let accent = Color(red: 0.855, green: 0.467, blue: 0.337)
    static let accentText = Color(red: 0.694, green: 0.314, blue: 0.184)
    static let blue = Color(red: 0.184, green: 0.365, blue: 0.702)
    static let green = Color(red: 0.184, green: 0.435, blue: 0.165)
    static let amber = Color(red: 0.529, green: 0.349, blue: 0.051)
    static let red = Color(red: 0.659, green: 0.196, blue: 0.11)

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
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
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
        case .go: Color.white
        case .bad: Look.red
        }
    }
    private var back: Color { kind == .go ? Look.ink : Color.white }
    private var edge: Color { kind == .go ? Look.ink : Color(red: 0.85, green: 0.847, blue: 0.824) }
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
            .shadow(color: Look.ink.opacity(0.055), radius: 13, y: 7)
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
