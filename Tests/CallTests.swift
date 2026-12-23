import XCTest
@testable import Stamma

@MainActor
final class CallTests: XCTestCase {
    private func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }

    func testOwnVoiceIsNotThePerson() {
        var echo = Echo()
        echo.spoke("Det finns ett bord för fyra klockan sju. Vill du att jag bokar det?")
        XCTAssertFalse(echo.isPerson(words("ett bord för fyra klockan"), open: true))
        XCTAssertFalse(echo.isPerson(words("bordet fyra"), open: true), "Nästan samma ord räknas inte heller")
        XCTAssertFalse(echo.isPerson(words("hm"), open: false))
        XCTAssertEqual(echo.clean(words("ett bord för fyra ja gärna")), ["ja", "gärna"])
    }

    func testPersonCanInterrupt() {
        var echo = Echo()
        echo.spoke("Det finns ett bord för fyra klockan sju.")
        XCTAssertTrue(echo.isPerson(words("Vänta"), open: true))
        XCTAssertTrue(echo.isPerson(words("ta åtta istället"), open: true))
        XCTAssertTrue(echo.isPerson(words("ta åtta"), open: false))
        XCTAssertFalse(echo.isPerson(words("ta åtta"), open: true), "Med högtalaren på krävs mer")
        echo.spoke("Vänta, jag kollar.")
        XCTAssertFalse(echo.isPerson(words("Vänta"), open: true), "Det sa Duet själv")
    }

    func testWithoutEchoNothingIsRemoved() {
        XCTAssertEqual(Echo().clean(words("boka bordet för fyra")), words("boka bordet för fyra"))
    }

    func testAnswerInPieces() throws {
        let line = CallLine()
        let rows = [#"{"status":"Söker på webben"}"#, #"{}"#, #"{"d":"Hej. "}"#, #"{"d":"Klart!"}"#, #"{"d":"\n"}"#, #"{"lagg_pa":true}"#]
        for row in rows.prefix(2) { line.take(try JSONDecoder().decode(CallRow.self, from: Data(row.utf8))) }
        XCTAssertEqual(line.status, "Söker på webben")
        for row in rows.dropFirst(2) { line.take(try JSONDecoder().decode(CallRow.self, from: Data(row.utf8))) }
        XCTAssertNil(line.status)
        XCTAssertEqual(line.text, "Hej. Klart!\n")
        XCTAssertTrue(line.hangUp)
        XCTAssertFalse(line.done)
        line.take(CallRow(fel: "Något gick fel.", klar: true))
        XCTAssertEqual(line.text, "Hej. Klart!\n\nNågot gick fel.")
        XCTAssertTrue(line.done)
    }

    func testNewsWithAndWithoutCall() throws {
        let plain = try JSONDecoder().decode(News.self, from: Data(#"{"notiser":[],"nu":1}"#.utf8))
        XCTAssertNil(plain.samtal)
        let quiet = try JSONDecoder().decode(News.self, from: Data(#"{"notiser":[],"samtal":null,"nu":1}"#.utf8))
        XCTAssertNil(quiet.samtal)
        let rings = try JSONDecoder().decode(News.self, from: Data(#"{"notiser":[],"samtal":{"id":"a1","trad":"allt","namn":"Allt","lage":"ringer","text":"Dags att vakna","slutar":17}}"#.utf8))
        XCTAssertEqual(rings.samtal?.rings, true)
        XCTAssertEqual(rings.samtal?.text, "Dags att vakna")
        let event = try JSONDecoder().decode(ServerEvent.self, from: Data(#"{"type":"samtal","samtal":{"id":"a1","trad":"allt","namn":"Allt","lage":"pagar","text":"","slutar":null}}"#.utf8))
        XCTAssertEqual(event.samtal?.rings, false)
    }

    func testDemoCallCanBeEnded() async throws {
        let phone = Phone.shared
        phone.dial(demo: true)
        XCTAssertTrue(phone.live)
        XCTAssertTrue(phone.big)
        phone.mute(true)
        XCTAssertTrue(phone.muted)
        phone.hangUp()
        XCTAssertEqual(phone.stage, .ended)
        try await Task.sleep(for: .seconds(1.6))
        XCTAssertFalse(phone.live)
    }
}
