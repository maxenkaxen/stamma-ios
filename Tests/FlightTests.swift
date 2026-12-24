import XCTest
@testable import Stamma

final class FlightTests: XCTestCase {
    private let hour = 3_600_000.0
    private let stockholm = Flight.Port(kod: "ARN", ort: "Stockholm", zon: "Europe/Stockholm")
    private let bangkok = Flight.Port(kod: "BKK", ort: "Bangkok", zon: "Asia/Bangkok")
    private let hanoi = Flight.Port(kod: "HAN", ort: "Hanoi", zon: "Asia/Ho_Chi_Minh")
    private let sweden = TimeZone(identifier: "Europe/Stockholm")!
    /// Lördag 12 december 2026 kl. 14:00 i Stockholm.
    private let up = 1_797_080_400_000.0

    private var long: Flight { Flight(id: "a", nr: "DT 417", fran: stockholm, till: bangkok, lyfter: up, landar: up + 10.5 * hour) }
    private var short: Flight { Flight(id: "b", nr: "DT 88", fran: bangkok, till: hanoi, lyfter: up + 13 * hour, landar: up + 15 * hour) }

    func testClocksFollowTheAirports() {
        XCTAssertEqual(Flight.clock(up, stockholm), "14:00")
        // Halv ett på natten i Sverige är halv sju på morgonen i Bangkok.
        XCTAssertEqual(Flight.clock(up + 10.5 * hour, bangkok), "06:30")
        XCTAssertEqual(Flight.shortDay(up, stockholm), "lör 12 dec")
        XCTAssertEqual(Flight.shortDay(up + 10.5 * hour, bangkok), "sön 13 dec")
        XCTAssertEqual(Flight.day(up, stockholm), "lördag 12 december")
    }

    func testStagesAndProgress() {
        XCTAssertEqual(long.stage(at: up - 1), .before)
        XCTAssertEqual(long.stage(at: up), .air)
        XCTAssertEqual(long.stage(at: up + 10.5 * hour), .landed)
        XCTAssertEqual(long.progress(at: up - hour), 0)
        XCTAssertEqual(long.progress(at: up + 5.25 * hour), 0.5, accuracy: 0.001)
        XCTAssertEqual(long.progress(at: up + 20 * hour), 1)
    }

    func testHeadline() {
        XCTAssertEqual(long.headline(at: up - 3.2 * hour), "Lyfter om 3 tim 12 min")
        XCTAssertEqual(long.headline(at: up - 40 * hour), "Lyfter på lördag 14:00")
        XCTAssertEqual(long.headline(at: up - 200 * hour), "Lyfter lördag 12 december 14:00")
        XCTAssertEqual(long.headline(at: up + 10 * hour), "Landar om 30 min")
        XCTAssertEqual(long.headline(at: up + 11 * hour), "Framme i Bangkok")
        XCTAssertEqual(long.name, "DT 417 till Bangkok")
    }

    func testNightIsWhereYouLand() throws {
        // Natten i Bangkok är 22 till 07, alltså 16 till 01 i Sverige. Planet landar 00:30.
        let night = try XCTUnwrap(long.night)
        XCTAssertEqual(Flight.clock(night.lowerBound, stockholm), "16:00")
        XCTAssertEqual(Flight.clock(night.upperBound, stockholm), "23:50")
        XCTAssertNil(short.night, "En kort flygning på morgonen har ingen natt")
    }

    func testAdvice() {
        let lines = long.advice(at: up - hour, here: sweden)
        XCTAssertEqual(lines, ["Klockan är 19:00 i Bangkok, sex timmar före dig.", "Sov från 16:00 till 23:50 på din klocka, så är du i fas när du landar."])
        // Mitt i natten räknas bara slutet.
        XCTAssertEqual(long.advice(at: up + 5 * hour, here: sweden).last, "Sov till 23:50 på din klocka, så är du i fas när du landar.")
        XCTAssertEqual(long.advice(at: up + 11 * hour, here: sweden), [])
        XCTAssertEqual(Flight.apart(-330), "5 tim 30 min efter")
        XCTAssertEqual(Flight.apart(60), "en timme före")
    }

    func testChangeOfPlane() {
        XCTAssertEqual(short.change(after: long), "2 tim 30 min")
        XCTAssertNil(long.change(after: short))
    }

    func testWhatTheLockScreenShows() throws {
        let trip = [long, short]
        XCTAssertNil(FlightWatch.due(trip, at: up - 7 * hour))
        let before = try XCTUnwrap(FlightWatch.due(trip, at: up - 2 * hour))
        XCTAssertEqual(before.flight.id, "a")
        XCTAssertEqual(before.stage, .before)
        XCTAssertEqual(before.next?.id, "b")
        XCTAssertEqual(before.turns, long.takeoff)
        // I flygläge går bilden vidare av sig själv.
        XCTAssertEqual(before.shown(stale: false), .before)
        XCTAssertEqual(before.shown(stale: true), .air)
        let air = try XCTUnwrap(FlightWatch.due(trip, at: up + hour))
        XCTAssertEqual(air.stage, .air)
        XCTAssertEqual(air.shown(stale: true), .landed)
        // Har man landat gäller nästa plan direkt.
        XCTAssertEqual(FlightWatch.due(trip, at: up + 10.6 * hour)?.flight.id, "b")
        XCTAssertEqual(FlightWatch.due(trip, at: up + 15.5 * hour)?.stage, .landed)
        XCTAssertNil(FlightWatch.due(trip, at: up + 16 * hour))
        XCTAssertEqual(FlightWatch.turn(trip, after: up - hour), up)
    }

    /// Det som får plats i en aktivitet är fyra kilobyte.
    func testActivityIsSmall() throws {
        let state = try XCTUnwrap(FlightWatch.due([long, short], at: up))
        XCTAssertLessThan(try JSONEncoder().encode(state).count, 2_000)
    }

    func testBrokenFlightIsSkipped() throws {
        let text = """
        [{"id":"x"},{"id":"a","nr":"DT 1","fran":{"kod":"ARN","ort":"Stockholm","zon":"Europe/Stockholm"},"till":{"kod":"BKK","ort":"Bangkok","zon":"Asia/Bangkok"},"lyfter":1,"landar":2,"gate":null,"threadId":"allt"}]
        """
        let list = try JSONDecoder().decode(Loose<Flight>.self, from: Data(text.utf8)).items
        XCTAssertEqual(list.map(\.id), ["a"])
        XCTAssertEqual(list.first?.gate, "")
        XCTAssertEqual(list.first?.threadId, "allt")
    }

    func testPhoneKnowsTheFlightWithoutNetwork() throws {
        var stock = Stock(name: "Kim")
        stock.flights = [Flight(id: "a", nr: "DT 417", fran: stockholm, till: bangkok, lyfter: up, landar: up + 10.5 * hour, terminal: "5", gate: "F62")]
        let best = try XCTUnwrap(stock.notes(for: "När lyfter flyget?").first)
        XCTAssertTrue(best.text.contains("lördag 12 december kl. 14:00"), best.text)
        XCTAssertTrue(try XCTUnwrap(stock.notes(for: "Vilken gate är det?").first).text.contains("gate F62"))
    }

    /// Figuren står på bågen, och bågen går från kant till kant.
    func testArc() {
        XCTAssertEqual(FlightArc.point(0, 360).x, 40)
        XCTAssertEqual(FlightArc.point(1, 360).x, 320)
        XCTAssertLessThan(FlightArc.point(0.5, 360).y, FlightArc.point(0, 360).y - 60)
        XCTAssertLessThan(FlightArc.slope(0.1, 360), 0)
        XCTAssertEqual(FlightArc.slope(0.5, 360), 0, accuracy: 0.01)
    }
}
