import AVFoundation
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

    /// ”Ska jag boka tåget?” ”Boka tåget i morgon.” Bara det som hördes medan Duet pratade kan vara ett eko.
    func testAnswerWithSameWords() {
        var echo = Echo()
        echo.spoke("Ska jag boka tåget?")
        XCTAssertEqual(echo.person(words("boka tåget i morgon"), overlap: 0, open: true), words("boka tåget i morgon"))
        XCTAssertEqual(echo.person(words("ska jag boka tåget ja tack"), overlap: 4, open: true), ["ja", "tack"])
        XCTAssertEqual(echo.person(words("bokar tågen ja tack"), overlap: 2, open: true), ["ja", "tack"], "Det som liknar ett eko från högtalaren")
        XCTAssertEqual(echo.person(["ja"], overlap: 1, open: true), ["ja"], "Ett snabbt svar mitt i")
        XCTAssertEqual(echo.person(words("ska jag boka tåget"), overlap: 2, open: true), [], "Resten av ekot kom efteråt")
        XCTAssertEqual(echo.person(words("ska jag boka tåget nej vänta"), overlap: 2, open: true), ["nej", "vänta"])
    }

    /// Rösten ska gå genom samma motor som mikrofonen. Simulatorns ekofilter går mycket långsammare än en telefons, därav de långa gränserna.
    func testVoiceThroughEngine() async throws {
        let audio = CallAudio()
        let mouth = CallMouth(audio)
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat)
        try? AVAudioSession.sharedInstance().setActive(true)
        audio.activation(true)
        let works = await audio.start(rate: CallMouth.rate)
        print("FELSÖK samtalets motor:", works, "röstens takt:", CallMouth.rate)
        guard works else { return }
        let start = Date()
        mouth.say("Hej, det är Duet.")
        mouth.say("Nu går rösten genom motorn.")
        XCTAssertTrue(mouth.busy)
        var heard: [String] = []
        var steps = ""
        while mouth.busy, Date().timeIntervalSince(start) < 60 {
            let new = mouth.started()
            heard += new
            let now = String(format: "%.1f", Date().timeIntervalSince(start))
            if !new.isEmpty { steps += " [\(now): mening]" }
            if steps.count < 900 { steps += " \(now):\(audio.progress.played)/\(audio.progress.asked)" }
            try await Task.sleep(for: .milliseconds(80))
        }
        print("FELSÖK samtalets röst:", heard, "bitar:", audio.progress, "reserv:", mouth.spared, "sekunder:", Date().timeIntervalSince(start))
        print("FELSÖK samtalets takt:", steps)
        XCTAssertEqual(heard, ["Hej, det är Duet.", "Nu går rösten genom motorn."])
        XCTAssertFalse(mouth.busy)
        // Tystnar direkt när man pratar emellan.
        mouth.say("Det här är en lång mening som ska avbrytas långt innan den är färdig, så att den andra får prata.")
        try await Task.sleep(for: .seconds(1))
        mouth.stop()
        XCTAssertFalse(mouth.busy)
        mouth.say("Klart.")
        while mouth.busy, Date().timeIntervalSince(start) < 100 {
            _ = mouth.started()
            try await Task.sleep(for: .milliseconds(80))
        }
        print("FELSÖK samtalets röst igen, reserv:", mouth.spared, "bitar:", audio.progress)
        audio.stop()
    }

    func testLongTextIsDivided() {
        let one = "Det här är en mening som är ungefär femtio tecken. "
        let pieces = CallMouth.pieces(String(repeating: one, count: 14))
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 300 && $0.hasSuffix(".") })
        XCTAssertEqual(pieces.joined(separator: " "), String(repeating: one, count: 14).trimmingCharacters(in: .whitespaces))
        XCTAssertEqual(CallMouth.pieces("Hej! Vi ses kl. 7."), ["Hej! Vi ses kl. 7."])
        XCTAssertEqual(CallMouth.pieces(String(repeating: "a", count: 650)).map(\.count), [300, 300, 50])
    }

    func testSoundFromTheServer() {
        XCTAssertEqual(MuLaw.table[0xff], 0)
        XCTAssertEqual(MuLaw.table[0x7f], 0)
        XCTAssertEqual(MuLaw.table[0x80], 32_124 / 32_768, accuracy: 0.0001)
        XCTAssertEqual(MuLaw.table[0x00], -32_124 / 32_768, accuracy: 0.0001)
    }

    /// Når rösten på servern inte fram tar telefonens egen röst över, och varje mening räknas en gång.
    @MainActor
    func testPhoneVoiceTakesOver() async throws {
        let audio = CallAudio()
        let mouth = CallMouth(audio)
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat)
        try? AVAudioSession.sharedInstance().setActive(true)
        audio.activation(true)
        mouth.cloud = Server(base: URL(string: "https://127.0.0.1:1")!, token: "test")
        guard await audio.start(rate: mouth.rate) else { return }
        let start = Date()
        mouth.say("Hej!")
        mouth.say("Det går bra ändå.")
        var heard: [String] = []
        while mouth.busy, Date().timeIntervalSince(start) < 60 {
            heard += mouth.started()
            try await Task.sleep(for: .milliseconds(80))
        }
        print("FELSÖK reservrösten:", heard, "reserv:", mouth.spared, "bitar:", audio.progress)
        XCTAssertEqual(heard, ["Hej!", "Det går bra ändå."])
        audio.stop()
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
