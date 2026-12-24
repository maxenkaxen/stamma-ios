import SwiftUI

/// Det telefonen svarade medan nätet var borta. Konturen är ritad för hand, så att man ser att det bara är en skiss
/// tills Duet själv har svarat.
struct PhoneAnswer: View {
    let store: Store
    let message: Message
    @State private var reveal: Reveal

    init(store: Store, message: Message) {
        self.store = store
        self.message = message
        _reveal = State(initialValue: Reveal(streaming: message.data.telefon == nil))
    }

    private var text: String? { store.sketches[message.row] ?? message.data.telefon }
    private var live: @MainActor () -> Reveal.Goal? { { [store, row = message.row, thread = message.threadId] in store.sketch(of: row, in: thread) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let text {
                VStack(alignment: .leading, spacing: 6) {
                    if text.isEmpty || reveal.shown == 0 { Quill().transition(.opacity) } else { answer(text) }
                }
                .padding(.top, 16)
                .frame(maxWidth: 312, alignment: .leading)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Look.spring, value: text == nil)
        .animation(Look.spring, value: text?.isEmpty)
        .onChange(of: text, initial: true) { if text?.isEmpty == false { reveal.follow(live) } }
    }

    @ViewBuilder private func answer(_ text: String) -> some View {
        let done = reveal.shown == Int.max
        let ink = done ? BubbleText.whole(text) : BubbleText.wet(BubbleText.make(BubbleText.cut(text, reveal.shown)), reveal.wet)
        Bubble(text: ink, mine: false, writing: !done && reveal.wet > Reveal.damp - 8, drawn: true)
        Label("Från telefonen", systemImage: "iphone")
            .font(Look.sans(12.5, .medium, relativeTo: .caption))
            .foregroundStyle(Look.faint)
            .padding(.leading, 12)
    }
}

/// Bubblans kontur, dragen med penna medan svaret kommer.
struct HandFrame: View {
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        HandLine()
            .trim(from: 0, to: drawn || calm ? 1 : 0)
            .stroke(Look.accent, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
            .onAppear { withAnimation(.easeInOut(duration: 0.9)) { drawn = true } }
            .accessibilityHidden(true)
    }
}

/// Runt en rundad ruta i drygt ett varv. Handen är inte helt stadig, och ändarna går om lott som med en riktig penna.
struct HandLine: Shape {
    var radius = Look.round

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: 2, dy: 2)
        guard box.width > 8, box.height > 8 else { return Path() }
        let track = Track(box: box, radius: min(radius, min(box.width, box.height) / 2))
        let way: CGFloat = track.length * 1.05
        let count = max(24, Int(way / 9))
        var points: [CGPoint] = []
        for index in 0...count {
            let gone: CGFloat = way * CGFloat(index) / CGFloat(count)
            let (spot, out) = track.at(track.start + gone)
            let sway: CGFloat = sin(gone * 0.031 + 0.8) * 0.9 + sin(gone * 0.087 + 2.1) * 0.5
            // Sista biten går strax utanför den första.
            let late: CGFloat = max(0, gone - track.length * 0.9) / (track.length * 0.15) * 2.4
            let shift: CGFloat = sway + late
            points.append(CGPoint(x: spot.x + out.dx * shift, y: spot.y + out.dy * shift))
        }
        return Path { path in
            path.move(to: points[0])
            for index in 1..<points.count - 1 {
                let a = points[index], b = points[index + 1]
                path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
            }
            path.addLine(to: points[points.count - 1])
        }
    }

    /// Avståndet längs kanten till en punkt, medurs från övre vänstra hörnet.
    private struct Track {
        let box: CGRect
        let radius: CGFloat
        private var wide: CGFloat { box.width - 2 * radius }
        private var tall: CGFloat { box.height - 2 * radius }
        private var arc: CGFloat { CGFloat.pi / 2 * radius }
        var length: CGFloat { 2 * (wide + tall) + 4 * arc }
        /// Pennan sätts ner en bit in på övre kanten.
        var start: CGFloat { wide * 0.3 }

        func at(_ distance: CGFloat) -> (CGPoint, CGVector) {
            var s: CGFloat = distance.truncatingRemainder(dividingBy: length)
            let left: CGFloat = box.minX + radius, right: CGFloat = box.maxX - radius
            let top: CGFloat = box.minY + radius, bottom: CGFloat = box.maxY - radius
            if s < wide { return (CGPoint(x: left + s, y: box.minY), CGVector(dx: 0, dy: -1)) }
            s -= wide
            if s < arc { return corner(CGPoint(x: right, y: top), s / radius - CGFloat.pi / 2) }
            s -= arc
            if s < tall { return (CGPoint(x: box.maxX, y: top + s), CGVector(dx: 1, dy: 0)) }
            s -= tall
            if s < arc { return corner(CGPoint(x: right, y: bottom), s / radius) }
            s -= arc
            if s < wide { return (CGPoint(x: right - s, y: box.maxY), CGVector(dx: 0, dy: 1)) }
            s -= wide
            if s < arc { return corner(CGPoint(x: left, y: bottom), s / radius + CGFloat.pi / 2) }
            s -= arc
            if s < tall { return (CGPoint(x: box.minX, y: bottom - s), CGVector(dx: -1, dy: 0)) }
            s -= tall
            return corner(CGPoint(x: left, y: top), s / radius + CGFloat.pi)
        }

        private func corner(_ center: CGPoint, _ angle: CGFloat) -> (CGPoint, CGVector) {
            let out = CGVector(dx: cos(angle), dy: sin(angle))
            return (CGPoint(x: center.x + out.dx * radius, y: center.y + out.dy * radius), out)
        }
    }
}
