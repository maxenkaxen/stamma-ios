import CoreGraphics
import Foundation
import SwiftUI

/// En enda ögla. Den bildas till vänster, glider över skivan och löses upp till höger.
/// Ett helt varv är 1, så att rörelsen kan fortsätta utan skarv.
enum Curl {
    private static func smooth(_ x: Double) -> Double {
        let t: Double = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// u går från -half till half, r är halva figurens bredd.
    static func point(_ u: Double, r: Double, half: Double, turn: Double) -> CGPoint {
        let t: Double = turn - turn.rounded(.down)
        let arch: Double = max(0, sin(Double.pi * t))
        // Först en liten våg, sedan en ögla. Annars blir den en klump när den är som minst.
        let rise: Double = pow(arch, 0.7)
        let turnBack: Double = pow(arch, 1.15)
        let center: Double = half * 0.62 * (smooth(t) + t - 1)
        let q: Double = min(1, max(0, (u - center) / (r * 0.62) + 0.5))
        let angle: Double = 2 * Double.pi * smooth(q)
        let calm: Double = 1 - smooth(sin(Double.pi * q))
        let wave: Double = r * 0.035 * sin(u / r * 4.2 - t * 2 * Double.pi) * calm
        let x: Double = u + r * 0.235 * turnBack * sin(angle)
        let y: Double = r * 0.17 + wave - r * 0.5 * rise * (1 - cos(angle)) / 2
        return CGPoint(x: x, y: y)
    }
}

/// Öglan i ett läge, eller vågen när inget läge är satt.
struct CurlLine: Shape {
    let turn: Double?

    func path(in rect: CGRect) -> Path {
        let r = Double(rect.width) / 2
        let half: Double = r * 0.88
        var path = Path()
        for i in 0...90 {
            let u: Double = half * (Double(i) / 45 - 1)
            let place: CGPoint = turn.map { Curl.point(u, r: r * 1.2, half: half, turn: $0) } ?? CGPoint(x: u, y: r * 0.13 * sin(u / r * 4))
            let point = CGPoint(x: Double(rect.midX) + Double(place.x), y: Double(rect.midY) + Double(place.y))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
