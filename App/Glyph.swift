import SwiftUI

/// Duets egna ikoner: raka streck med raka ändar, ritade i en ruta som är 48 × 48.
struct GlyphShape: Shape {
    enum Kind { case plus, mic, cross, pictures, light, speaker, stop }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func line(_ points: (Double, Double)...) {
            for (i, p) in points.enumerated() {
                let point = CGPoint(x: p.0, y: p.1)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        switch kind {
        case .plus:
            line((24, 0), (24, 48))
            line((0, 24), (48, 24))
        case .cross:
            line((7, 7), (41, 41))
            line((41, 7), (7, 41))
        case .mic:
            path.addRoundedRect(in: CGRect(x: 16.3, y: 3, width: 15.4, height: 27), cornerSize: CGSize(width: 7, height: 7), style: .circular)
            path.move(to: CGPoint(x: 3, y: 24.5))
            path.addArc(center: CGPoint(x: 24, y: 24.5), radius: 21, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        case .pictures:
            path.addRoundedRect(in: CGRect(x: 3, y: 13, width: 32, height: 32), cornerSize: CGSize(width: 8, height: 8), style: .circular)
            line((14, 3), (37, 3))
            path.addArc(center: CGPoint(x: 37, y: 11), radius: 8, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: CGPoint(x: 45, y: 34))
        case .speaker:
            path.move(to: CGPoint(x: 3, y: 16))
            path.addLine(to: CGPoint(x: 12, y: 16))
            path.addLine(to: CGPoint(x: 24, y: 5))
            path.addLine(to: CGPoint(x: 24, y: 43))
            path.addLine(to: CGPoint(x: 12, y: 32))
            path.addLine(to: CGPoint(x: 3, y: 32))
            path.closeSubpath()
            for radius in [10.0, 19.0] {
                path.move(to: CGPoint(x: 26 + radius * cos(-Double.pi / 4), y: 24 + radius * sin(-Double.pi / 4)))
                path.addArc(center: CGPoint(x: 26, y: 24), radius: radius, startAngle: .degrees(-45), endAngle: .degrees(45), clockwise: false)
            }
        case .stop:
            path.addRect(CGRect(x: 10, y: 10, width: 28, height: 28))
        case .light:
            path.move(to: CGPoint(x: 28, y: 2))
            path.addLine(to: CGPoint(x: 9, y: 28))
            path.addLine(to: CGPoint(x: 23, y: 28))
            path.addLine(to: CGPoint(x: 20, y: 46))
            path.addLine(to: CGPoint(x: 39, y: 20))
            path.addLine(to: CGPoint(x: 25, y: 20))
            path.closeSubpath()
        }
        let k = rect.width / 48
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: k, y: k))
    }
}

struct Glyph: View {
    let kind: GlyphShape.Kind
    var size: CGFloat = 17.5
    /// Mikrofonens kropp och blixten fylls när de är på.
    var full = false

    var body: some View {
        ZStack {
            if full {
                if kind == .mic {
                    RoundedRectangle(cornerRadius: size * 0.2).frame(width: size * 0.42, height: size * 0.66).offset(y: -size * 0.156)
                } else { GlyphShape(kind: kind).fill() }
            }
            GlyphShape(kind: kind).stroke(style: StrokeStyle(lineWidth: size / 8, lineCap: .butt, lineJoin: .miter))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
