import AVFoundation
import SwiftUI
import UserNotifications
import XCTest
@testable import Stamma

final class PairTests: XCTestCase {
    func testLinks() {
        let link = PairLink(link: "stamma://koppla?adress=https://exempel.ts.net:10000&kod=123456")
        XCTAssertEqual(link?.base.absoluteString, "https://exempel.ts.net:10000")
        XCTAssertEqual(link?.code, "123456")
        XCTAssertEqual(PairLink(link: "https://exempel.ts.net:10000/?kod=123456"), link)
        XCTAssertEqual(PairLink(address: "exempel.ts.net:10000", code: "123456"), link)
    }

    func testRefusesUnsafeLinks() {
        XCTAssertNil(PairLink(link: "stamma://koppla?adress=http://exempel.ts.net&kod=123456"))
        XCTAssertNil(PairLink(link: "stamma://koppla?adress=https://exempel.ts.net&kod=12345"))
        XCTAssertNil(PairLink(address: "https://a:b@exempel.ts.net", code: "123456")) // hemlighetskoll:ok (påhittad adress)
        XCTAssertNil(PairLink(link: "stamma://annat?adress=https://exempel.ts.net&kod=123456"))
    }

    func testRequestsCarryTheKeyOnlyInTheHeader() {
        let server = Server(base: URL(string: "https://exempel.ts.net:10000")!, token: "x")
        let request = server.request("GET", "/api/state")
        XCTAssertEqual(request.url?.absoluteString, "https://exempel.ts.net:10000/api/state")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer x")
        let thread = ChatThread(id: "rom", title: "Rom", main: false, busy: true, status: nil,
                                unread: 0, needs: false, updatedAt: 1234, last: "")
        XCTAssertEqual(server.answerRequest(thread).url?.query, "efter=1234")
    }
}

final class ServerDataTests: XCTestCase {
    func testMessageWithUnknownFields() throws {
        let json = #"{"type":"message","message":{"id":"a","threadId":"allt","role":"ai","kind":"dator","at":1,"text":"Hej","data":{"steps":[{"at":1,"text":"Öppnar"}],"nytt":1},"state":null,"reaction":null,"streaming":false}}"#
        let event = try JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
        XCTAssertEqual(event.message?.sort, .dator)
        XCTAssertEqual(event.message?.data.steps?.first?.text, "Öppnar")
        XCTAssertEqual(event.message?.row, "a")
    }

    func testMachineStates() throws {
        for (raw, mode) in [("\"jobbar\"", Machine.Mode.working), ("\"väntar\"", .waiting), ("\"din\"", .yours), ("\"klar\"", .done)] {
            let json = #"{"threadId":"a","state":"# + raw + #","url":"https://www.example.com/x","title":"","step":null,"reason":null,"w":390,"h":720,"at":1}"#
            let machine = try JSONDecoder().decode(Machine.self, from: Data(json.utf8))
            XCTAssertEqual(machine.state, mode)
            XCTAssertEqual(machine.host, "example.com")
        }
    }

    func testFramesSplitAnywhere() {
        func frame(_ size: Int) -> Data { Data([0, 0, UInt8(size >> 8), UInt8(size & 255)]) + Data(repeating: 7, count: size) }
        let all = frame(3) + frame(700) + frame(1)
        for step in [1, 2, 5, 64, all.count] {
            var splitter = FrameSplitter()
            var sizes: [Int] = []
            var offset = 0
            while offset < all.count {
                let next = min(all.count, offset + step)
                sizes += (splitter.add(all.subdata(in: offset..<next)) ?? []).map(\.count)
                offset = next
            }
            XCTAssertEqual(sizes, [3, 700, 1], "bitar om \(step)")
        }
        var broken = FrameSplitter()
        XCTAssertNil(broken.add(Data([255, 255, 255, 255])))
    }
}

final class WatchTests: XCTestCase {
    private func approve(_ text: String = "Bokar bord", state: String? = nil) -> Message {
        var data = MessageData()
        data.host = "trattoria.example"
        data.button = "Boka"
        return Message(id: "m", threadId: "bord", role: "ai", kind: .approve, at: 1, text: text, data: data, state: state)
    }

    func testPackets() {
        XCTAssertEqual(WatchPacket(Data([1])), .start)
        XCTAssertEqual(WatchPacket(Data([2, 9, 1, 2])), .audio(seq: 9, adpcm: Data([1, 2])))
        XCTAssertNil(WatchPacket(Data([2, 9])))
        XCTAssertNil(WatchPacket(Data(repeating: 2, count: 513)))
        XCTAssertEqual(WatchPacket(Data([0x19]) + Data("4".utf8)), .choose(4))
        XCTAssertNil(WatchPacket(Data([0x19]) + Data("6".utf8)))
        XCTAssertEqual(WatchPacket(Data([0x11]) + Data("0123456789abcdef".utf8)), .decide("0123456789abcdef", true))
        XCTAssertNil(WatchPacket(Data([0x11]) + Data("kort".utf8)))
        XCTAssertEqual(WatchPacket(Data([0x17]) + Data("-1001".utf8)), .noticeShown(-1001))
        XCTAssertEqual(WatchPacket(Data([0x1A])), .stop)
        XCTAssertNil(WatchPacket(Data([0x1A, 1])))
        XCTAssertNil(WatchPacket(Data()))
    }

    func testLongTextIsSplitAndPutTogether() {
        let text = String(repeating: "åäö ", count: 60)
        let packets = WatchText.frames("S", text, limit: 20)
        XCTAssertTrue(packets.allSatisfy { $0.count <= 20 })
        XCTAssertEqual(packets.last?.first, UInt8(ascii: "S"))
        XCTAssertTrue(packets.dropLast().allSatisfy { $0.first == UInt8(ascii: "s") })
        let joined = packets.reduce(into: Data()) { $0.append($1.dropFirst()) }
        XCTAssertEqual(String(data: joined, encoding: .utf8), text)
        let cut = WatchText.frames("S", String(repeating: "ö", count: 400), limit: 512)
        XCTAssertNotNil(String(data: Data(cut[0].dropFirst()), encoding: .utf8))
        XCTAssertEqual(WatchText.frames("S", "a\u{7F}b\n", limit: 20), [Data("Sa b\n".utf8)])
    }

    func testThreadList() {
        func thread(_ id: String, _ title: String, busy: Bool = false, needs: Bool = false, unread: Int = 0) -> ChatThread {
            ChatThread(id: id, title: title, main: id == "allt", busy: busy, status: nil, unread: unread, needs: needs, updatedAt: 1, last: "")
        }
        let list = WatchText.threads([thread("allt", "Allt"), thread("a", "Rom", busy: true), thread("b", "Bord\npå fredag", busy: true, needs: true), thread("c", "Tal", unread: 2)])
        XCTAssertEqual(list, "0.Allt\n1*Rom\n2?Bord på fredag\n3+Tal")
        let long = (0..<6).map { thread(String($0), String(repeating: "🌙", count: 30)) }
        let rows = WatchText.threads(long)
        XCTAssertLessThanOrEqual(rows.utf8.count, 511)
        XCTAssertEqual(rows.split(separator: "\n").count, 6)
    }

    func testProposalOnlyAcceptsWhatWasShown() throws {
        let now = Date()
        let message = approve()
        let proposal = try XCTUnwrap(WatchProposal(message, index: 0, total: 2, now: now))
        XCTAssertTrue(proposal.packet.contains("1/2 Bokar bord\nPå trattoria.example"))
        XCTAssertTrue(proposal.accepts(proposal.tag, current: message, now: now.addingTimeInterval(60)))
        XCTAssertFalse(proposal.accepts(proposal.tag, current: message, now: now.addingTimeInterval(121)))
        XCTAssertFalse(proposal.accepts("0000000000000000", current: message, now: now))
        XCTAssertFalse(proposal.accepts(proposal.tag, current: approve("Bokar tio bord"), now: now))
        XCTAssertFalse(proposal.accepts(proposal.tag, current: nil, now: now))
        XCTAssertNil(WatchProposal(approve(state: "yes"), index: 0, total: 1, now: now))
        XCTAssertNil(WatchProposal(approve(String(repeating: "x", count: 600)), index: 0, total: 1, now: now))
        XCTAssertNil(WatchProposal(approve("Skicka\u{202E}apmäts"), index: 0, total: 1, now: now))
        XCTAssertNil(WatchProposal(approve("Boka\u{7F}bord"), index: 0, total: 1, now: now))
    }

    func testSilenceDecodesToSilence() {
        var audio = WatchAudio()
        let samples = audio.decode([UInt8](repeating: 0, count: 40))
        XCTAssertEqual(samples.count, 80)
        XCTAssertTrue(samples.allSatisfy { abs(Int($0)) < 20 })
    }
}

final class VoiceTests: XCTestCase {
    func testSentencesWaitUntilTheyAreFinished() {
        XCTAssertEqual(Mouth.sentences("Jag kollar det", all: false).count, 0)
        XCTAssertEqual(Mouth.sentences("Tåget går snart. Du hin", all: false).spoken, "Tåget går snart.")
        XCTAssertEqual(Mouth.sentences("Det går kl. 9 och", all: false).count, 0)
        XCTAssertEqual(Mouth.sentences("Klart", all: true).spoken, "Klart")
    }

    func testTranscriptStartsOverWithoutRepeating() {
        var words = Transcript()
        words.hear("Hej på dig", closes: true, firstSound: 0.4)
        words.hear("Hej på dig igen", closes: false, firstSound: 0.4)
        XCTAssertEqual(words.words.joined(separator: " "), "Hej på dig igen")
    }
}

@MainActor
final class StoreTests: XCTestCase {
    private func ready() async throws -> Store {
        let store = Store(demo: true)
        for _ in 0..<100 where store.list == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(store.list)
        return store
    }

    func testSendingShowsTheMessageOnceAndClearsTheField() async throws {
        let store = try await ready()
        store.draft.text = "  Hej där  "
        store.send()
        XCTAssertTrue(store.draft.empty)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(store.list?.filter { $0.text == "Hej där" }.count, 1)
        store.sleep()
    }

    func testDraftsStayInTheirThread() async throws {
        let store = try await ready()
        store.draft.text = "Påbörjat"
        store.go("rom")
        XCTAssertTrue(store.draft.empty)
        store.go(ChatThread.mainID)
        XCTAssertEqual(store.draft.text, "Påbörjat")
        store.sleep()
    }

    func testNothingIsKeptAfterUnpairing() async throws {
        let store = try await ready()
        store.draft.text = "Fråga nummer 17"
        store.send()
        store.unpair()
        await Task.yield()
        XCTAssertFalse(store.paired)
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertTrue(store.drafts.isEmpty)
    }
}

@MainActor
final class RevealTests: XCTestCase {
    /// Sista biten och "klar" kommer nästan samtidigt i korta svar. Hela texten ska ändå synas.
    func testTheEndIsAlwaysShown() async throws {
        for pause in [0, 5, 60] {
            let reveal = Reveal(streaming: true)
            var goal = Reveal.Goal(count: 0, streaming: true)
            // Räkneverket får bara veta att det började. Resten måste det märka själv.
            reveal.follow { goal }
            for count in [4, 12, 33, 42] {
                goal = Reveal.Goal(count: count, streaming: true)
                if pause > 0 { try await Task.sleep(for: .milliseconds(pause)) }
            }
            try await Task.sleep(for: .milliseconds(pause * 12))
            goal = Reveal.Goal(count: 42, streaming: false)
            for _ in 0..<200 where reveal.shown != Int.max { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(reveal.shown, Int.max, "paus \(pause)")
        }
    }

    func testALostMessageStopsTheFeather() async throws {
        let reveal = Reveal(streaming: true)
        reveal.follow { nil }
        for _ in 0..<20 where reveal.shown != Int.max { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(reveal.shown, Int.max)
    }

    func testOldMessagesAreShownAtOnce() {
        XCTAssertEqual(Reveal(streaming: false).shown, Int.max)
    }
}

final class StyleTests: XCTestCase {
    /// Text ska gå att läsa i båda lägena: minst 4,5 gånger ljusare eller mörkare än ytan.
    func testTextIsReadableInBothStyles() {
        let texts: [(String, Color)] = [("ink", Look.ink), ("muted", Look.muted), ("accentText", Look.accentText), ("red", Look.red), ("green", Look.green), ("blue", Look.blue), ("amber", Look.amber)]
        let grounds: [(String, Color)] = [("page", Look.page), ("card", Look.card), ("bubble", Look.bubble), ("menu", Look.menu)]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for text in texts { for ground in grounds {
                XCTAssertGreaterThan(contrast(text.1, ground.1, style), 4.5, "\(text.0) på \(ground.0), läge \(style.rawValue)")
            } }
            XCTAssertGreaterThan(contrast(Look.ink, Look.mine, style), 4.5)
            XCTAssertGreaterThan(contrast(Look.onInk, Look.ink, style), 4.5)
        }
    }

    private func contrast(_ a: Color, _ b: Color, _ style: UIUserInterfaceStyle) -> Double {
        let x = light(a, style), y = light(b, style)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private func light(_ color: Color, _ style: UIUserInterfaceStyle) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ c: CGFloat) -> Double { c <= 0.03928 ? Double(c) / 12.92 : pow((Double(c) + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}

final class RoutineTests: XCTestCase {
    private func routine(_ days: [Int]?, date: String? = nil, kind: String = "påminnelse") -> Routine {
        Routine(id: "a", title: "Ring", text: "Ring Vera", kind: kind, time: "07:05", days: days, date: date, on: true, threadId: "allt")
    }

    func testWhen() {
        XCTAssertEqual(routine([5]).when, "Fredagar kl. 07:05")
        XCTAssertEqual(routine([1, 2, 3, 4, 5, 6, 7]).when, "Varje dag kl. 07:05")
        XCTAssertEqual(routine([1, 4]).when, "Mån, tors kl. 07:05")
        XCTAssertEqual(routine(nil, date: "2026-12-24").when, "24 december kl. 07:05")
    }

    @MainActor func testReminders() throws {
        XCTAssertEqual(LocalAlerts.requests(for: routine([1, 2, 3, 4, 5, 6, 7])).count, 1)
        let requests = LocalAlerts.requests(for: routine([1, 7]))
        let parts = requests.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents }
        XCTAssertEqual(parts.map(\.weekday), [2, 1])
        XCTAssertEqual(parts.map(\.hour), [7, 7])
        XCTAssertEqual(requests.first?.content.body, "Ring Vera")
        let once = try XCTUnwrap(LocalAlerts.requests(for: routine(nil, date: "2026-12-24")).first)
        XCTAssertEqual(once.trigger?.repeats, false)
    }

    func testOlderServerStillWorks() throws {
        let raw = #"{"threads":[],"memory":[],"settings":{"name":"","brief":{"on":false,"time":"07:30"},"effort":"low"},"usage":null}"#
        let state = try JSONDecoder().decode(Snapshot.self, from: Data(raw.utf8))
        XCTAssertNil(state.rutiner)
        XCTAssertNil(state.settings.night)
    }
}

final class CurlTests: XCTestCase {
    /// Linjen vänder bakåt högst en gång: en ögla, aldrig flera i rad.
    func testNeverMoreThanOneLoop() {
        for step in 0..<40 {
            var backwards = 0
            var going = false
            var before = -Double.infinity
            for i in 0...400 {
                let u: Double = -0.74 + 1.48 * Double(i) / 400
                let x = Double(Curl.point(u, r: 1, half: 0.74, turn: Double(step) / 40).x)
                let back = x < before - 1e-9
                if back, !going { backwards += 1 }
                going = back
                before = x
            }
            XCTAssertLessThanOrEqual(backwards, 1)
        }
    }
}

final class CalendarTests: XCTestCase {
    func testSuggestion() throws {
        var data = MessageData()
        data.date = "2026-12-29"
        data.time = "14:00"
        let hour = try XCTUnwrap(CalendarLink.span(data))
        // Klockslaget gäller där telefonen är.
        let there = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 14))
        XCTAssertEqual(hour.start, there)
        XCTAssertEqual(hour.end.timeIntervalSince(hour.start), 3600)
        XCTAssertEqual(CalendarLink.when(data), "Tisdag 29 december, kl. 14:00")
        data.slut = "14:45"
        XCTAssertEqual(CalendarLink.span(data)?.end.timeIntervalSince(hour.start), 45 * 60)
        data.time = nil
        XCTAssertEqual(CalendarLink.span(data)?.allDay, true)
        data.date = "snart"
        XCTAssertNil(CalendarLink.span(data))
    }

    func testSigningDate() throws {
        let plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>ExpirationDate</key><date>2026-12-29T14:00:00Z</date></dict></plist>"
        let data = Data([0x30, 0x82, 0xFF]) + Data(plist.utf8) + Data([0, 1, 2])
        XCTAssertEqual(Signing.date(in: data)?.timeIntervalSince1970, 1_798_552_800)
        XCTAssertNil(Signing.date(in: Data([1, 2])))
    }
}

final class KeepAwakeTests: XCTestCase {
    func testSilenceIsPlayableAndSilent() throws {
        let player = try AVAudioPlayer(data: SilentSound.data)
        XCTAssertEqual(player.duration, 10, accuracy: 0.01)
        XCTAssert(SilentSound.data.dropFirst(44).allSatisfy { $0 == 0 })
    }
}

@MainActor
final class NewsLogTests: XCTestCase {
    func testEachPlaceHearsItOnce() throws {
        let name = "prov.nyheter"
        let box = try XCTUnwrap(UserDefaults(suiteName: name))
        box.removePersistentDomain(forName: name)
        let log = NewsLog(box: box)
        log.add("a", .phone)
        XCTAssertEqual(log.finished(withWatch: false), ["a"])
        XCTAssertEqual(log.finished(withWatch: true), [])
        log.add("a", .watch)
        XCTAssertEqual(NewsLog(box: box).finished(withWatch: true), ["a"])
        log.failed("a", .watch)
        XCTAssertFalse(log.has("a", .watch))
        for _ in 0..<2 {
            log.add("a", .watch)
            log.failed("a", .watch)
        }
        // Tredje gången slutar den försöka.
        XCTAssert(log.has("a", .watch))
        box.removePersistentDomain(forName: name)
    }
}

@MainActor
final class MorningTests: XCTestCase {
    func testTwoWeeksTenMinutesAfterTheReport() throws {
        // 2026-12-22 kl. 12:00 i Stockholm.
        let noon = Date(timeIntervalSince1970: 1_797_937_200)
        var stockholm = Calendar(identifier: .gregorian)
        stockholm.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Stockholm"))
        let times = LocalAlerts.mornings(hour: 7, minute: 30, from: noon, calendar: stockholm)
        XCTAssertEqual(times.count, 13)
        // I morgon kl. 07:40.
        XCTAssertEqual(try XCTUnwrap(times.first).timeIntervalSince(noon), 19 * 3600 + 40 * 60, accuracy: 1)
    }
}

final class MorningPageTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Stockholm")!

    private func day(_ text: String, _ place: Place = .stockholm) -> Sun.Day {
        let form = DateFormatter()
        form.locale = Locale(identifier: "en_US_POSIX")
        form.timeZone = zone
        form.dateFormat = "yyyy-MM-dd HH:mm"
        return Sun.day(form.date(from: text)!, lat: place.lat, lon: place.lon, zone: zone)
    }

    /// Jämfört med almanackan för Stockholm.
    func testSun() {
        for (date, up, down) in [("2026-12-22 08:00", 8.73, 14.80), ("2026-06-21 20:00", 3.52, 22.13), ("2026-03-29 12:00", 6.45, 19.40)] {
            guard case .normal(let rise, let set) = day(date) else { return XCTFail(date) }
            XCTAssertEqual(rise, up, accuracy: 0.12, date)
            XCTAssertEqual(set, down, accuracy: 0.12, date)
        }
        let north = Place(name: "Kiruna", lat: 67.86, lon: 20.23)
        XCTAssertEqual(day("2026-12-22 12:00", north), .dark)
        XCTAssertEqual(day("2026-06-21 12:00", north), .light)
        // Långt österut hör solen ändå till samma dygn som klockan.
        guard case .normal(let rise, let set) = Sun.day(Date(timeIntervalSince1970: 1_767_400_000), lat: -36.85, lon: 174.76,
                                                        zone: TimeZone(identifier: "Pacific/Auckland")!) else { return XCTFail() }
        XCTAssertEqual(rise, 6.1, accuracy: 0.2)
        XCTAssertEqual(set, 20.7, accuracy: 0.2)
        XCTAssertEqual(Sun.clock(8.999), "09:00")
        XCTAssertEqual(Sun.clock(24.5), "00:30")
    }

    func testPlace() {
        XCTAssertEqual(Place(Place.stockholm.raw), .stockholm)
        XCTAssertNil(Place(""))
        XCTAssertNil(Place("59|Stockholm"))
        XCTAssertNil(Place("nan|18|Stockholm"))
        XCTAssertNil(Place("59|181|Stockholm"))
    }

    func testBriefFromServer() throws {
        let json = #"{"id":"a","threadId":"allt","role":"ai","kind":"brief","at":1,"text":"God morgon, Kim.","data":{"hello":"God morgon, Kim","points":[{"title":"Fredag","text":"Bordet väntar.","threadId":"b"},{"title":"Lunch","text":"Klockan 12.","docId":"allt.mat"}]},"state":null,"reaction":null,"streaming":false}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        XCTAssertEqual(message.sort, .brief)
        XCTAssertEqual(message.data.points?.map(\.threadId), ["b", nil])
        XCTAssertEqual(message.data.points?.map(\.docId), [nil, "allt.mat"])
    }

    func testAskFallsBack() {
        var thread = ChatThread(id: "a", title: "A", main: false, busy: false, status: nil, unread: 0, needs: true, updatedAt: 1, last: "")
        XCTAssertEqual(thread.ask, "Behöver dig")
        thread.wants = "Godkänn bokningen"
        XCTAssertEqual(thread.ask, "Godkänn bokningen")
    }

    func testNumbersStayTogether() {
        XCTAssertEqual(DocText.tight("1 200 kr och 12 minuter, 3 st"), "1\u{A0}200\u{A0}kr och 12 minuter, 3\u{A0}st")
        XCTAssertEqual(String(DocText.inline("`5 % 2`").characters), "5 % 2")
    }

    func testOddCardNeverStopsTheState() throws {
        let cards = try JSONDecoder().decode([HandCard].self, from: Data("""
            [{"id":"hotell","kind":"plats","lang":"vi","title":"Hotellet","ask":"Xin chào","mean":"Hej","name":"Khách sạn Ví Dụ","text":"12 Phố Ví Dụ\\nHà Nội","phone":null,"threadId":"allt","at":1},
             {"id":"konstigt","lang":7,"nytt":{"a":1}}]
            """.utf8))
        XCTAssertEqual(cards.count, 2)
        XCTAssertEqual(cards[0].speech, "Xin chào. Khách sạn Ví Dụ. 12 Phố Ví Dụ, Hà Nội")
        XCTAssertEqual(cards[0].tongue?.locale, "vi-VN")
        XCTAssertNil(cards[0].call)
        XCTAssert(cards[0].map?.absoluteString.hasPrefix("https://maps.apple.com/?q=Kh") == true)
        XCTAssertNil(cards[1].map)
        XCTAssertEqual(try JSONDecoder().decode([HandCard].self, from: JSONEncoder().encode(cards)), cards)
    }

    func testCardsSurviveWithoutNet() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let card = HandCard(id: "vatten", lang: "vi", title: "Vatten", ask: "Cho tôi xin nước")
        // Det en äldre version sparade går fortfarande att läsa.
        let old = try JSONDecoder().decode(Shelf.Known.self, from: JSONEncoder().encode(Shelf.Known()))
        XCTAssertNil(old.cards)
        let new = try JSONDecoder().decode(Shelf.Known.self, from: JSONEncoder().encode(Shelf.Known(cards: [card])))
        XCTAssertEqual(new.cards, [card])
    }
}
