import SwiftUI

/// Figuren: en orange skiva med en svart, handritad linje. I vila en mjuk våg, när den tänker glider en ögla åt höger,
/// när den lyssnar eller pratar blir linjen till staplar. Allt är samma linje som ändrar form.
struct Figure: View {
    enum Mode: Equatable { case idle, think, voice, sleep }
    let mode: Mode
    let size: CGFloat
    /// Ljudstyrkan 0–1 när den pratar eller lyssnar.
    var level: () -> Double = { 0.2 }
    /// Två figurer med samma rörelse kan byta plats utan att det syns.
    var shared: FigureMotion?
    /// Full bildtakt även i vila.
    var smooth = false
    /// Något den har på sig i dag.
    var wear: String?

    @State private var own = FigureMotion()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let motion = shared ?? own
        let slow = !smooth && (mode == .idle || mode == .sleep)
        TimelineView(.animation(minimumInterval: slow ? 1.0 / 30.0 : nil, paused: calm)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            let volume = level()
            let garment = Garment.named(wear)
            Canvas { context, area in
                motion.advance(to: now, mode: mode, level: volume, calm: calm, wears: garment != nil)
                FigurePainter.paint(in: &context, size: area.width, motion: motion, garment: garment)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Figuren hälsar när man kommer tillbaka: stor mitt på sidan, en ögla, och sedan till sin plats i toppen.
struct Greeting: View {
    let store: Store
    let mode: Figure.Mode
    let motion: FigureMotion
    /// Samtalet är dolt tills figuren ger sig av.
    @Binding var veil: Bool
    @State private var stage = Stage.away
    @Environment(\.scenePhase) private var phase

    private enum Stage { case away, big, home }
    private static let size: CGFloat = 310
    /// Lika stor som i toppen, och mitt i samma cirkel.
    static let small: CGFloat = 62
    private static let spot: CGFloat = 36

    var body: some View {
        GeometryReader { area in
            let middle: CGFloat = area.size.height * 0.4
            Figure(mode: mode, size: Self.size, shared: motion, smooth: true, wear: store.figur)
                .scaleEffect(scale)
                .opacity(stage == .away ? 0 : 1)
                .position(x: area.size.width / 2, y: stage == .home ? Self.spot : middle)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Vid kallstart väntar den tills appen verkligen syns.
        .task(id: phase == .active) {
            guard phase == .active, stage == .away else { return }
            // Avbryts den, till exempel av kontrollcentret, är den över.
            do { try await play() } catch { store.greeting = false }
        }
    }

    private var scale: CGFloat {
        switch stage {
        case .away: 0.55
        case .big: 1
        case .home: Self.small / Self.size
        }
    }

    private func play() async throws {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.68)) { stage = .big }
        try await Task.sleep(for: .milliseconds(110))
        motion.greet()
        // Samtalet är framme redan medan figuren är på väg till sin plats.
        try await Task.sleep(for: .milliseconds(640))
        veil = false
        withAnimation(.spring(response: 0.46, dampingFraction: 0.84)) { stage = .home }
        try await Task.sleep(for: .milliseconds(500))
        Haptics.landed()
        store.greeting = false
    }
}

/// Bara målaren rör den här, en gång per bildruta.
final class FigureMotion {
    var t = 0.0
    var phase = 1.2
    var energy = 0.0
    var voice = 0.0
    var level = 0.2
    var pop = 0.0
    var turn = 0.5
    var sleep = 0.0
    var hat = Garment.Hat()
    private var last: Double?
    private var mode = Figure.Mode.idle
    /// Sekunder kvar av entréns enda, snabba ögla.
    private var hello = 0.0
    private static let helloTime = 0.72

    func poke() { hat.poke() }

    func greet() {
        hello = Self.helloTime
        turn = 0.04
    }

    /// Den stora öglan över kamerabilden fortsätter i figuren.
    func take(over turn: Double) {
        mode = .think
        energy = 1
        self.turn = turn - turn.rounded(.down)
    }

    /// Hoppar man över hälsningen ska den lilla figuren inte göra klart öglan.
    func stopGreeting() {
        guard hello > 0 else { return }
        hello = 0
        if mode != .think { energy = 0 }
    }

    func advance(to now: Double, mode next: Figure.Mode, level wanted: Double, calm: Bool, wears: Bool = false) {
        if mode == .think, next == .idle { pop = 1 }
        // Varje tanke börjar med att öglan bildas.
        if mode != .think, next == .think, !calm { turn = 0.04 }
        mode = next
        let think: Double = next == .think || hello > 0 ? 1 : 0
        let talk: Double = next == .voice ? 1 : 0
        if calm {
            energy = think
            voice = talk
            level = 0.4
            pop = 0
            turn = 0.5
            sleep = next == .sleep ? 1 : 0
            hat.advance(0, on: wears, still: true, thinking: 0, t: 0)
            return
        }
        let dt: Double = min(0.05, max(0, now - (last ?? now)))
        // Har den redan något på sig när den visas sitter det där från början.
        hat.advance(min(dt, 1.0 / 30.0), on: wears, still: last == nil, thinking: energy, t: t)
        last = max(now, last ?? now)
        let ease: Double = 1 - exp(-dt * (hello > 0 ? 12 : 5.5))
        energy += (think - energy) * ease
        voice += (talk - voice) * ease
        let target: Double = min(1, max(0.06, wanted))
        level += (target - level) * (1 - exp(-dt * 14))
        pop *= exp(-dt * 6)
        let rest: Double = next == .sleep ? 1 : 0
        sleep += (rest - sleep) * (1 - exp(-dt * 1.5))
        t += dt * (1 - 0.6 * sleep)
        phase += dt * 2 * Double.pi * (0.24 - 0.15 * sleep)
        turn += hello > 0 ? dt * 0.96 / Self.helloTime : dt * 0.42
        if hello > 0 {
            hello = max(0, hello - dt)
            if hello == 0 { pop = 0.8 }
        }
    }
}

enum FigurePainter {
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t: Double = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
    /// Staplarna ligger alltid på den ljusa skivan. Linjen går utanför den och följer läget.
    private static let black = Color(red: 0.067, green: 0.067, blue: 0.063)

    static func paint(in context: inout GraphicsContext, size: CGFloat, motion s: FigureMotion, garment: Garment? = nil) {
        let r = Double(size) / 2
        context.translateBy(x: size / 2, y: size / 2)
        garment?.draw(in: context, unit: r * 0.0033, behind: true, hat: s.hat, opacity: 1 - s.voice)
        disc(in: &context, r: r, s: s)
        if s.voice < 0.98 { line(in: &context, r: r, s: s) }
        garment?.draw(in: context, unit: r * 0.0033, behind: false, hat: s.hat, opacity: 1 - s.voice)
        if s.voice > 0.02 { bars(in: &context, r: r, s: s) }
    }

    private static func disc(in context: inout GraphicsContext, r: Double, s: FigureMotion) {
        let rest: Double = mix(mix(0.33, 0.315, s.energy), 0.62, s.voice)
        let swell: Double = 1 + s.pop * 0.22 + s.voice * s.level * 0.1
        let base: Double = r * rest * swell
        var path = Path()
        for i in 0..<48 {
            let a: Double = Double(i) / 48 * 2 * Double.pi
            let first: Double = 0.028 * sin(a * 2 + s.t * 0.7)
            let second: Double = 0.02 * sin(a * 3 - s.t * 0.9)
            let reach: Double = base * (1 + first + second)
            let point = CGPoint(x: cos(a) * reach, y: sin(a) * reach)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        let red: Double = mix(218, 243, s.voice) / 255
        let green: Double = mix(119, 199, s.voice) / 255
        let blue: Double = mix(86, 180, s.voice) / 255
        context.fill(path, with: .color(Color(red: red, green: green, blue: blue)))
    }

    /// I vila en våg, annars `Curl`. Däremellan glider varje punkt från den ena till den andra.
    private static func line(in context: inout GraphicsContext, r: Double, s: FigureMotion) {
        let e: Double = s.energy
        let half: Double = r * mix(0.6, 0.74, e)
        let gap: Double = r * 0.92
        let tall: Double = r * 0.17 * (1 - 0.45 * s.sleep)
        let thick: Double = r * mix(0.075, 0.08, e)
        let steps = r < 24 ? 90 : 170
        func draw(_ layer: GraphicsContext) {
            var before = CGPoint.zero
            for i in 0...steps {
                let u: Double = mix(-half, half, Double(i) / Double(steps))
                let near: Double = 1 - abs(u) / half
                let angle: Double = u / gap * 2 * Double.pi - s.phase
                let shake: Double = r * 0.012 * sin(u / r * 9 + 1.3)
                let rest: Double = r * 0.075 - tall * (1 - cos(angle)) / 2 + shake
                var point = CGPoint(x: u, y: rest)
                // I vila behövs inte öglan räknas ut.
                if e > 0.002 {
                    let curl = Curl.point(u, r: r, half: half, turn: s.turn)
                    point = CGPoint(x: mix(u, Double(curl.x), e), y: mix(rest, Double(curl.y), e))
                }
                if i > 0 {
                    let hand: Double = 1 + 0.16 * sin(u / r * 5.2 + 0.6)
                    let taper: Double = 0.74 + 0.26 * smooth(0, 0.12, near)
                    var piece = Path()
                    piece.move(to: before)
                    piece.addLine(to: point)
                    layer.stroke(piece, with: .color(Look.ink), style: StrokeStyle(lineWidth: thick * hand * taper, lineCap: .round))
                }
                before = point
            }
        }
        // Bitarna överlappar i skarvarna, så genomskinligheten läggs på hela linjen och inte på varje bit.
        // Är linjen hel behövs inget extra lager.
        if s.voice < 0.004 { return draw(context) }
        context.drawLayer { layer in
            layer.opacity = 1 - s.voice
            draw(layer)
        }
    }

    /// Där strecket börjar, räknat från mitten.
    static func end(r: Double, s: FigureMotion) -> CGPoint {
        let half: Double = r * mix(0.6, 0.74, s.energy)
        let tall: Double = r * 0.17 * (1 - 0.45 * s.sleep)
        let angle: Double = -half / (r * 0.92) * 2 * Double.pi - s.phase
        let rest: Double = r * 0.075 - tall * (1 - cos(angle)) / 2 + r * 0.012 * sin(-half / r * 9 + 1.3)
        let curl = Curl.point(-half, r: r, half: half, turn: s.turn)
        return CGPoint(x: mix(-half, Double(curl.x), s.energy), y: mix(rest, Double(curl.y), s.energy))
    }

    private static func bars(in context: inout GraphicsContext, r: Double, s: FigureMotion) {
        let count = 13
        let width: Double = r * 0.052
        let step: Double = r * 0.112
        for i in 0..<count {
            let n = Double(i)
            let k: Double = n - Double(count - 1) / 2
            let envelope: Double = exp(-k * k / 15)
            let wave: Double = 0.5 + 0.5 * sin(s.t * 7.5 + n * 1.7) * cos(s.t * 3.1 + n * 0.9)
            let reach: Double = envelope * (0.12 + 0.62 * s.level * wave) * s.voice
            let height: Double = r * (0.07 + reach)
            let box = CGRect(x: k * step - width / 2, y: -height / 2, width: width, height: height)
            context.fill(Path(roundedRect: box, cornerRadius: width / 2), with: .color(black.opacity(s.voice)))
        }
    }
}
