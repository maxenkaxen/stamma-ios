import SwiftUI

/// Det figuren kan ha på sig. Ritat för hand i samma linje som figuren, i en ruta där skivans radie är 100.
struct Garment {
    struct Part {
        let path: Path
        let fill: Color?
        let line: CGFloat
        /// Ritas bakom skivan.
        let behind: Bool
    }
    let name: String
    /// Punkten den gungar kring.
    let pivot: CGPoint
    let parts: [Part]
    /// Sitter den på huvudet går den att putta ner över solen.
    var slides: Bool { pivot.y < -60 && abs(pivot.x) < 40 }

    static func named(_ id: String?) -> Garment? { id.flatMap { all[$0] } }

    static let all: [String: Garment] = {
        struct Raw: Decodable {
            struct Piece: Decodable {
                let d: String
                let fyll: String?
                let linje: Double
                var bakom: Bool?
            }
            let namn: String
            let vrid: [Double]
            let delar: [Piece]
        }
        guard let url = Bundle.main.url(forResource: "saker", withExtension: "json"), let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: Raw].self, from: data) else { return [:] }
        return raw.compactMapValues { item in
            guard item.vrid.count == 2 else { return nil }
            return Garment(name: item.namn, pivot: CGPoint(x: item.vrid[0], y: item.vrid[1]), parts: item.delar.map {
                Part(path: path($0.d), fill: $0.fyll.flatMap { colors[$0] }, line: $0.linje, behind: $0.bakom == true)
            })
        }
    }()

    private static let colors: [String: Color] = [
        "sand": Color(red: 0.91, green: 0.812, blue: 0.604), "bla": Color(red: 0.243, green: 0.435, blue: 0.69),
        "gron": Color(red: 0.357, green: 0.549, blue: 0.29), "rod": Color(red: 0.784, green: 0.271, blue: 0.184),
        "papper": Look.card,
    ]

    /// Bara M, L, Q, C och Z med hela mått, så som teckningarna är sparade.
    static func path(_ text: String) -> Path {
        var path = Path()
        var numbers: [CGFloat] = []
        var command: Character = "M"
        func point(_ i: Int) -> CGPoint { CGPoint(x: numbers[i], y: numbers[i + 1]) }
        func flush() {
            switch command {
            case "M" where numbers.count >= 2: path.move(to: point(0))
            case "L": for i in stride(from: 0, to: numbers.count - 1, by: 2) { path.addLine(to: point(i)) }
            case "Q": for i in stride(from: 0, to: numbers.count - 3, by: 4) { path.addQuadCurve(to: point(i + 2), control: point(i)) }
            case "C": for i in stride(from: 0, to: numbers.count - 5, by: 6) { path.addCurve(to: point(i + 4), control1: point(i), control2: point(i + 2)) }
            case "Z": path.closeSubpath()
            default: break
            }
            numbers = []
        }
        for word in text.split(whereSeparator: { $0 == " " || $0 == "," }) {
            if let number = Double(word) { numbers.append(number) } else if let next = word.first {
                if !numbers.isEmpty || command == "Z" { flush() }
                command = next
                if next == "Z" { flush(); command = "M" }
            }
        }
        if !numbers.isEmpty { flush() }
        return path
    }

    /// `unit` är hur stor en hundradel av skivans radie är på skärmen.
    func draw(in context: GraphicsContext, unit: Double, behind: Bool, hat: Hat, opacity: Double) {
        guard hat.here > 0.02, opacity > 0.02, parts.contains(where: { $0.behind == behind }) else { return }
        var layer = context
        layer.opacity = opacity * min(1, max(0, hat.here * 1.6))
        layer.scaleBy(x: unit, y: unit)
        let down: Double = slides ? hat.push * 62 : 0
        layer.translateBy(x: pivot.x, y: pivot.y + down - (1 - hat.here) * 150)
        layer.rotate(by: .radians(hat.turn + (slides ? hat.push * 0.2 : hat.push * 0.45)))
        layer.translateBy(x: -pivot.x, y: -pivot.y)
        for part in parts where part.behind == behind {
            if let fill = part.fill { layer.fill(part.path, with: .color(fill)) }
            guard part.line > 0 else { continue }
            // I toppen är figuren liten, och där får linjen inte bli ett hårstrå.
            let width: Double = max(Double(part.line), 1.15 / unit)
            layer.stroke(part.path, with: .color(Look.ink), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
    }

    /// Hur den sitter just nu.
    struct Hat {
        /// 0 när den är på väg ner, 1 när den sitter.
        var here = 0.0
        /// 1 när den är puttad över solen.
        var push = 0.0
        var turn = 0.0
        fileprivate var speed = 0.0
        fileprivate var fall = 0.0
        fileprivate var held = 0.0

        mutating func poke() {
            held = 0.75
            speed += 5
        }

        mutating func advance(_ dt: Double, on: Bool, still: Bool, thinking: Double, t: Double) {
            if still || !on {
                here = on ? 1 : 0
                push = 0
                turn = 0
                speed = 0
                fall = 0
                return
            }
            fall += ((1 - here) * 210 - fall * 17) * dt
            here += fall * dt
            held = max(0, held - dt)
            let goal: Double = held > 0 ? 1 : 0
            speed += ((goal - push) * 190 - speed * 13) * dt
            push += speed * dt
            turn = 0.03 * sin(t * 1.3) + 0.05 * thinking * sin(t * 6.2)
        }
    }
}
