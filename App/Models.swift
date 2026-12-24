import Foundation

struct ChatThread: Codable, Identifiable, Equatable {
    static let mainID = "allt"
    let id: String
    var title: String
    var main: Bool
    var busy: Bool
    var status: String?
    var unread: Int
    var needs: Bool
    var updatedAt: Double
    var last: String
    /// Egen tänknivå. Saknas den gäller den i inställningarna.
    var effort: String?
    /// Vad som väntar på en, till exempel "Godkänn bokningen".
    var wants: String?

    var ask: String { wants.flatMap { $0.isEmpty ? nil : $0 } ?? "Behöver dig" }
}

struct BrowserStep: Codable, Equatable {
    let at: Double
    let text: String
}

/// Allt som olika sorters meddelanden kan bära. Okända fält hoppas över.
struct MessageData: Codable, Equatable {
    /// En punkt på morgonsidan.
    struct Point: Codable, Equatable {
        let title: String
        let text: String
        var threadId: String?
        var docId: String?
    }

    var images: [String]?
    var files: [SentFile]?
    var replyTo: String?
    var why: String?
    var prompt: String?
    var kind: String?
    var to: String?
    var subject: String?
    var options: [String]?
    var docId: String?
    var threadId: String?
    var retry: Bool?
    var steps: [BrowserStep]?
    var url: String?
    var title: String?
    var image: String?
    var waiting: String?
    var detail: String?
    var host: String?
    var button: String?
    var klocka: Bool?
    /// Namnet på rutinen som skickade meddelandet.
    var rutin: String?
    var routineId: String?
    var date: String?
    var time: String?
    var slut: String?
    var plats: String?
    var notis: String?
    var when: String?
    var hello: String?
    var lead: String?
    var points: [Point]?
    /// Sagt i ett samtal. Alla rader i samma samtal har samma märke.
    var samtal: String?
    /// Rutinen ringer upp i stället för att skriva.
    var ring: Bool?
    /// Resten av svaret, några korta meningar. Man drar fram dem i punkten.
    var mer: String?
    /// Det Duet pekar på i en bild, och adressen till den bilden.
    var spots: [Spot]?
    var bild: String?
    var order: Order?
    /// Ord i ett svar som har strukits, och vad som är rätt.
    var struket: [Strike]?
    /// Orden jag strök, på mitt eget meddelande.
    var stryk: String?
    /// Kvällssidans teckningar.
    var sidor: [Page]?
    /// Korten som delades ut i den här raden.
    var kort: [String]?
    /// Flygningarna som sparades i den här raden.
    var flyg: [String]?
    var kassa: [String]?
    var kamera: Bool?
    /// Det telefonen själv svarade på mitt meddelande medan nätet var borta.
    var telefon: String?

    /// En ruta i en bild, i tusendelar av bilden.
    struct Spot: Codable, Equatable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
        let text: String
        var namn: String?
        var pris: Double?
        var kr: Double?
        /// Öglan ritar en ring här.
        var tips: Bool?
    }
    /// En mening att visa upp, där {} byts mot det man har valt.
    struct Order: Codable, Equatable {
        let text: String
        let valuta: String
    }
    struct Strike: Codable, Equatable {
        let text: String
        var ratt: String?
    }
    struct Page: Codable, Equatable {
        let bild: String
        let at: Double
        let text: String
    }
}

/// En fil i samtalet. Adressen saknas tills servern har fått den.
struct SentFile: Codable, Equatable {
    let name: String
    var url: String?
    let size: Int
    let sort: String
    var sidor: Int?

    static func sort(of name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "pdf"
        case "docx": "dokument"
        case "xlsx": "tabell"
        case "pptx": "bilder"
        default: "text"
        }
    }
    var symbol: String {
        switch sort {
        case "pdf": "doc.richtext"
        case "tabell": "tablecells"
        case "bilder": "rectangle.on.rectangle"
        case "dokument": "doc.text"
        default: "doc.plaintext"
        }
    }
    var about: String {
        let weight = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        guard let sidor else { return weight }
        return "\(sidor) \(sidor == 1 ? "sida" : "sidor"), \(weight)"
    }
}

struct Message: Codable, Identifiable, Equatable {
    enum Kind: String { case text, suggest, draft, choice, doc, thread, error, dator, approve, rutin, kalender, brief, kvall, kort, flyg, kassa }
    let id: String
    let threadId: String
    let role: String
    let kind: String
    let at: Double
    var text: String
    var data: MessageData
    var state: String?
    var reaction: String?
    var streaming: Bool
    var clientId: String?

    var mine: Bool { role == "me" }
    /// Samma rad före och efter att servern har svarat med sitt eget id.
    var row: String { clientId ?? id }
    var sort: Kind { Kind(rawValue: kind) ?? .text }

    init(id: String, threadId: String, role: String, kind: Kind = .text, at: Double, text: String,
         data: MessageData = MessageData(), state: String? = nil, streaming: Bool = false, clientId: String? = nil) {
        self.id = id
        self.threadId = threadId
        self.role = role
        self.kind = kind.rawValue
        self.at = at
        self.text = text
        self.data = data
        self.state = state
        self.streaming = streaming
        self.clientId = clientId
    }
}

struct Doc: Codable, Identifiable, Equatable {
    let id: String
    let threadId: String
    var title: String
    var icon: String
    var text: String
    var updatedAt: Double
    var editing: Bool
    var version: Int

    var symbol: String {
        switch icon {
        case "plan": "calendar"
        case "lista": "checklist"
        case "mejl": "envelope"
        case "siffror": "chart.bar"
        case "kod": "chevron.left.forwardslash.chevron.right"
        default: "doc.text"
        }
    }
}

struct Memory: Codable, Identifiable, Equatable {
    let id: String
    let text: String
}

struct Settings: Codable, Equatable {
    struct Brief: Codable, Equatable {
        var on = false
        var time = "07:30"
    }
    var name = ""
    var brief = Brief()
    var effort = "low"
    struct Night: Codable, Equatable { var on = true }
    var night: Night?
    /// Kvällssidan med dagens bilder som teckningar.
    var kvall: Night?
    /// Hur ofta Duet hör av sig själv: av, lugn eller vanlig.
    var initiativ: String?
    /// Tidszonen som serverns klocka går efter. Telefonen bestämmer.
    var zon: String?
}

/// Något som händer på ett visst klockslag: en påminnelse, eller ett uppdrag som servern kör.
struct Routine: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var text: String
    var kind: String
    var time: String
    /// 1 är måndag. Saknas när rutinen bara gäller ett datum.
    var days: [Int]?
    var date: String?
    var on: Bool
    var threadId: String
    /// En bevakning som bara hör av sig när något har hänt.
    var quiet: Bool?
    var ring: Bool?

    static let short = ["mån", "tis", "ons", "tors", "fre", "lör", "sön"]
    private static let long = ["Måndagar", "Tisdagar", "Onsdagar", "Torsdagar", "Fredagar", "Lördagar", "Söndagar"]
    private static let months = ["januari", "februari", "mars", "april", "maj", "juni", "juli", "augusti", "september", "oktober", "november", "december"]

    var isTask: Bool { kind == "uppdrag" }
    var symbol: String { isTask ? "arrow.trianglehead.2.clockwise" : "bell" }
    var hour: Int { Int(time.prefix(2)) ?? 0 }
    var minute: Int { Int(time.suffix(2)) ?? 0 }
    var when: String { day + " kl. " + time }

    private var day: String {
        if let date {
            let parts = date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1...12).contains(parts[1]) else { return date }
            return "\(parts[2]) \(Self.months[parts[1] - 1])"
        }
        let days = (self.days ?? []).filter { (1...7).contains($0) }.sorted()
        if days.count == 7 { return "Varje dag" }
        if days == [1, 2, 3, 4, 5] { return "Vardagar" }
        if days == [6, 7] { return "Helger" }
        if days.count == 1 { return Self.long[days[0] - 1] }
        let names = days.map { Self.short[$0 - 1] }.joined(separator: ", ")
        return names.prefix(1).uppercased() + names.dropFirst()
    }
}

/// Minnet som är hämtat från det vanliga Claude.
struct ClaudeMemory: Codable, Equatable {
    let at: Double
    let files: [String]
}

struct SearchHit: Codable, Identifiable, Equatable {
    let id: String
    let threadId: String
    let thread: String
    var messageId: String?
    var docId: String?
    let at: Double
    let text: String
    let kind: String
}

struct Usage: Codable, Equatable {
    var fiveHour: Double?
    var week: Double?
}

/// Webbläsaren på servern, en per tråd.
struct Machine: Codable, Equatable {
    enum Mode: String, Codable {
        case working = "jobbar"
        case waiting = "väntar"
        case yours = "din"
        case done = "klar"
    }
    let threadId: String
    var state: Mode?
    var url: String
    var title: String
    var step: String?
    var reason: String?
    var w: Double
    var h: Double
    var at: Double

    var host: String {
        let name = URL(string: url)?.host() ?? ""
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }
}

struct Snapshot: Decodable {
    let threads: [ChatThread]
    let memory: [Memory]
    let settings: Settings
    let usage: Usage?
    let datorer: [Machine]?
    var rutiner: [Routine]?
    var claude: ClaudeMemory?
    /// Servern skickar notiserna till telefonen via appen Bark.
    var bark: Bool?
    /// Dokumenten som ligger överst i menyn.
    var fickan: [String]?
    /// Själva dokumenten, så att de finns även när nätet försvinner.
    var fickdokument: [Doc]?
    /// Det figuren har på sig i dag.
    var figur: String?
    var kort: [HandCard]?
    var kurser: Rates?
    var fornyelse: Renewal?
    var flyg: Loose<Flight>?
    var kassa: Loose<Spend>?
}

/// En rad som inte går att läsa hoppas över, så att den inte stoppar hela läget.
struct Loose<Item: Decodable>: Decodable {
    let items: [Item]
    init(_ items: [Item]) { self.items = items }

    init(from decoder: Decoder) throws {
        var box = try decoder.unkeyedContainer()
        var found: [Item] = []
        while !box.isAtEnd {
            if let item = try? box.decode(Item.self) { found.append(item) } else { _ = try box.decode(Skip.self) }
        }
        items = found
    }

    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
}

struct ThreadPage: Decodable {
    let thread: ChatThread
    let messages: [Message]
    let docs: [Doc]
    let more: Bool
    /// Det finns nyare meddelanden än de här, efter en sökning långt bak.
    var newer: Bool?
}

struct Notice: Decodable, Equatable {
    let id: String
    let threadId: String
    let at: Double
    let needs: Bool
    let title: String
    let body: String
}

struct ServerEvent: Decodable {
    let type: String
    var id: String?
    var threadId: String?
    var text: String?
    var thread: ChatThread?
    var message: Message?
    var doc: Doc?
    var memory: [Memory]?
    var settings: Settings?
    var dator: Machine?
    var rutiner: [Routine]?
    var claude: ClaudeMemory?
    var fickan: [String]?
    var samtal: CallInfo?
    var figur: String?
    var kort: [HandCard]?
    var kurser: Rates?
    var fornyelse: Renewal?
    var flyg: Loose<Flight>?
    var kassa: Loose<Spend>?
    /// Med linjens första hälsning: hela läget och tråden man står i, packat.
    var paket: String?
    var packed: Packed?

    struct Packed: Decodable {
        let state: Snapshot
        let sida: ThreadPage

        init?(_ text: String) {
            guard let data = Data(base64Encoded: text), let whole = try? (data as NSData).decompressed(using: .zlib) as Data,
                  let packed = try? JSONDecoder().decode(Packed.self, from: whole) else { return nil }
            self = packed
        }
        init(state: Snapshot, sida: ThreadPage) {
            self.state = state
            self.sida = sida
        }
    }
}
