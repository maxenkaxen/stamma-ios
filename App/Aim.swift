import UIKit
import Vision

/// En textrad som telefonen själv har hittat i bilden. Delar av bilden, 0 till 1, uppifrån.
struct TextLine: Equatable {
    let text: String
    let left: CGPoint
    let right: CGPoint
    let height: CGFloat

    var middle: CGPoint { CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2) }
    var width: CGFloat { right.x - left.x }
}

/// Var något ligger i bilden, med lutningen räknad i bildpunkter.
struct Aimed: Equatable {
    var middle: CGPoint
    var width: CGFloat
    var height: CGFloat
    var angle: Double = 0
}

/// Duet vet vilken rad han menar men gissar läget på några procent när. Telefonen läser själv var raderna ligger,
/// medan svaret är på väg, så att ringen hamnar precis runt orden och lutar som de.
enum Aim {
    static func lines(_ image: UIImage) async -> [TextLine] {
        guard let picture = image.cgImage else { return [] }
        return await Task.detached(priority: .utility) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: picture).perform([request])
            return (request.results ?? []).compactMap { found in
                guard let text = found.topCandidates(1).first?.string, !text.isEmpty else { return nil }
                func half(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: 1 - (a.y + b.y) / 2) }
                let line = TextLine(text: text, left: half(found.topLeft, found.bottomLeft), right: half(found.topRight, found.bottomRight),
                                    height: abs(found.topLeft.y - found.bottomLeft.y))
                return line.width > 0.004 && line.height > 0 ? line : nil
            }
        }.value
    }

    /// `shape` är bildens bredd genom höjden.
    static func at(_ spot: Spot, _ lines: [TextLine], shape: CGFloat) -> Aimed {
        let box: CGRect = spot.box
        let guess = Aimed(middle: CGPoint(x: box.midX, y: box.midY), width: box.width, height: box.height)
        let slack: CGFloat = max(box.height * 0.9, 0.025)
        let near = lines.filter { line in
            line.middle.y > box.minY - slack && line.middle.y < box.maxY + slack && line.right.x > box.minX - 0.05 && line.left.x < box.maxX + 0.05
        }
        // Bara när raden går att känna igen flyttas ringen. Annars gäller hans egen bedömning.
        let rated = near.map { ($0, likeness(spot.name, $0.text) - Double(abs($0.middle.y - box.midY)) * 2) }
        guard let best = rated.max(by: { $0.1 < $1.1 }), best.1 > 0.55 else { return guess }
        let start: TextLine = best.0
        let slope: CGFloat = lean(near + [start])
        // Priset på samma rad, längre åt höger.
        let price: TextLine? = near.filter { line in
            guard line.left.x > start.right.x - 0.01, line.right.x < box.maxX + 0.08 else { return false }
            let level: CGFloat = start.middle.y + slope * (line.middle.x - start.middle.x)
            return abs(line.middle.y - level) < max(start.height, line.height) * 0.7
        }.max { $0.right.x < $1.right.x }
        let left: CGPoint = start.left
        var right: CGPoint = start.right
        if let price { right = price.right }
        let tall: CGFloat = max(start.height, price?.height ?? 0)
        let run: CGFloat = (right.x - left.x) * shape, rise: CGFloat = right.y - left.y
        return Aimed(middle: CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2), width: hypot(run, rise) / shape, height: tall * 1.12,
                     angle: atan2(Double(rise), Double(run)))
    }

    /// Hur raderna lutar just här. De längsta säger mest.
    private static func lean(_ lines: [TextLine]) -> CGFloat {
        let whole: CGFloat = lines.reduce(0) { $0 + $1.width }
        guard whole > 0 else { return 0 }
        return lines.reduce(0) { $0 + ($1.right.y - $1.left.y) } / whole
    }

    /// Hur lika två texter är, 0 till 1. Accenter och skiljetecken räknas inte, för dem läser telefonen ofta fel.
    static func likeness(_ a: String, _ b: String) -> Double {
        let a = plain(a), b = plain(b)
        guard a.count > 1, b.count > 1 else { return 0 }
        if a == b { return 1 }
        if min(a.count, b.count) >= 4, String(a).contains(String(b)) || String(b).contains(String(a)) { return 0.92 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count {
                let old = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))
                corner = old
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }

    private static func plain(_ text: String) -> [Character] {
        Array(text.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }.prefix(60))
    }
}
