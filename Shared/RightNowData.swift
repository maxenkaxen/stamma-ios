import Foundation

/// Det viktigaste just nu, uträknat på servern: ett kort att svara på och ett par rader om vad som kommer sedan.
struct RightNow: Codable, Equatable {
    struct Reply: Codable, Equatable {
        let titel: String
        /// svara, last eller oppna.
        let gor: String
        var meddelande: String?
        var state: String?
        var stark: Bool?
    }
    struct Card: Codable, Equatable {
        let id: String
        /// fraga, svar, snart, jobbar, forslag eller lugnt.
        let sort: String
        let trad: String
        let namn: String
        let symbol: String
        let rubrik: String
        let text: String
        let val: [Reply]
    }
    struct Row: Codable, Equatable, Identifiable {
        let id: String
        let trad: String
        let symbol: String
        let sort: String
        let titel: String
        let under: String
    }

    let kort: Card
    let sedan: [Row]
    let fler: Int

    var working: Bool { kort.sort == "jobbar" || sedan.contains { $0.sort == "jobbar" } }

    static func trouble(_ title: String, _ text: String) -> RightNow {
        RightNow(kort: Card(id: "fel", sort: "fel", trad: "allt", namn: "Duet", symbol: "wifi.slash", rubrik: title, text: text, val: []),
                 sedan: [], fler: 0)
    }

    static let demo = RightNow(
        kort: Card(id: "d1", sort: "fraga", trad: "bord", namn: "Bord på fredag", symbol: "hand.raised", rubrik: "Bokar bord för fyra, fredag klockan 19:00",
                   text: "Trycker på ”Boka bord” på trattoria.example",
                   val: [Reply(titel: "Nej", gor: "svara", meddelande: "d1", state: "no"),
                         Reply(titel: "Ja, gör det", gor: "svara", meddelande: "d1", state: "yes", stark: true)]),
        sedan: [Row(id: "d2", trad: "allt", symbol: "calendar", sort: "snart", titel: "Tandläkaren", under: "kl. 14:30"),
                Row(id: "d3", trad: "rom", symbol: "bubble.left", sort: "svar", titel: "Planen för Rom är klar och landar under budget", under: "Rom i februari")],
        fler: 0)
}
