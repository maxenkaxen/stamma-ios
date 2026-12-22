import SwiftUI

/// Figuren: en orange skiva med en svart, handritad linje. I vila en mjuk våg, när den tänker glider en ögla åt höger,
/// när den lyssnar eller pratar blir linjen till staplar. Allt är samma linje som ändrar form.
struct Figure: View {
    enum Mode: Equatable { case idle, think, voice, sleep }
    let mode: Mode
    let size: CGFloat
    /// Ljudstyrkan 0–1 när den pratar eller lyssnar.
    var level: () -> Double = { 0.2 }

    @State private var motion = FigureMotion()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        TimelineView(.animation(minimumInterval: mode == .idle || mode == .sleep ? 1.0 / 30.0 : nil, paused: calm)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            let volume = level()
            Canvas { context, area in
                motion.advance(to: now, mode: mode, level: volume, calm: calm)
                FigurePainter.paint(in: &context, size: area.width, motion: motion)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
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
    private var last: Double?
    private var mode = Figure.Mode.idle

    func advance(to now: Double, mode next: Figure.Mode, level wanted: Double, calm: Bool) {
        if mode == .think, next == .idle { pop = 1 }
        // Varje tanke börjar med att öglan bildas.
        if mode != .think, next == .think, !calm { turn = 0.04 }
        mode = next
        let think: Double = next == .think ? 1 : 0
        let talk: Double = next == .voice ? 1 : 0
        if calm {
            energy = think
            voice = talk
            level = 0.4
            pop = 0
            turn = 0.5
            sleep = next == .sleep ? 1 : 0
            return
        }
        let dt: Double = min(0.05, max(0, now - (last ?? now)))
        last = now
        let ease: Double = 1 - exp(-dt * 5.5)
        energy += (think - energy) * ease
        voice += (talk - voice) * ease
        let target: Double = min(1, max(0.06, wanted))
        level += (target - level) * (1 - exp(-dt * 14))
        pop *= exp(-dt * 6)
        let rest: Double = next == .sleep ? 1 : 0
        sleep += (rest - sleep) * (1 - exp(-dt * 1.5))
        t += dt * (1 - 0.6 * sleep)
        phase += dt * 2 * Double.pi * (0.24 - 0.15 * sleep)
        turn += dt * 0.42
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

    static func paint(in context: inout GraphicsContext, size: CGFloat, motion s: FigureMotion) {
        let r = Double(size) / 2
        context.translateBy(x: size / 2, y: size / 2)
        disc(in: &context, r: r, s: s)
        if s.voice < 0.98 { line(in: &context, r: r, s: s) }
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
        // Bitarna överlappar i skarvarna, så genomskinligheten läggs på hela linjen och inte på varje bit.
        context.drawLayer { layer in
            layer.opacity = 1 - s.voice
            var before = CGPoint.zero
            for i in 0...steps {
                let u: Double = mix(-half, half, Double(i) / Double(steps))
                let near: Double = 1 - abs(u) / half
                let angle: Double = u / gap * 2 * Double.pi - s.phase
                let shake: Double = r * 0.012 * sin(u / r * 9 + 1.3)
                let rest: Double = r * 0.075 - tall * (1 - cos(angle)) / 2 + shake
                let curl = Curl.point(u, r: r, half: half, turn: s.turn)
                let point = CGPoint(x: mix(u, Double(curl.x), e), y: mix(rest, Double(curl.y), e))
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
