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
        guard ready() else {
            XCTFail("Tolken kom inte till väntat läge")
            throw ServerError.unreachable
        }
    }

    func testBothSidesHearTheirOwnLanguage() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        tolk.say("  Vad kostar det?  ")
        XCTAssertFalse(tolk.press(.them), "Medan orden översätts ska ett tryck inte avbryta")
        try await wait { tolk.lines.count == 1 }
        XCTAssertEqual(tolk.lines[0].text(for: .me), "Vad kostar det?")
        XCTAssertEqual(tolk.lines[0].text(for: .them), "Cái này bao nhiêu tiền ạ?")
        try await wait { tolk.mode == .idle }
        let tap = UUID()
        XCTAssert(tolk.press(.them, id: tap))
        tolk.release(tap, afterHolding: false)
        try await wait { tolk.lines.count == 2 }
        XCTAssertEqual(tolk.lines[1].text(for: .me), "Två iskaffe med mjölk blir 50 000 dong.")
        tolk.halt()
        XCTAssertEqual(tolk.mode, .idle)
    }

    func testHaltBeforeTheTaskStarts() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        XCTAssert(tolk.press(.me))
        tolk.say("Hej")
        tolk.halt()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(tolk.mode, .idle)
        XCTAssertFalse(tolk.ear.on)
        XCTAssertTrue(tolk.carried.isEmpty)
        XCTAssertTrue(tolk.lines.isEmpty)
        XCTAssertNil(tolk.unsent)
    }

    func testOnlyTheCurrentFingerCanFinish() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        let old = UUID(), current = UUID()
        XCTAssert(tolk.press(.me, id: old))
        try await wait { tolk.mode == .listening(.me) }
        XCTAssert(tolk.press(.them, id: current))
        tolk.release(old, afterHolding: true)
        tolk.cancelPress(old)
        try await wait { tolk.ear.on }
        XCTAssertEqual(tolk.mode, .listening(.them))
        tolk.release(current, afterHolding: true)
        try await wait { tolk.mode == .translating(.them) }
        XCTAssertFalse(tolk.carried.isEmpty)
        tolk.halt()
        XCTAssertFalse(tolk.ear.on)
    }

    func testCancelledGestureAndEarlyRelease() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        let first = UUID(), second = UUID()
        XCTAssert(tolk.press(.me, id: first))
        tolk.release(first, afterHolding: true)
        XCTAssertEqual(tolk.mode, .idle)
        XCTAssert(tolk.press(.me, id: second))
        try await wait { tolk.mode == .listening(.me) }
        tolk.cancelPress(first)
        XCTAssertEqual(tolk.mode, .listening(.me))
        tolk.cancelPress(second)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tolk.mode, .idle)
        XCTAssertTrue(tolk.lines.isEmpty)
        XCTAssertFalse(tolk.ear.on)
    }

    func testShortTapAndStop() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        let tap = UUID()
        XCTAssert(tolk.press(.me, id: tap))
        tolk.release(tap, afterHolding: false)
        try await wait { tolk.ear.on }
        XCTAssertFalse(tolk.press(.me))
        try await wait { tolk.mode == .translating(.me) }
        tolk.halt()
    }

    func testCancelledReplayDoesNotTakeOverTheMicrophone() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        tolk.say("Hej")
        try await wait { tolk.mode == .speaking(.them) }
        tolk.hearAgain(.them)
        XCTAssert(tolk.press(.me))
        try await wait { tolk.ear.on }
        XCTAssertEqual(tolk.mode, .listening(.me))
        XCTAssertEqual(tolk.lines.count, 1)
        tolk.halt()
    }

    func testTooLongForTheServerIsNotCutInTheMiddle() async throws {
        let tolk = Interpreter(Demo(), quiet: true)
        tolk.say(String(repeating: "🙂", count: 1001))
        try await wait { tolk.mode == .idle }
        XCTAssertTrue(tolk.lines.isEmpty)
        XCTAssertEqual(tolk.note, "Skriv eller säg något kortare.")
    }

    func testSlowFailureStartsThePhoneOnlyOnce() async throws {
        var calls = 0
        let result = try await PocketTranslator.first(delay: .milliseconds(5), limit: .seconds(2)) {
            while calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
            throw ServerError.unreachable
        } phone: {
            calls += 1
            try? await Task.sleep(for: .milliseconds(80))
            return "Xin chào"
        }
        XCTAssertTrue(result.own)
        XCTAssertEqual(result.text, "Xin chào")
        XCTAssertEqual(calls, 1)
    }

    func testFastServerNeedsNoPhone() async throws {
        let result = try await PocketTranslator.first {
            "  Xin chào  "
        } phone: {
            XCTFail("Telefonen behövde inte översätta")
            return nil
        }
        XCTAssertFalse(result.own)
        XCTAssertEqual(result.text, "Xin chào")
    }

    func testCancellingStopsBothTranslations() async throws {
        var online = false, local = false
        let pending = Task {
            try await PocketTranslator.first(delay: .milliseconds(5)) {
                online = true
                defer { online = false }
                try await Task.sleep(for: .seconds(10))
                return "sent"
            } phone: {
                local = true
                defer { local = false }
                try? await Task.sleep(for: .seconds(10))
                return "avbrutet"
            }
        }
        try await wait { online && local }
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Ett svar kom efter stopp")
        } catch is CancellationError {}
        try await wait { !online && !local }
    }

    func testOfflineAndNoInstalledLanguage() async throws {
        var calls = 0
        do {
            _ = try await PocketTranslator.first(delay: .seconds(10), limit: .seconds(1)) {
                throw ServerError.unreachable
            } phone: {
                calls += 1
                return nil
            }
            XCTFail("Inget av svaren gick att använda")
        } catch ServerError.unreachable {}
        XCTAssertEqual(calls, 1)
    }

    func testServerCanWinWhileThePhoneIsWorking() async throws {
        var started = false, cancelled = false
        let result = try await PocketTranslator.first(delay: .milliseconds(5), limit: .seconds(2)) {
            while !started { try await Task.sleep(for: .milliseconds(5)) }
            return "från servern"
        } phone: {
            started = true
            do { try await Task.sleep(for: .seconds(5)) } catch { cancelled = true }
            return "från telefonen"
        }
        XCTAssertFalse(result.own)
        XCTAssertEqual(result.text, "från servern")
        try await wait { cancelled }
    }

    func testSilentServerAndPhoneTimeOut() async throws {
        do {
            _ = try await PocketTranslator.first(delay: .milliseconds(5), limit: .milliseconds(75)) {
                try await Task.sleep(for: .seconds(4))
                return "sent"
            } phone: {
                try? await Task.sleep(for: .seconds(4))
                return "också sent"
            }
            XCTFail("Båda svaren skulle ha kommit för sent")
        } catch ServerError.unreachable {}
    }

    func testInterpreterClosesCompetingViews() {
        let store = Store(backend: Demo(), shelf: nil)
        store.big = ["Text"]
        store.talking = true
        store.writing = true
        store.sheet = .settings
        store.interpret()
        XCTAssertTrue(store.interpreting)
        XCTAssertFalse(store.talking)
        XCTAssertFalse(store.writing)
        XCTAssertNil(store.big)
        XCTAssertNil(store.sheet)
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
    @MainActor
    func testRepeatedAndLateLocation() async throws {
        let finder = PlaceFinder()
        let old = CLLocationManager(), current = CLLocationManager()
        let first = CLLocation(latitude: 10, longitude: 20), second = CLLocation(latitude: 30, longitude: 40)
        let one = try await finder.locate(old, limit: .seconds(1)) {
            finder.locationManager(old, didUpdateLocations: [first])
            finder.locationManager(old, didUpdateLocations: [first])
        }
        XCTAssertEqual(one.coordinate.latitude, 10)
        let two = try await finder.locate(current, limit: .seconds(1)) {
            finder.locationManager(old, didFailWithError: PlaceFinder.Problem.notFound)
            finder.locationManager(old, didUpdateLocations: [first])
            finder.locationManager(current, didUpdateLocations: [second])
        }
        XCTAssertEqual(two.coordinate.latitude, 30)
    }

    @MainActor
    func testLocationTimeoutAndCancellation() async throws {
        let finder = PlaceFinder()
        do {
            _ = try await finder.locate(CLLocationManager(), limit: .milliseconds(25)) {}
            XCTFail("Inget besked kom")
        } catch PlaceFinder.Problem.notFound {}
        var started = false
        let waiting = Task {
            try await finder.locate(CLLocationManager(), limit: .seconds(2)) { started = true }
        }
        for _ in 0..<100 where !started { await Task.yield() }
        XCTAssertTrue(started)
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("Frågan hade avbrutits")
        } catch is CancellationError {}
    }

    func testWords() {
        let spot = CLLocationCoordinate2D(latitude: 41.8895, longitude: 12.4668)
        XCTAssertEqual(PlaceFinder.sentence("Via Garibaldi 12, Rom", spot), "Jag är vid Via Garibaldi 12, Rom (41.88950, 12.46680). ")
        XCTAssertEqual(PlaceFinder.sentence(nil, spot), "Jag är här: 41.88950, 12.46680. ")
    }
}
