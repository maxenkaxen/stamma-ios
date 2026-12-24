import ActivityKit
import Foundation

/// En flygning. Allt är tidpunkter, så att telefonen kan följa den på egen hand i flygläge och över tidszoner.
struct Flight: Codable, Hashable, Identifiable, Sendable {
    struct Port: Codable, Hashable, Sendable {
        let kod: String
        let ort: String
        let zon: String
        var zone: TimeZone { TimeZone(identifier: zon) ?? .current }
    }

    enum Stage: Int, Codable, Sendable { case before, air, landed }

    let id: String
    var nr = ""
    let fran: Port
    let till: Port
    var lyfter: Double
    var landar: Double
    var terminal = ""
    var gate = ""
    var plats = ""
    var text = ""
    /// Tråden där biljetten ligger.
    var threadId: String?
    /// Filerna och bilderna som den lästes ur, den senaste först.
    var biljett: [String] = []

    var takeoff: Date { Date(timeIntervalSince1970: lyfter / 1000) }
    var landing: Date { Date(timeIntervalSince1970: landar / 1000) }

    func stage(at now: Double) -> Stage { now < lyfter ? .before : now < landar ? .air : .landed }

    /// Hur långt planet har kommit, 0 till 1. Räknat på tiden, för det är allt som finns i flygläge.
    func progress(at now: Double) -> Double {
        guard landar > lyfter else { return 0 }
        return min(1, max(0, (now - lyfter) / (landar - lyfter)))
    }

    /// Klockan på flygplatsen, "15:25".
    static func clock(_ at: Double, _ port: Port) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = port.zone
        let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: at / 1000))
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Dagen på flygplatsen, "fredag 25 december".
    static func day(_ at: Double, _ port: Port) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "sv_SE"), timeZone: port.zone)
        style = style.weekday(.wide).day().month(.wide)
        return Date(timeIntervalSince1970: at / 1000).formatted(style)
    }

    /// "3 tim 12 min", eller "2 dagar" när det är långt kvar.
    static func span(_ ms: Double) -> String {
        let minutes = Int((max(0, ms) / 60_000).rounded(.up))
        if minutes >= 48 * 60 { return "\(minutes / 1440) dagar" }
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) tim" : "\(hours) tim \(rest) min"
    }

    /// Den del av flygningen då det är natt där man landar, minst en och en halv timme lång.
    /// Sover man då är man redan i fas när man kommer fram.
    var night: ClosedRange<Double>? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = till.zone
        var best: ClosedRange<Double>?
        for day in -1...1 {
            guard let date = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: takeoff)),
                  let dusk = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: date),
                  let next = calendar.date(byAdding: .day, value: 1, to: date),
                  let dawn = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: next) else { continue }
            // Mat före och landning efter tar också sin tid.
            let from = max(dusk.timeIntervalSince1970 * 1000, lyfter + 45 * 60_000)
            let to = min(dawn.timeIntervalSince1970 * 1000, landar - 40 * 60_000)
            guard to - from >= 90 * 60_000, to - from > (best.map { $0.upperBound - $0.lowerBound } ?? 0) else { continue }
            best = from...to
        }
        return best
    }
}

extension Flight {
    /// En flygning där något saknas får aldrig stoppa resten av läget.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func words(_ key: CodingKeys) -> String { (try? box.decodeIfPresent(String.self, forKey: key)) ?? "" }
        self.init(id: try box.decode(String.self, forKey: .id), nr: words(.nr), fran: try box.decode(Port.self, forKey: .fran), till: try box.decode(Port.self, forKey: .till),
                  lyfter: try box.decode(Double.self, forKey: .lyfter), landar: try box.decode(Double.self, forKey: .landar),
                  terminal: words(.terminal), gate: words(.gate), plats: words(.plats), text: words(.text),
                  threadId: try? box.decodeIfPresent(String.self, forKey: .threadId),
                  biljett: (try? box.decodeIfPresent([String].self, forKey: .biljett)) ?? [])
    }
}

// MARK: Orden

extension Flight {
    var name: String { (nr.isEmpty ? "Flyget" : nr) + " till " + till.ort }

    /// "fre 25 dec"
    static func shortDay(_ at: Double, _ port: Port) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "sv_SE"), timeZone: port.zone)
        style = style.weekday(.abbreviated).day().month(.abbreviated)
        return Date(timeIntervalSince1970: at / 1000).formatted(style).replacingOccurrences(of: ".", with: "")
    }

    func headline(at now: Double) -> String {
        switch stage(at: now) {
        case .landed: return "Framme i \(till.ort)"
        case .air: return "Landar om \(Self.span(landar - now))"
        case .before:
            let left = lyfter - now
            if left < 24 * 3_600_000 { return "Lyfter om \(Self.span(left))" }
            let clock = Self.clock(lyfter, fran)
            return left < 6 * 86_400_000 ? "Lyfter på \(Self.weekday(lyfter, fran)) \(clock)" : "Lyfter \(Self.day(lyfter, fran)) \(clock)"
        }
    }

    private static func weekday(_ at: Double, _ port: Port) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "sv_SE"), timeZone: port.zone)
        style = style.weekday(.wide)
        return Date(timeIntervalSince1970: at / 1000).formatted(style)
    }

    /// Skillnaden mot telefonens klocka: "två timmar före", "en timme efter", eller tomt.
    static func apart(_ minutes: Int) -> String {
        let size = abs(minutes)
        guard size > 0 else { return "" }
        let words = ["noll", "en", "två", "tre", "fyra", "fem", "sex", "sju", "åtta", "nio", "tio", "elva", "tolv"]
        let hours = size / 60, rest = size % 60
        let count = rest == 0 && hours < words.count ? words[hours] : Self.span(Double(size) * 60_000)
        let unit = rest == 0 && hours < words.count ? (hours == 1 ? " timme" : " timmar") : ""
        return count + unit + (minutes > 0 ? " före" : " efter")
    }

    /// Det som är bra att veta just nu. `here` är telefonens klocka, som i luften fortfarande går som där man lyfte.
    func advice(at now: Double, here: TimeZone = .current) -> [String] {
        var lines: [String] = []
        let date = Date(timeIntervalSince1970: now / 1000)
        if stage(at: now) != .landed {
            let apart = Self.apart((till.zone.secondsFromGMT(for: date) - here.secondsFromGMT(for: date)) / 60)
            if !apart.isEmpty { lines.append("Klockan är \(Self.clock(now, till)) i \(till.ort), \(apart) dig.") }
            if let night, night.upperBound > now + 60 * 60_000, now > lyfter - 48 * 3_600_000 {
                let own = Port(kod: "", ort: "", zon: here.identifier)
                let from = max(night.lowerBound, date.timeIntervalSince1970 * 1000)
                lines.append("Sov \(from > now ? "från " + Self.clock(from, own) + " " : "")till \(Self.clock(night.upperBound, own)) på din klocka, så är du i fas när du landar.")
            }
        }
        return lines
    }

    /// Tiden mellan två flyg på samma flygplats: "2 tim 35 min". Nil när det inte är ett byte.
    func change(after first: Flight) -> String? {
        let wait = lyfter - first.landar
        guard fran.kod == first.till.kod, wait > 0, wait < 24 * 3_600_000 else { return nil }
        return Self.span(wait)
    }
}

/// Flygningen på låsskärmen och i Dynamic Island. Appen är stängd i luften, så bilden får bara två lägen: det som gällde när den
/// ritades, och nästa, som ön går över till av sig själv när tiden har gått ut.
struct FlightActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var flight: Flight
        var stage: Flight.Stage
        /// Flyget efter, om man bara byter plan.
        var next: Flight?

        func shown(stale: Bool) -> Flight.Stage { stale ? Flight.Stage(rawValue: stage.rawValue + 1) ?? .landed : stage }
        /// Då är bilden gammal, och nästa läge tar vid.
        var turns: Date? { stage == .before ? flight.takeoff : stage == .air ? flight.landing : nil }
    }

    let id: String
    /// När den lades dit. iOS låter den vara kvar i åtta timmar.
    let began: Double
    var link: URL? { URL(string: "stamma://flyg/\(id)") }
}
