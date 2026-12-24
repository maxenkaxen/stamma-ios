import Foundation

/// Påhittat till skärmbilderna: en meny som inte finns, en kväll som inte har hänt.
enum DemoScenes {
    static let arguments = ProcessInfo.processInfo.arguments
    static var points: Bool { arguments.contains("peka") }
    static var wear: String? { arguments.firstIndex(of: "-figur").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }

    static func picture(_ path: String) -> Data? {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard name == "prov-meny" || name.hasPrefix("horisont-") else { return nil }
        return Bundle.main.url(forResource: name, withExtension: "jpg").flatMap { try? Data(contentsOf: $0) }
    }

    static let rates = Rates(at: Clock.now, rates: ["VND": 2475, "EUR": 0.0905, "USD": 0.106])
    /// I luften på bilderna av flyget, annars i morgon. Flygbolaget finns inte.
    static let flights: [Flight] = {
        guard !arguments.contains("ingenresa") else { return [] }
        let hour = 3_600_000.0
        let back = arguments.contains("paplats")
        let north = Flight.Port(kod: "ARN", ort: "Stockholm", zon: "Europe/Stockholm")
        let change = Flight.Port(kod: "BKK", ort: "Bangkok", zon: "Asia/Bangkok")
        let east = Flight.Port(kod: "HAN", ort: "Hanoi", zon: "Asia/Ho_Chi_Minh")
        let home = back ? east : north, goal = back ? north : east
        let up = arguments.contains("flyget") || arguments.contains("iluften") ? Clock.now - 4.4 * hour : Clock.now + (back ? 19 * 24 : 21.3) * hour
        let land = up + 10.7 * hour, again = land + 2.6 * hour
        return [
            Flight(id: "f1", nr: "DT 417", fran: home, till: change, lyfter: up, landar: land, terminal: "5", gate: "F62", plats: "31A", text: "Bokning EXEMPEL. Väskan checkas in hela vägen.", threadId: "rom", biljett: ["/api/files/biljett-hanoi.pdf"]),
            Flight(id: "f2", nr: "DT 88", fran: change, till: goal, lyfter: again, landar: again + 1.9 * hour, plats: "12C", threadId: "rom", biljett: ["/api/files/biljett-hanoi.pdf"]),
        ]
    }()

    /// Man är framme på bilderna av resan på plats.
    static var arrived: Arrived? {
        arguments.contains("paplats") ? Arrived(city: "Hanoi", land: "Vietnam", zone: "Asia/Ho_Chi_Minh", at: Clock.now - 7_200_000) : nil
    }

    static let spends: [Spend] = {
        guard !arguments.contains("nyresa") else { return [] }
        let hour = 3_600_000.0
        let rows: [(Double, Double, String, String)] = [
            (1, 185_000, "Bún chả till lunch", "mat"), (3, 45_000, "Kaffe med ägg", "mat"), (4, 62_000, "Grab till marknaden", "resa"),
            (26, 450_000, "Middag på Hàng Mành", "mat"), (30, 80_000, "Inträde till templet", "kul"), (33, 38_000, "Buss från flygplatsen", "resa"),
            (50, 720_000, "Båttur", "kul"), (54, 210_000, "Skjorta", "köp"), (75, 330_000, "Middag vid sjön", "mat"), (98, 540_000, "Biljetter till showen", "kul"),
        ]
        return rows.reversed().map { ago, cost, text, sort in
            Spend(id: "s\(Int(ago))", belopp: cost, valuta: "VND", sek: (cost / 2475 * 100).rounded() / 100, text: text, sort: sort, at: Clock.now - ago * hour)
        }
    }()

    static let cards: [HandCard] = arguments.contains("utankort") ? [] : [
        HandCard(id: HandCard.hotel, kind: "plats", lang: "vi", title: "Hotellet", ask: "Làm ơn chở tôi đến khách sạn này.",
                 mean: "Kör mig till det här hotellet, tack.", name: "Khách sạn Hoa Sen", text: "12 Phố Ví Dụ\nHoàn Kiếm, Hà Nội", phone: "+84 000 000 000"),
        HandCard(id: "jordnotter", kind: "hälsa", lang: "vi", title: "Jordnötter", ask: "Tôi bị dị ứng đậu phộng. Món này có đậu phộng không?",
                 mean: "Jag är allergisk mot jordnötter. Finns det i den här rätten?"),
        HandCard(id: "utan-is", kind: "mat", lang: "vi", title: "Utan is", ask: "Cho tôi đồ uống không đá, cảm ơn.", mean: "Dryck utan is, tack."),
    ]

    static let menu: [MessageData.Spot] = [
        .init(x: 215, y: 163, w: 564, h: 54, text: "Nudelsoppa med tunt skivat nötkött", namn: "Phở bò tái", pris: 65000, kr: 23),
        .init(x: 210, y: 203, w: 572, h: 52, text: "Mild nudelsoppa med kyckling", namn: "Phở gà", pris: 60000, kr: 22),
        .init(x: 206, y: 245, w: 580, h: 49, text: "Grillat fläsk, risnudlar och söt lag", namn: "Bún chả Hà Nội", pris: 70000, kr: 25),
        .init(x: 201, y: 288, w: 588, h: 47, text: "Stark nudelsoppa med nöt och fläsk", namn: "Bún bò Huế (cay)", pris: 75000, kr: 27),
        .init(x: 196, y: 332, w: 597, h: 45, text: "Wokad kyckling med citrongräs och chili", namn: "Gà xào sả ớt", pris: 95000, kr: 34),
        .init(x: 191, y: 378, w: 606, h: 42, text: "Fisk kokt i kola i lergryta", namn: "Cá kho tộ", pris: 120000, kr: 43),
        .init(x: 186, y: 425, w: 615, h: 39, text: "Vattenspenat med vitlök", namn: "Rau muống xào tỏi", pris: 45000, kr: 16),
        .init(x: 181, y: 474, w: 624, h: 36, text: "Friterad tofu med citrongräs", namn: "Đậu hũ chiên sả", pris: 50000, kr: 18),
        .init(x: 175, y: 524, w: 634, h: 33, text: "Friterade vårrullar, fyra stycken", namn: "Nem rán (4 cái)", pris: 55000, kr: 20),
        .init(x: 170, y: 575, w: 644, h: 34, text: "Färska rullar med räkor", namn: "Gỏi cuốn tôm", pris: 60000, kr: 22),
        .init(x: 164, y: 624, w: 654, h: 39, text: "Kokt ris", namn: "Cơm trắng", pris: 10000, kr: 4),
        .init(x: 158, y: 674, w: 665, h: 46, text: "Lokal lager", namn: "Bia Hà Nội", pris: 25000, kr: 9),
        .init(x: 152, y: 726, w: 676, h: 52, text: "Iste", namn: "Trà đá", pris: 5000, kr: 2),
        .init(x: 145, y: 780, w: 688, h: 59, text: "Iskaffe med söt mjölk", namn: "Cà phê sữa đá", pris: 35000, kr: 13),
    ]

    /// Det språkmodellen i telefonen kunde ha svarat. Den finns inte i simulatorn.
    @MainActor static func phone(_ question: String, _ write: @MainActor (String) -> Void) async -> String? {
        let words = question.lowercased()
        guard words.contains("hotell") || words.contains("bor") || words.contains("kostar") else { return nil }
        let text = words.contains("kostar") ? "450 000 dong är ungefär 182 kr."
            : "Khách sạn Hoa Sen, 12 Phố Ví Dụ i Hoàn Kiếm. Adressen ligger på ett kort också, om du ska visa den för chauffören."
        try? await Task.sleep(for: .milliseconds(2600))
        var said = ""
        for word in text.split(separator: " ") {
            guard !Task.isCancelled else { return nil }
            said += (said.isEmpty ? "" : " ") + word
            write(said)
            try? await Task.sleep(for: .milliseconds(70))
        }
        return text
    }

    static let menuText = "En vanlig matbar i Hanoi, och **Bún chả** är det säkra kortet här."
    static let menuMore = "Priserna är i tusental dong. Räkna med ungefär 60 kr för två rätter och varsin öl. Grönsakerna är sköljda i kranvatten, så ta hellre de wokade."

    /// Frågar man vad som inte är starkt ringas två rader in.
    static func mild(_ bild: String?) -> MessageData {
        var data = MessageData()
        data.bild = bild
        data.spots = menu.filter { ["Phở gà", "Bún chả Hà Nội"].contains($0.namn) }.map { spot in
            var spot = spot
            spot.tips = true
            return spot
        }
        data.order = .init(text: "Cho tôi xin {}, không cay. Cảm ơn!", valuta: "₫")
        return data
    }

    static func evening(_ now: Double) -> MessageData {
        var data = MessageData()
        data.title = "Löv, is och en meny"
        data.sidor = [
            .init(bild: "/api/files/horisont-lov.jpg", at: now - 9 * 3_600_000, text: "Bladet du hittade vid kaffet. Nätet är vattenledningar, och går en gren av hittar vattnet en annan väg."),
            .init(bild: "/api/files/horisont-frost.jpg", at: now - 6 * 3_600_000, text: "Is på fönstret till rummet. Den växer i samma mönster som bladet, fast ingen har bett den."),
            .init(bild: "/api/files/prov-meny.jpg", at: now - 2 * 3_600_000, text: "Middagen. Du tog Bún chả och ångrade ingenting."),
        ]
        return data
    }
}
