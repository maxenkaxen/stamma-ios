import SwiftUI
import XCTest
@testable import Stamma

final class PhoneMindTests: XCTestCase {
    private let now = 1_798_000_000_000.0

    private var stock: Stock {
        var stock = Stock(name: "Kim")
        stock.now = now
        stock.docs = [Doc(id: "rom.plan", threadId: "rom", title: "Rom i februari", icon: "plan", text: DemoText.rome, updatedAt: now - 86_400_000, editing: false, version: 1)]
        stock.cards = [HandCard(id: HandCard.hotel, kind: "plats", lang: "vi", title: "Hotellet", mean: "Kör mig till det här hotellet, tack.",
                                name: "Khách sạn Hoa Sen", text: "12 Phố Ví Dụ\nHoàn Kiếm, Hà Nội")]
        stock.memory = [Memory(id: "m1", text: "Är allergisk mot jordnötter")]
        stock.messages = [
            Message(id: "1", threadId: "allt", role: "me", at: now - 5_000_000, text: "När går flyget till Hanoi?"),
            Message(id: "2", threadId: "allt", role: "ai", at: now - 4_900_000, text: "Planet lyfter **07:05** från terminal 5, gate öppnar 06:20."),
            Message(id: "3", threadId: "allt", role: "ai", at: now - 4_000_000, text: "Jag har bokat klippningen till torsdag."),
        ]
        stock.slots = [CalendarLink.Slot(title: "Middag hos farmor", start: now + 5 * 3_600_000, end: now + 8 * 3_600_000, allDay: false, place: "Exempelgatan 1")]
        stock.rates = Rates(at: now, rates: ["VND": 2475, "EUR": 0.0905, "USD": 0.106])
        stock.local = "VND"
        return stock
    }

    func testFindsWhatBelongsToTheQuestion() {
        XCTAssert(stock.notes(for: "Vad var adressen till hotellet?").first?.text.contains("12 Phố Ví Dụ") == true)
        // Svaret, inte min egen fråga.
        XCTAssert(stock.notes(for: "Vilken tid går flyget?").first?.text.contains("07:05") == true, stock.notes(for: "Vilken tid går flyget?").first?.text ?? "inget")
        XCTAssert(stock.notes(for: "Vilken tid var det på Vatikanmuseerna?").prefix(2).contains { $0.text.contains("08:30") })
        XCTAssert(stock.notes(for: "Vad är jag allergisk mot?").first?.text.contains("jordnötter") == true)
        XCTAssert(stock.notes(for: "Vad gör jag i kväll?").first?.text.contains("Middag hos farmor") == true)
        XCTAssertNil(Recall.quote(stock.notes(for: "Hur långt är det till månen?")))
        XCTAssertEqual(stock.notes(for: ""), [])
    }

    func testCountsMoneyItself() {
        XCTAssertEqual(stock.sums(in: "Hur mycket är 450k i kronor?").count, 1)
        XCTAssert(stock.notes(for: "Hon vill ha 450k, är det dyrt?").first?.text.contains("≈") == true)
        XCTAssertEqual(stock.sums(in: "Vi blir 4 personer klockan 19"), [])
    }

    func testWords() {
        XCTAssertEqual(Recall.terms("Vad är adressen till hotellet på Hàng Đào?"), ["adressen", "hotellet", "hang", "dao"])
        XCTAssertGreaterThan(Recall.likeness("flyget", "flyg"), 0.8)
        XCTAssertEqual(Recall.likeness("bil", "bild"), 0)
        XCTAssertEqual(Recall.likeness("tand", "tandlakare"), 0.6)
        XCTAssertEqual(Recall.likeness("packa", "packlista"), 0.5)
        XCTAssertEqual(Recall.likeness("flygbiljett", "flyga"), 0.5)
        XCTAssertFalse(PhoneMind.worth("Tack!"))
        XCTAssertFalse(PhoneMind.worth("ok då"))
        XCTAssertTrue(PhoneMind.worth("Var bor vi?"))
        XCTAssertTrue(PhoneMind.worth("skriv upp mjölk och bröd"))
    }

    func testPiecesKeepTheirHeading() {
        let pieces = Recall.pieces(DemoText.rome)
        XCTAssert(pieces.contains { $0.hasPrefix("Fredag: 08:30, Vatikanmuseerna") }, pieces.joined(separator: "\n"))
        XCTAssert(pieces.allSatisfy { $0.count < 420 && !$0.contains(":::") })
        let long = Recall.pieces(String(repeating: "En ganska lång mening om ingenting alls. ", count: 60))
        XCTAssertGreaterThan(long.count, 5)
        XCTAssert(long.allSatisfy { $0.count <= 362 })
        XCTAssertEqual(Recall.pieces(String(repeating: "x", count: 900)).map(\.count), [360, 360, 180])
        XCTAssertEqual(Recall.fit([.init("aaaa"), .init(String(repeating: "b", count: 90)), .init("cc")], 14).map(\.text), ["aaaa", "cc"])
    }

    /// Med mycket sparat får det inte märkas.
    func testQuickWithALotSaved() {
        var stock = stock
        stock.messages = (0..<4000).map { Message(id: "\($0)", threadId: "allt", role: $0 % 2 == 0 ? "me" : "ai", at: now - Double($0) * 60_000,
                                                  text: "Meddelande nummer \($0) om resan, maten och vädret i stad \($0 % 97), och lite till för längdens skull.") }
        let start = Date()
        _ = stock.notes(for: "Vad sa du om maten i stad 12 och vädret där?")
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    }

    func testClockAtHome() {
        XCTAssertEqual(PhoneMind.home(now, here: TimeZone(identifier: "Europe/Stockholm")!), "")
        XCTAssert(PhoneMind.home(now, here: TimeZone(identifier: "Asia/Ho_Chi_Minh")!).hasSuffix(" i Sverige"))
        XCTAssertEqual(PhoneMind.clean("  Duet: Hej "), "Hej")
    }

    func testAnswerFollowsTheMessage() throws {
        var item = Outgoing(id: "c1", thread: "allt", at: 1, draft: Draft(text: "Var bor vi?"))
        XCTAssertNil(item.body["telefon"])
        item.telefon = "På Hoa Sen."
        XCTAssertEqual(item.body["telefon"] as? String, "På Hoa Sen.")
        XCTAssertEqual(item.message.data.telefon, "På Hoa Sen.")
        XCTAssertEqual(try JSONDecoder().decode(Outgoing.self, from: JSONEncoder().encode(item)), item)
    }

    func testRenewalReplies() throws {
        func reply(_ text: String) throws -> Renewal.Reply { try Renewal.reply(Data(text.utf8)) }
        let state = #"{"finns":true,"inloggad":true,"parkopplad":true,"till":1798725527000,"nar":1798120737373,"version":"15.57","arbetar":false,"steg":null,"fel":null,"sort":null}"#
        guard case .state(let renewal) = try reply(state) else { return XCTFail("läget") }
        XCTAssertTrue(renewal.ready)
        XCTAssertEqual(renewal.till, 1_798_725_527_000)
        // Ett fält som ser konstigt ut stoppar inte resten.
        guard case .state(let odd) = try reply(#"{"finns":true,"inloggad":null,"till":"snart"}"#) else { return XCTFail("det konstiga") }
        XCTAssertEqual(odd, Renewal(finns: true))
        guard case .step(let step) = try reply(#"{"steg":"kod","sort":"enhet","nummer":[{"id":2,"slut":"07"}],"text":"Koden är fel."}"#) else { return XCTFail("koden") }
        XCTAssertEqual(step.nummer, [.init(id: 2, slut: "07")])
        XCTAssertEqual(try reply(#"{"steg":"klar"}"#), .done)
        XCTAssertEqual(Renewal.days(to: now + 6.2 * 86_400_000, now: now), 7)
        XCTAssertEqual(Renewal.left(now + 0.5 * 86_400_000, now: now), "1 dag kvar")
        XCTAssertEqual(Renewal.left(now - 1, now: now), "")
    }

    func testHandLineStaysAroundTheBubble() {
        for size in [CGSize(width: 312, height: 90), CGSize(width: 60, height: 42), CGSize(width: 200, height: 400)] {
            let box = PenLine().path(in: CGRect(origin: .zero, size: size)).boundingRect
            XCTAssert(CGRect(origin: .zero, size: size).insetBy(dx: -4, dy: -4).contains(box), "\(box) i \(size)")
            XCTAssertGreaterThan(box.width, size.width - 12)
        }
        XCTAssert(PenLine().path(in: .zero).isEmpty)
    }
}
