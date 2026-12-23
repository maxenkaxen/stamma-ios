import AVFoundation
import CoreLocation
import Speech
import Translation
import XCTest
@testable import Stamma

@MainActor
final class InterpreterTests: XCTestCase {
    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<200 where !ready() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssert(ready())
    }

    func testBothSidesHearTheirOwnLanguage() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        tolk.say("  Vad kostar det?  ")
        XCTAssertFalse(tolk.press(.them), "Medan orden översätts ska ett tryck inte avbryta")
        try await wait { tolk.lines.count == 1 }
        XCTAssertEqual(tolk.lines[0].text(for: .me), "Vad kostar det?")
        XCTAssertEqual(tolk.lines[0].text(for: .them), "Cái này bao nhiêu tiền ạ?")
        try await wait { tolk.mode == .idle }
        XCTAssert(tolk.press(.them))
        try await wait { tolk.lines.count == 2 }
        XCTAssertEqual(tolk.lines[1].text(for: .me), "Två iskaffe med mjölk blir 50 000 dong.")
        tolk.halt()
        XCTAssertEqual(tolk.mode, .idle)
    }

    func testWordsAreKeptWhenTheNetIsGone() async throws {
        let lost = Server(base: try XCTUnwrap(URL(string: "https://127.0.0.1:9")), token: "x")
        let tolk = Interpreter(lost, quiet: true)
        tolk.say("Var ligger stationen?")
        try await wait { tolk.unsent != nil }
        XCTAssertEqual(tolk.unsent, .init(text: "Var ligger stationen?", from: .me))
        XCTAssertEqual(tolk.note, "Jag når inte servern just nu.")
        XCTAssertEqual(tolk.mode, .idle)
        tolk.again()
        XCTAssertNil(tolk.unsent)
        try await wait { tolk.unsent != nil }
        XCTAssert(tolk.lines.isEmpty)
    }

    func testLanguages() async {
        XCTAssertEqual(Set(Tongue.all.map(\.id)).count, Tongue.all.count)
        let ears = Set(SFSpeechRecognizer.supportedLocales().map { $0.identifier(.bcp47) })
        let voices = Set(AVSpeechSynthesisVoice.speechVoices().map(\.language))
        let own = await LanguageAvailability().supportedLanguages.map { $0.minimalIdentifier }.sorted()
        for tongue in Tongue.all + [.swedish] {
            print("FELSÖK språk", tongue.locale, "hör:", ears.contains(tongue.locale), "röst:", voices.contains(tongue.locale), "utan nät:", own.contains(tongue.id))
        }
        print("FELSÖK Apples översättning", own.joined(separator: " "))
    }
}

final class PlaceTests: XCTestCase {
    func testWords() {
        let spot = CLLocationCoordinate2D(latitude: 41.8895, longitude: 12.4668)
        XCTAssertEqual(PlaceFinder.sentence("Via Garibaldi 12, Rom", spot), "Jag är vid Via Garibaldi 12, Rom (41.88950, 12.46680). ")
        XCTAssertEqual(PlaceFinder.sentence(nil, spot), "Jag är här: 41.88950, 12.46680. ")
    }
}
