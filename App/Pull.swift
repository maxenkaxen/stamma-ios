import SwiftUI
import UIKit

/// Punkten i slutet av ett kort svar. Drar man i den kommer resten, en mening i taget.
/// Allt finns redan i telefonen, så det går lika fort som fingret.
@MainActor @Observable
final class Pull {
    private(set) var drawn: Int
    private(set) var wet = 0
    @ObservationIgnored private var goal: Int
    @ObservationIgnored private var running = false

    init(_ drawn: Int) {
        self.drawn = drawn
        goal = drawn
    }

    func go(to length: Int, calm: Bool = false) {
        goal = length
        if calm || length <= drawn {
            drawn = length
            wet = 0
            return
        }
        wet = Reveal.damp
        guard !running else { return }
        running = true
        Task { [weak self] in
            while let self, self.step() { try? await Task.sleep(for: .milliseconds(24)) }
        }
    }

    private func step() -> Bool {
        let left = goal - drawn
        if left > 0 {
            drawn += min(left, max(5, left / 5))
            return true
        }
        if wet > 0 {
            wet = max(0, wet - 1)
            return true
        }
        running = false
        return false
    }

    /// Så mycket av texten som är framme. Halva ord visas inte, men den sista meningen ska vara hel.
    func shown(of text: String) -> String { drawn == goal ? String(text.prefix(drawn)) : BubbleText.cut(text, drawn) }

    /// Var varje mening slutar, räknat i tecken från början.
    nonisolated static func stops(_ text: String) -> [Int] {
        var stops: [Int] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            let piece = text[range]
            guard piece.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            let tail = piece.reversed().prefix { $0.isWhitespace }.count
            stops.append(text.distance(from: text.startIndex, to: range.upperBound) - tail)
        }
        if stops.isEmpty, !text.isEmpty { stops = [text.count] }
        // Det sista tecknet ska alltid med.
        if let last = stops.last, last < text.count { stops[stops.count - 1] = text.count }
        return stops
    }
}

/// Punkten själv. Den följer efter fingret i en tunn tråd och landar efter sista ordet.
struct PullDot: View {
    /// Allt är framme. Då är punkten en ring.
    let full: Bool
    /// Punktens plats på skärmen, och fingrets.
    let home: CGPoint
    let finger: CGPoint?
    @AppStorage("dragit") private var known = false
    @State private var here = false
    @Environment(\.accessibilityReduceMotion) private var calm

    static let size: CGFloat = 11

    private var away: CGSize {
        guard let finger else { return .zero }
        let x: CGFloat = (finger.x - home.x) * 0.42
        let y: CGFloat = (finger.y - home.y) * 0.42
        let far: CGFloat = max(1, hypot(x, y))
        // Tråden är kort och spänns mer och mer.
        let reach: CGFloat = 34 * (1 - exp(-far / 34))
        return CGSize(width: x / far * reach, height: y / far * reach)
    }

    var body: some View {
        let away = away
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 22, y: 22))
                path.addLine(to: CGPoint(x: 22 + away.width, y: 22 + away.height))
            }
            .stroke(Look.accent.opacity(0.55), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            Circle()
                .strokeBorder(Look.accent, lineWidth: full ? 2.4 : Self.size / 2)
                .frame(width: Self.size, height: Self.size)
                .scaleEffect(finger == nil ? 1 : 1.35)
                .modifier(Nudge(on: !known && !full && finger == nil && !calm))
                .offset(away)
        }
        .frame(width: 44, height: 44)
        .scaleEffect(here ? 1 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: away)
        .animation(Look.spring, value: full)
        .onAppear { withAnimation(calm ? nil : .spring(response: 0.42, dampingFraction: 0.5)) { here = true } }
        .onChange(of: finger == nil) { if finger != nil { known = true } }
    }

    /// Tills man har dragit en gång gungar den till, så att man ser att den går att dra i.
    private struct Nudge: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View {
            if on {
                content.phaseAnimator([0.0, 9.0, 0.0, 0.0]) { dot, y in dot.offset(y: y) } animation: { y in
                    y > 0 ? .easeOut(duration: 0.4) : .spring(response: 0.7, dampingFraction: 0.45)
                }
            } else { content }
        }
    }
}

// MARK: Stryk det

/// Orden man drar ett streck över.
struct StrikeTrail: Equatable {
    var from: CGPoint
    var to: CGPoint
}

/// Ordens plats i bubblan, så som de senast ritades.
final class WordBox {
    struct Word: Equatable {
        let index: Int
        let box: CGRect
        /// Linjen som bokstäverna står på.
        let base: CGFloat
    }
    private var words: [Word] = []

    func keep(_ found: [Word]) { words = found }

    /// Orden på raden där strecket började, så långt som det har kommit.
    func under(_ trail: StrikeTrail) -> [Word] {
        guard let line = words.min(by: { abs($0.box.midY - trail.from.y) < abs($1.box.midY - trail.from.y) }),
              abs(line.box.midY - trail.from.y) < 24 else { return [] }
        let left: CGFloat = min(trail.from.x, trail.to.x)
        let right: CGFloat = max(trail.from.x, trail.to.x)
        return words.filter { word in
            guard abs(word.box.midY - line.box.midY) < 6 else { return false }
            let covered: CGFloat = min(right, word.box.maxX) - max(left, word.box.minX)
            return covered > min(word.box.width * 0.4, 26)
        }
    }
}

struct WordMark: TextAttribute { let index: Int }

enum Strikes {
    /// Texten delad efter varje mellanslag, med sin stil kvar.
    static func words(_ text: AttributedString) -> [AttributedString] {
        var out: [AttributedString] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.characters.index(after: index)
            if text.characters[index].isWhitespace {
                out.append(AttributedString(text[start..<next]))
                start = next
            }
            index = next
        }
        if start < text.endIndex { out.append(AttributedString(text[start..<text.endIndex])) }
        return out
    }

    /// Samma text, men varje ord går att hitta igen när det har ritats.
    static func marked(_ text: AttributedString) -> Text {
        words(text).enumerated().reduce(Text(verbatim: "")) { whole, word in
            whole + Text(word.element).customAttribute(WordMark(index: word.offset))
        }
    }

    static func find(_ layouts: [Text.LayoutKey.AnchoredLayout], _ area: GeometryProxy) -> [WordBox.Word] {
        guard let text = layouts.last else { return [] }
        let start: CGPoint = area[text.origin]
        var found: [WordBox.Word] = []
        for line in text.layout {
            for run in line {
                guard let mark = run[WordMark.self] else { continue }
                let bounds = run.typographicBounds
                let box = CGRect(x: start.x + bounds.origin.x, y: start.y + bounds.origin.y - bounds.ascent, width: bounds.width, height: bounds.ascent + bounds.descent)
                // Fetstil mitt i ett ord ger två bitar.
                if let old = found.lastIndex(where: { $0.index == mark.index }), abs(found[old].box.midY - box.midY) < 6 {
                    found[old] = WordBox.Word(index: mark.index, box: found[old].box.union(box), base: found[old].base)
                } else { found.append(WordBox.Word(index: mark.index, box: box, base: start.y + bounds.origin.y)) }
            }
        }
        return found
    }

    /// Orden som en fras, utan skiljetecken i ändarna.
    static func phrase(_ text: AttributedString, _ picked: [Int]) -> String {
        guard let first = picked.min(), let last = picked.max() else { return "" }
        let all = words(text)
        guard all.indices.contains(first), all.indices.contains(last) else { return "" }
        let whole = all[first...last].map { String($0.characters) }.joined()
        return whole.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?”\"()•")))
    }

    /// Samma ord på flera ställen. Då går det inte att veta vilket som är fel.
    static func several(_ phrase: String, in text: AttributedString) -> Bool {
        phrase.count > 1 && String(text.characters).components(separatedBy: phrase).count > 2
    }

    /// Det som har strukits i ett svar, med det rätta efter.
    static func mark(_ text: AttributedString, _ strikes: [MessageData.Strike]?) -> AttributedString {
        var out = text
        for strike in strikes ?? [] {
            guard !strike.text.isEmpty, let range = out.range(of: strike.text) else { continue }
            let right = strike.ratt.flatMap { $0.isEmpty || $0.count > 24 ? nil : $0 }
            out[range].swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: Look.accent)
            out[range].swiftUI.foregroundColor = Look.faint
            guard let right else { continue }
            var new = AttributedString(" " + right)
            new.swiftUI.foregroundColor = Look.accentText
            out.insert(new, at: range.upperBound)
        }
        return out
    }

    /// Mitt eget meddelande: det jag strök och vad som är rätt.
    static func mine(_ message: Message) -> AttributedString {
        guard let strike = message.data.stryk else { return BubbleText.make(message.text) }
        var out = AttributedString(strike)
        out.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: Look.accent)
        out.swiftUI.foregroundColor = Look.muted
        return message.text.isEmpty ? out : out + AttributedString("  ") + BubbleText.make(message.text)
    }
}

/// Strecket medan man drar: ritat för hand, över de ord som kommer att strykas.
struct StrikeLine: Shape {
    let words: [WordBox.Word]
    let trail: StrikeTrail

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = words.first else { return path }
        let y: CGFloat = first.base - 5.2
        let left: CGFloat = min(trail.from.x, trail.to.x)
        let right: CGFloat = max(trail.from.x, trail.to.x)
        let start: CGFloat = max(left, rect.minX - 6)
        let end: CGFloat = min(right, rect.maxX + 6)
        guard end > start else { return path }
        path.move(to: CGPoint(x: start, y: y))
        var x: CGFloat = start
        while x < end {
            x = min(end, x + 3)
            let wave: CGFloat = sin(x / 7.3) * 1.3 + sin(x / 17 + 0.8) * 1.1
            path.addLine(to: CGPoint(x: x, y: y + wave))
        }
        return path
    }
}

// MARK: Fingret

/// Ett finger som drar i något inne i en lista. Listan rullar inte medan det pågår.
struct FingerDrag: UIGestureRecognizerRepresentable {
    enum Kind {
        /// Från första beröringen.
        case hold
        /// Bara när fingret går åt sidan, och inte från skärmens vänsterkant där menyn är.
        case across
    }
    let kind: Kind
    var on = true
    /// Start och nu, i vyn och på skärmen.
    let moved: (_ from: CGPoint, _ to: CGPoint, _ screen: CGPoint) -> Void
    let ended: (_ whole: Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var from = CGPoint.zero

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: nil)
            let gone = pan.translation(in: nil)
            return abs(speed.x) > abs(speed.y) * 1.7 && pan.location(in: nil).x - gone.x > 34
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other.view is UIScrollView)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIGestureRecognizer {
        let recognizer: UIGestureRecognizer
        switch kind {
        case .hold:
            let press = UILongPressGestureRecognizer()
            press.minimumPressDuration = 0
            press.allowableMovement = .greatestFiniteMagnitude
            recognizer = press
        case .across:
            let pan = UIPanGestureRecognizer()
            pan.maximumNumberOfTouches = 1
            recognizer = pan
        }
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = on
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIGestureRecognizer, context: Context) {
        if recognizer.isEnabled != on { recognizer.isEnabled = on }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIGestureRecognizer, context: Context) {
        let here: CGPoint = context.converter.localLocation
        let screen: CGPoint = context.converter.location(in: .global)
        switch recognizer.state {
        case .began:
            let gone: CGPoint = (recognizer as? UIPanGestureRecognizer)?.translation(in: nil) ?? .zero
            context.coordinator.from = CGPoint(x: here.x - gone.x, y: here.y - gone.y)
            moved(context.coordinator.from, here, screen)
        case .changed: moved(context.coordinator.from, here, screen)
        case .ended: ended(true)
        case .cancelled, .failed: ended(false)
        default: break
        }
    }
}
