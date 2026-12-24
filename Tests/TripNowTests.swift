import XCTest
@testable import Stamma

final class TripNowTests: XCTestCase {
    private let hour = 3_600_000.0
    private let now = 1_800_000_000_000.0
    private func flight(_ from: Double, _ to: Double, _ city: String, _ zone: String) -> Flight {
        Flight(id: city, fran: .init(kod: "XXX", ort: "Här", zon: "Europe/Stockholm"), till: .init(kod: "YYY", ort: city, zon: zone), lyfter: now + from * hour, landar: now + to * hour)
    }

    /// Widgeten följer med: nedräkning, luften, bytet, platsen och hem igen.
    func testPhases() {
        let first = flight(10, 20, "Bangkok", "Asia/Bangkok"), second = flight(23, 25, "Hanoi", "Asia/Ho_Chi_Minh"), back = flight(500, 515, "Stockholm", "Europe/Stockholm")
        let trip = TripNow(flights: [back, second, first])
        func phase(_ hours: Double) -> TripNow.Phase { trip.phase(at: now + hours * hour) }
        XCTAssertEqual(phase(0), .before(first))
        XCTAssertEqual(phase(10), .air(first), "Lyfter precis nu")
        XCTAssertEqual(phase(476), .before(back), "Precis ett dygn kvar")
        XCTAssertEqual(phase(12), .air(first))
        XCTAssertEqual(phase(21), .before(second), "Bytet")
        XCTAssertEqual(phase(24), .air(second))
        guard case .there(let spot, let next) = phase(100) else { return XCTFail("Inte på plats") }
        XCTAssertEqual(spot.city, "Hanoi")
        XCTAssertEqual(next, back)
        XCTAssertEqual(phase(490), .before(back))
        XCTAssertEqual(phase(516), .none)
        XCTAssertEqual(TripNow().phase(at: now), .none)
    }

    func testStampWithoutTicket() {
        let spot = TripNow.Spot(city: "Vietnam", zone: "Asia/Ho_Chi_Minh", at: now)
        XCTAssertEqual(TripNow(spot: spot).phase(at: now + hour), .there(spot, next: nil))
        XCTAssertEqual(TripNow(spot: spot).phase(at: now + 100 * 24 * hour), .none)
    }

    func testMomentsAndSum() {
        let start = Date(timeIntervalSince1970: now / 1000)
        let trip = TripNow(flights: [flight(1, 3, "Hanoi", "Asia/Ho_Chi_Minh")], costs: [.init(dag: TripNow.day(start), sek: 40), .init(dag: TripNow.day(start), sek: 2.5), .init(dag: "2026-12-01", sek: 900)])
        let dates = trip.moments(from: start)
        XCTAssertEqual(dates.first, start)
        XCTAssertEqual(dates, dates.sorted())
        XCTAssertTrue(dates.contains(trip.flights[0].takeoff) && dates.contains(trip.flights[0].landing))
        XCTAssertLessThanOrEqual(dates.count, 150)
        XCTAssertEqual(trip.spent(on: start), 42.5)
        XCTAssertEqual(try JSONDecoder().decode(TripNow.self, from: JSONEncoder().encode(trip)), trip)
    }
}
