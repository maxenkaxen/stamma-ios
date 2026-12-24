import XCTest
@testable import Stamma

final class PurseTests: XCTestCase {
    private let rates = Rates(at: 0, rates: ["VND": 2500, "EUR": 0.09])

    func testReadsWhatOneWrites() throws {
        let table: [(line: String, local: String?, amount: Double, code: String, text: String, sort: String)] = [
            ("450k middag", "VND", 450_000, "VND", "Middag", "mat"),
            ("middag 450 000", "VND", 450_000, "VND", "Middag", "mat"),
            ("Middag på Hàng Mành 450.000", "VND", 450_000, "VND", "Middag på Hàng Mành", "mat"),
            ("taxi 120 kr", "VND", 120, "SEK", "Taxi", "resa"),
            ("2 öl 90k", "VND", 90_000, "VND", "2 öl", "mat"),
            ("90k x 2 öl", "VND", 180_000, "VND", "Öl", "mat"),
            ("50 kaffe", "VND", 50_000, "VND", "Kaffe", "mat"),
            ("hotell 3 nätter 1 200 000", "VND", 1_200_000, "VND", "Hotell 3 nätter", "boende"),
            ("skoter 1,2 milj", "VND", 1_200_000, "VND", "Skoter", "resa"),
            ("20 euro lunch", "VND", 20, "EUR", "Lunch", "mat"),
            ("120", nil, 120, "SEK", "", "annat"),
            ("85 kr fika", nil, 85, "SEK", "Fika", "mat"),
            ("300k", "VND", 300_000, "VND", "", "annat"),
        ]
        for row in table {
            let spend = try XCTUnwrap(Spend.read(row.line, rates: rates, local: row.local), row.line)
            XCTAssertEqual(spend.belopp, row.amount, row.line)
            XCTAssertEqual(spend.valuta, row.code, row.line)
            XCTAssertEqual(spend.text, row.text, row.line)
            XCTAssertEqual(spend.sort, row.sort, row.line)
        }
        XCTAssertEqual(Spend.read("450k middag", rates: rates, local: "VND")?.sek, 180)
        XCTAssertNil(Spend.read("450k middag", rates: nil, local: "VND")?.sek)
        for line in ["", "middag", "tack för maten", "-"] { XCTAssertNil(Spend.read(line, rates: rates, local: "VND"), line) }
    }

    /// Raden som kommer tillbaka när man vill ändra betyder samma sak.
    func testLineReadsBack() throws {
        for line in ["450k middag", "taxi 120 kr", "20 euro lunch", "1 250 000 dong skoter i 2 dagar", "hotell 1234,56 kr", "1 234 567,89 dong väska"] {
            let first = try XCTUnwrap(Spend.read(line, rates: rates, local: "VND"))
            let again = try XCTUnwrap(Spend.read(first.line, rates: rates, local: "VND"), first.line)
            XCTAssertEqual(again.belopp, first.belopp, first.line)
            XCTAssertEqual(again.valuta, first.valuta, first.line)
            XCTAssertEqual(again.text, first.text, first.line)
        }
    }

    /// Ändrar man namnet på ett köp är det samma köp, samma dag och samma kurs.
    func testEditingKeepsTheRateAndTheDay() throws {
        let old = Spend(id: "a", belopp: 450_000, valuta: "VND", sek: 180, text: "Middag", sort: "mat", at: 1000, dag: "2026-12-26")
        let later = Rates(at: 0, rates: ["VND": 3000])
        let named = try XCTUnwrap(Spend.read("450k middag på Hàng Mành", rates: later, local: "VND")).replacing(old)
        XCTAssertEqual(named, Spend(id: "a", belopp: 450_000, valuta: "VND", sek: 180, text: "Middag på Hàng Mành", sort: "mat", at: 1000, dag: "2026-12-26"))
        let less = try XCTUnwrap(Spend.read("45k middag", rates: later, local: "VND")).replacing(old)
        XCTAssertEqual([less.belopp, less.sek, less.at], [45_000, 15, 1000])
        XCTAssertEqual(less.day, "2026-12-26")
    }

    /// Dagen är den där köpet gjordes, och förra resan räknas inte med i summan.
    func testDayOfPurchaseAndNewTrip() {
        let day = 86_400_000.0, now = Clock.now
        func spend(_ id: String, _ kronor: Double, _ at: Double, _ dag: String) -> Spend {
            Spend(id: id, belopp: kronor, valuta: "SEK", sek: kronor, text: "", sort: "annat", at: at, dag: dag)
        }
        let purse = Purse([spend("a", 100, now - 60_000, "2026-12-26"), spend("b", 40, now, "2026-12-27"), spend("förra", 900, now - 200 * day, "2026-06-01")])
        XCTAssertEqual(purse.days.map(\.id), ["2026-12-27", "2026-12-26", "2026-06-01"])
        XCTAssertEqual(purse.total, 140)
        XCTAssertEqual(TripNow.day(Date(timeIntervalSince1970: Purse.noon("2026-12-26") / 1000)), "2026-12-26")
        XCTAssertEqual(purse.bars(3, now: Purse.noon("2026-12-28")).map(\.sum), [100, 40, 0])
    }

    /// Köer från en äldre version av appen går att läsa, och nyckeln är densamma när den skickas om.
    func testQueuedChangesKeepTheirKey() throws {
        let old = try JSONDecoder().decode(PurseChange.self, from: Data(#"{"id":"a"}"#.utf8))
        XCTAssertFalse(old.key.isEmpty)
        let again = try JSONDecoder().decode(PurseChange.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(again, old)
    }

    func testDaysAndBars() {
        let day = 86_400_000.0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let noon = calendar.startOfDay(for: Date()).timeIntervalSince1970 * 1000 + 12 * 3_600_000
        func spend(_ id: String, _ kronor: Double, _ back: Double) -> Spend {
            Spend(id: id, belopp: kronor, valuta: "SEK", sek: kronor, text: "", sort: "annat", at: noon - back * day)
        }
        let purse = Purse([spend("a", 100, 3), spend("b", 40, 0), spend("c", 60, 0)])
        XCTAssertEqual(purse.total, 200)
        XCTAssertEqual(purse.days.map(\.total), [100, 100])
        XCTAssertEqual(purse.days.first?.spends.count, 2)
        // Dagar utan köp syns som noll, men inte dagarna före resan.
        XCTAssertEqual(purse.bars(7, now: noon).map(\.sum), [100, 0, 0, 100])
        XCTAssertEqual(purse.bars(2, now: noon).map(\.sum), [0, 100])
        XCTAssertTrue(Purse([]).bars(7).isEmpty)
    }

    func testPhoneKnowsTheSumsWithoutNetwork() throws {
        var stock = Stock(name: "Kim")
        stock.spends = [Spend(id: "a", belopp: 450_000, valuta: "VND", sek: 180, text: "Middag", sort: "mat", at: Clock.now),
                        Spend(id: "b", belopp: 100_000, valuta: "VND", sek: 40, text: "Taxi", sort: "resa", at: Clock.now)]
        let best = try XCTUnwrap(stock.notes(for: "Hur mycket pengar har jag gjort av med?").first)
        XCTAssertTrue(best.text.contains("220 kr"), best.text)
    }

    /// Nödnummer och de vanligaste orden finns i telefonen, för landet man är på väg till.
    func testPhoneKnowsTheCountryWithoutNetwork() throws {
        var stock = Stock(name: "Kim")
        stock.flights = [Flight(id: "ut", fran: .init(kod: "ARN", ort: "Stockholm", zon: "Europe/Stockholm"), till: .init(kod: "HAN", ort: "Hanoi", zon: "Asia/Ho_Chi_Minh"),
                                lyfter: Clock.now - 5 * 3_600_000, landar: Clock.now - 3_600_000)]
        for (question, answer) in [("Hur säger man tack i Vietnam?", "Cảm ơn"), ("Vad har ambassaden för telefon?", "+84 24 372 604 00")] { // hemlighetskoll:ok ambassadens växel
            let found = stock.notes(for: question).prefix(4).map(\.text)
            XCTAssertTrue(found.contains { $0.contains(answer) }, question + " gav " + found.joined(separator: " | "))
        }
    }

    /// Nödnumret kommer från listan, för rätt land, utan språkmodell.
    func testEmergencyNumbers() throws {
        var stock = Stock(name: "Kim")
        func flown(_ city: String, _ zone: String, _ hours: Double) -> Flight {
            Flight(id: city, fran: .init(kod: "AAA", ort: "Doha", zon: "Asia/Qatar"), till: .init(kod: "BBB", ort: city, zon: zone), lyfter: Clock.now - (hours + 6) * 3_600_000, landar: Clock.now - hours * 3_600_000)
        }
        func ask(_ question: String) -> String { stock.alarm(for: question) ?? "" }
        stock.here = "Asia/Ho_Chi_Minh"
        XCTAssertTrue(ask("Vad är nödnumret?").contains("I Vietnam: ambulans 115, polis 113, brandkår 114."))
        XCTAssertFalse(ask("Vad är nödnumret?").contains("Thailand"))
        XCTAssertTrue(ask("ambulans").contains("115"))
        XCTAssertTrue(ask("Hur ringer man polisen i Thailand?").hasPrefix("I Thailand: ambulans 1669, polis 191, brandkår 199."))
        XCTAssertTrue(ask("Vad är nödnumret i Sverige?").hasPrefix("I Sverige: 112"))
        // Klockan har inte bytt än, eller står på grannlandet: då står båda länderna där med namn.
        stock.flights = [flown("Hanoi", "Asia/Ho_Chi_Minh", 1)]
        stock.here = "Europe/Stockholm"
        XCTAssertTrue(ask("Vad är nödnumret?").hasPrefix("I Vietnam: ambulans 115, polis 113, brandkår 114. I Sverige: 112"))
        stock.here = "Asia/Bangkok"
        XCTAssertTrue(ask("Vad är nödnumret?").contains("I Vietnam: ambulans 115") && ask("Vad är nödnumret?").contains("I Thailand: ambulans 1669"))
        // Hemma igen, och ett land som inte finns i listan.
        stock.flights = [flown("Hanoi", "Asia/Ho_Chi_Minh", 300), flown("Stockholm", "Europe/Stockholm", 2)]
        stock.here = "Europe/Stockholm"
        XCTAssertTrue(ask("Vad är nödnumret?").hasPrefix("I Sverige: 112"))
        stock.here = "Asia/Qatar"
        XCTAssertFalse(ask("Vad är nödnumret?").contains("115"))
        XCTAssertTrue(ask("Vad är nödnumret?").contains("sidoknappen"))
        for calm in ["Vad är 112 kr i dong?", "Vad kostar en taxi?", "Polisen var trevlig"] { XCTAssertNil(stock.alarm(for: calm), calm) }
        XCTAssertTrue(PhoneMind.worth("Ambulans"))
    }

    // MARK: Framme

    private let hour = 3_600_000.0
    private let now = 1_800_000_000_000.0
    private func port(_ city: String, _ zone: String) -> Flight.Port { .init(kod: "XXX", ort: city, zon: zone) }
    private func flight(_ from: Double, _ to: Double, _ city: String, _ zone: String) -> Flight {
        Flight(id: city, nr: "", fran: port("Stockholm", "Europe/Stockholm"), till: port(city, zone), lyfter: now + from * hour, landar: now + to * hour)
    }

    func testStampFallsOnceWhenYouAreThere() throws {
        let vietnam = "Asia/Ho_Chi_Minh"
        let first = flight(-16, -5, "Bangkok", "Asia/Bangkok"), last = flight(-3, -1, "Hanoi", vietnam)
        let found = try XCTUnwrap(Arrival.due(zone: vietnam, flights: [first, last], stamps: [], now: now))
        XCTAssertEqual(found.city, "Hanoi")
        XCTAssertEqual(found.land, "Vietnam")
        XCTAssertNil(Arrival.due(zone: vietnam, flights: [first, last], stamps: [found], now: now + hour), "En stämpel per plats")
        XCTAssertNil(Arrival.due(zone: vietnam, flights: [first, last], stamps: [found], now: now + 200 * hour))
        // Man byter plan, eller sitter i det.
        XCTAssertNil(Arrival.due(zone: "Asia/Bangkok", flights: [flight(-12, -1, "Bangkok", "Asia/Bangkok"), flight(2, 4, "Hanoi", vietnam)], stamps: [], now: now))
        XCTAssertNil(Arrival.due(zone: "Asia/Bangkok", flights: [flight(-1, 4, "Hanoi", vietnam)], stamps: [], now: now))
        // Ett byte på 23 timmar är fortfarande ett byte.
        let night = [flight(-34, -22, "Bangkok", "Asia/Bangkok"), flight(1, 3, "Hanoi", vietnam)]
        XCTAssertNil(Arrival.due(zone: "Asia/Bangkok", flights: night, stamps: [], now: now))
        // Hemma igen.
        XCTAssertNil(Arrival.due(zone: "Europe/Stockholm", flights: [flight(-12, -1, "Stockholm", "Europe/Stockholm")], stamps: [found], now: now))
    }

    func testStampWithoutTicket() throws {
        let found = try XCTUnwrap(Arrival.due(zone: "Asia/Ho_Chi_Minh", flights: [], stamps: [], now: now))
        XCTAssertEqual(found.city, "Vietnam")
        XCTAssertNil(Arrival.due(zone: "Asia/Saigon", flights: [], stamps: [found], now: now + 48 * hour), "Samma land har två namn på samma tid")
        XCTAssertNotNil(Arrival.due(zone: "Asia/Ho_Chi_Minh", flights: [], stamps: [found], now: now + 100 * 24 * hour), "Nästa resa")
        XCTAssertEqual(Arrival.due(zone: "Asia/Kuala_Lumpur", flights: [], stamps: [found], now: now)?.city, "Kuala Lumpur")
        XCTAssertNil(Arrival.due(zone: "Europe/Stockholm", flights: [], stamps: [], now: now))
        XCTAssertNil(Arrival.due(zone: "GMT", flights: [], stamps: [], now: now))
    }

    func testNumbers() {
        let land = Land.of("Asia/Saigon")
        XCTAssertEqual(land?.name, "Vietnam")
        XCTAssertEqual([land?.police, land?.fire, land?.ambulance], ["113", "114", "115"])
        XCTAssertNil(Land.of("Europe/Stockholm"))
    }
}
