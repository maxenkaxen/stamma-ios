import SwiftUI

/// Duet skriver: tre prickar snurrar runt, blir en ritad fjäder, och fjädern skriver tills första ordet kommer.
struct Quill: View {
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: calm)) { time in
            let t: Double = calm ? QuillPainter.still : time.date.timeIntervalSince(start)
            Canvas { context, _ in QuillPainter.paint(in: context, at: t) }
        }
        .frame(width: QuillPainter.area.width, height: QuillPainter.area.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Duet skriver")
    }
}

/// Fjädern som följer orden medan de kommer.
struct QuillTip: View {
    /// Spetsens plats i rutan.
    static let nib = CGPoint(x: 5, y: 41)
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: calm)) { time in
            let t: Double = calm ? 0 : time.date.timeIntervalSinceReferenceDate
            Canvas { context, _ in QuillPainter.tip(in: context, at: t) }
        }
        .frame(width: 40, height: 46)
        .accessibilityHidden(true)
    }
}

/// Allt ritas med streck i figurens orange, i punkter på en yta som är 104 × 50.
enum QuillPainter {
    static let area = CGSize(width: 104, height: 50)
    /// Ett läge mitt i en rad, för den som har stängt av rörelse.
    static let still = 3.8

    private static let spin = 1.25
    private static let morph = 0.95
    private static let line = 2.3
    private static let rest = 0.7
    private static let size = 41.0

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t: Double = clamp((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }
    private static func between(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: mix(Double(a.x), Double(b.x), t), y: mix(Double(a.y), Double(b.y), t))
    }
    private static func pen(_ width: Double) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }

    static func paint(in context: GraphicsContext, at t: Double) {
        let m: Double = clamp((t - spin) / morph)
        let writing: Double = t - spin - morph
        var nib = ink(0, row: 0)
        var tilt = 0.0
        if writing > 0 {
            let round: Double = line + rest
            let row: Double = (writing / round).rounded(.down)
            let w: Double = writing - row * round
            let even: Double = clamp(w / line)
            // Lugnare i början och slutet av raden.
            let q: Double = mix(even, smooth(0, 1, even), 0.5)
            // Efter raden lyfter fjädern och går tillbaka medan bläcket försvinner.
            let home: Double = smooth(line, round, w)
            let arc: Double = sin(Double.pi * home)
            nib = between(ink(q, row: row), ink(0, row: row + 1), home)
            nib.y -= arc * 7
            let sway: Double = 0.1 * sin(q * 39 + row * 3.4) + 0.05
            tilt = sway * (1 - home) - 0.22 * arc
            written(in: context, from: home, to: q, row: row)
        } else if m > 0.45 {
            let swing: Double = sin((m - 0.5) * 9)
            tilt = 0.64 * swing * (m - 0.45) * (1 - m)
        }
        if m < 0.75 { dots(in: context, t: t, m: m, nib: nib) }
        feather(in: context, nib: nib, tilt: tilt, m: m)
    }

    static func tip(in context: GraphicsContext, at t: Double) {
        var small = context
        small.translateBy(x: QuillTip.nib.x, y: QuillTip.nib.y)
        small.scaleBy(x: 0.82, y: 0.82)
        let nib = CGPoint(x: 1.6 * sin(t * 7), y: -1.5 * abs(sin(t * 10.5)))
        let tilt: Double = 0.1 * sin(t * 8.4) + 0.05 * sin(t * 5.1)
        feather(in: small, nib: nib, tilt: tilt, m: 1)
    }

    // MARK: Prickarna

    private static func dots(in context: GraphicsContext, t: Double, m: Double, nib: CGPoint) {
        let round: Double = t / spin
        let through: Double = clamp(t / (spin + morph * 0.42))
        // Farten ökar, och cirkeln drar ihop sig innan prickarna lägger sig längs skaftet.
        let turn: Double = 0.15 * t + 1.82 * pow(through, 1.9)
        let reach: Double = mix(4, 11, smooth(0, 0.3, round)) * (1 - 0.35 * smooth(0.7, 1, round))
        let gather: Double = smooth(0, 0.42, m)
        let thick: Double = mix(3.7, 1, smooth(0.32, 0.7, m))
        for i in 0..<3 {
            let n = Double(i)
            let angle: Double = (turn + n / 3) * 2 * Double.pi
            let orbit = CGPoint(x: 24 + cos(angle) * reach, y: 26 + sin(angle) * reach)
            let along = shaft(n / 2)
            let goal = CGPoint(x: nib.x + along.x, y: nib.y + along.y)
            let place = between(orbit, goal, gather)
            let r: Double = thick * born(t - n * 0.09)
            context.fill(Path(ellipseIn: CGRect(x: Double(place.x) - r, y: Double(place.y) - r, width: 2 * r, height: 2 * r)), with: .color(Look.accent))
        }
    }

    /// Växer fram och skjuter över lite.
    private static func born(_ t: Double) -> Double {
        let x: Double = clamp(t / 0.32) - 1
        return max(0, 1 + 2.4 * x * x * x + 1.4 * x * x)
    }

    // MARK: Raden

    /// En handskriven våg, utan öglor. Varje rad ser lite olika ut.
    private static func ink(_ q: Double, row: Double) -> CGPoint {
        let seed: Double = row * 1.7
        let ends: Double = smooth(0, 0.12, q) * (1 - smooth(0.86, 1, q))
        let tall: Double = (0.62 + 0.38 * sin(q * 11 + seed)) * ends
        let wave: Double = 0.5 - 0.5 * cos(q * 33 + seed * 2)
        let x: Double = 9 + q * 52 + 0.7 * sin(q * 33 + seed * 2 + 1.2)
        let y: Double = 42.6 - 5.4 * tall * wave + 0.7 * (sin(q * 7 + seed) - sin(seed))
        return CGPoint(x: x, y: y)
    }

    private static func written(in context: GraphicsContext, from: Double, to: Double, row: Double) {
        var before: CGPoint?
        for i in 0...90 {
            let k = Double(i) / 90
            if k > to { break }
            if k < from { continue }
            let point = ink(k, row: row)
            if let before {
                var piece = Path()
                piece.move(to: before)
                piece.addLine(to: point)
                let hand: Double = 0.72 + 0.28 * sin(k * 23 + 1)
                context.stroke(piece, with: .color(Look.accent), style: pen(1.9 * hand * min(1, 0.35 + k * 9)))
            }
            before = point
        }
    }

    // MARK: Fjädern

    /// Skaftet från spetsen (0) till toppen (1). Spetsen är origo.
    private static func shaft(_ s: Double) -> CGPoint {
        let x: Double = 0.3 * s + 0.4 * s * s * s - 0.05 * sin(Double.pi * s)
        let y: Double = 0.13 * s * s * s * s - 1.02 * s
        return CGPoint(x: x * size, y: y * size)
    }

    /// Fanets kant. `side` är -1 till vänster och 1 till höger.
    private static func edge(_ s: Double, _ side: Double) -> CGPoint {
        let a = shaft(max(0, s - 0.01))
        let b = shaft(min(1, s + 0.01))
        let dx = Double(b.x - a.x)
        let dy = Double(b.y - a.y)
        let length: Double = max(0.0001, (dx * dx + dy * dy).squareRoot())
        let u: Double = clamp((s - 0.3) / 0.7)
        let bulge: Double = max(0, sin(Double.pi * pow(u, side < 0 ? 0.92 : 0.7)))
        let width: Double = pow(bulge, 0.8) * (side < 0 ? 0.2 : 0.15) * size * side
        let p = shaft(s)
        return CGPoint(x: Double(p.x) - dy / length * width, y: Double(p.y) + dx / length * width)
    }

    /// Växer fram med `m`: först skaftet, sedan konturen uppifrån och sist strålarna.
    private static func feather(in context: GraphicsContext, nib: CGPoint, tilt: Double, m: Double) {
        let grow: Double = smooth(0.3, 0.62, m)
        guard grow > 0 else { return }
        var context = context
        context.translateBy(x: nib.x, y: nib.y)
        context.rotate(by: .radians(tilt))

        var stem = Path()
        for i in 0...36 {
            let s: Double = 0.5 + 0.5 * grow * (Double(i) / 18 - 1)
            if i == 0 { stem.move(to: shaft(s)) } else { stem.addLine(to: shaft(s)) }
        }
        context.stroke(stem, with: .color(Look.accent), style: pen(2))

        let drawn: Double = smooth(0.5, 0.9, m)
        if drawn > 0 {
            for side in [-1.0, 1.0] { context.stroke(outline(side, drawn: drawn), with: .color(Look.accent), style: pen(1.7)) }
        }
        for (i, ray) in rays.enumerated() {
            let late = Double(i % 3)
            let k: Double = smooth(0.62 + late * 0.06, 0.86 + late * 0.045, m)
            guard k > 0 else { continue }
            let root = shaft(ray.at - 0.05)
            var path = Path()
            path.move(to: root)
            path.addLine(to: between(root, edge(ray.at + 0.08, ray.side), 0.6 * k))
            context.stroke(path, with: .color(Look.accent), style: pen(1.15))
        }
    }

    private static let rays: [(side: Double, at: Double)] = [(-1, 0.46), (-1, 0.6), (-1, 0.82), (1, 0.44), (1, 0.7), (1, 0.84)]

    /// Ena sidan av fanet, från toppen och ner, med ett hack in mot skaftet.
    private static func outline(_ side: Double, drawn: Double) -> Path {
        let cut: Double = side < 0 ? 0.7 : 0.56
        let notch = between(edge(cut, side), shaft(cut - 0.12), 0.62)
        var path = Path()
        path.move(to: shaft(1))
        var last = 1.0
        for i in 1...60 {
            let k = Double(i) / 60
            if k > drawn { break }
            let s: Double = mix(1, 0.3, k)
            if last > cut, s <= cut { path.addLine(to: notch) }
            last = s
            if abs(s - cut) >= 0.026 { path.addLine(to: edge(s, side)) }
        }
        return path
    }
}
