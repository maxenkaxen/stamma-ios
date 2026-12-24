import UIKit
import XCTest
@testable import Stamma

/// En påhittad server där nätet kan försvinna när som helst.
@MainActor
private final class FakeServer: Backend {
    var online = true
    /// Tar emot, men svaret kommer aldrig fram.
    var losesReply = false
    var refuses: String?
    var failures: [String: ServerError] = [:]
    var attempts: [String] = []
    var afterSend: ((Message) async throws -> Void)?
    var onOpen: ((String) async -> ThreadPage?)?
    var around: ThreadPage?
    var onSave: (() throws -> Void)?
    var onZone: ((String) async throws -> Void)?
    /// Hälsningen på linjen, när den har med sig läget och tråden.
    var hello: (() async throws -> ServerEvent)?
    var hasTrip = true
    var received: [[String: Any]] = []
    var zones: [String] = []
    var saves: [String] = []
    var doc = Doc(id: "a.lista", threadId: "a", title: "Packlista", icon: "lista", text: "- [ ] Pass\n- [ ] Laddare\n- [ ] Pass", updatedAt: 5, editing: false, version: 3)
    var spends: [Spend] = []
    var paid: [PurseChange] = []
    var purseTries = 0
    /// Något händer på servern innan svaret hinner fram.
    var afterPay: ((PurseChange) async throws -> Void)?
    var stored: [Message] = [Message(id: "m1", threadId: "a", role: "ai", at: 1000, text: "Här är listan")]
    private var listeners: [AsyncThrowingStream<ServerEvent, Error>.Continuation] = []

    private func reach() throws { if !online { throw ServerError.unreachable } }

    func emit(_ event: ServerEvent) { listeners.forEach { $0.yield(event) } }

    func drop() {
        online = false
        listeners.forEach { $0.finish(throwing: ServerError.unreachable) }
        listeners = []
    }

    var threads: [ChatThread] {
        [ChatThread(id: "allt", title: "Allt", main: true, busy: false, status: nil, unread: 0, needs: false, updatedAt: 900, last: "Hej"),
         ChatThread(id: "a", title: "Resan", main: false, busy: false, status: nil, unread: 0, needs: false, updatedAt: stored.last?.at ?? 0, last: "Här är listan")]
            .filter { hasTrip || $0.main }
    }

    func state() async throws -> Snapshot {
        try reach()
        return Snapshot(threads: threads, memory: [], settings: Settings(name: "Kim", zon: zones.last ?? "Europe/Stockholm"), usage: nil, datorer: [],
                        fickan: hasTrip ? ["a.lista"] : [], fickdokument: hasTrip ? [doc] : [], kassa: Loose(spends))
    }
    func purse(_ change: PurseChange) async throws -> [Spend] {
        purseTries += 1
        try reach()
        if let refuses { throw ServerError.refused(400, refuses) }
        paid.append(change)
        spends.removeAll { $0.id == change.id }
        if let spend = change.spend { spends.append(spend) }
        let answer = spends
        try await afterPay?(change)
        return answer
    }
    func open(_ thread: String, before: Double?) async throws -> ThreadPage {
        try reach()
        if let page = await onOpen?(thread) { return page }
        guard let found = threads.first(where: { $0.id == thread }) else { throw ServerError.refused(404, "Borta") }
        return ThreadPage(thread: found, messages: stored.filter { $0.threadId == thread }, docs: thread == "a" ? [doc] : [], more: false)
    }
    func open(_ thread: String, around message: String) async throws -> ThreadPage {
        if let around { return around }
        return try await open(thread, before: nil)
    }
    func send(_ thread: String, _ body: [String: Any]) async throws -> Message {
        attempts.append(body["clientId"] as? String ?? "")
        try reach()
        if let failure = failures[thread] { throw failure }
        if let refuses { throw ServerError.refused(400, refuses) }
        let client = body["clientId"] as? String
        if let old = stored.first(where: { $0.clientId == client }) { return old }
        received.append(body)
        var data = MessageData()
        data.files = (body["files"] as? [[String: Any]])?.enumerated().map { index, file in
            SentFile(name: file["name"] as? String ?? "", url: "/api/files/\(client ?? "")-\(index).pdf", size: 1, sort: "pdf")
        }
        let message = Message(id: "s\(received.count)", threadId: thread, role: "me", at: Clock.now, text: body["text"] as? String ?? "", data: data, clientId: client)
        stored.append(message)
        try await afterSend?(message)
        if losesReply {
            losesReply = false
            throw ServerError.unreachable
        }
        return message
    }
    func save(doc id: String, text: String, version: Int) async throws -> Doc? {
        try reach()
        try onSave?()
        guard version == doc.version else { throw ServerError.refused(409, "Ändrat.") }
        saves.append(text)
        doc.text = text
        doc.version += 1
        return doc
    }
    func change(_ settings: [String: Any]) async throws {
        try reach()
        if let zone = settings["zon"] as? String {
            try await onZone?(zone)
            zones.append(zone)
        }
    }
    func events() async throws -> AsyncThrowingStream<ServerEvent, Error> {
        try reach()
        let first = try await hello?() ?? ServerEvent(type: "hello")
        return AsyncThrowingStream { listener in
            listeners.append(listener)
            listener.yield(first)
        }
    }

    func create(title: String?, prompt: String?) async throws -> ChatThread { throw ServerError.unreachable }
    func patch(_ thread: String, _ body: [String: Any]) async throws { try reach() }
    var gone: [String] = []
    func remove(_ thread: String) async throws {
        try reach()
        gone.append(thread)
    }
    func stop(_ thread: String) async throws {}
    func act(_ message: String, _ body: [String: Any]) async throws -> (message: Message, thread: ChatThread?) { throw ServerError.unreachable }
    func pocket(_ docs: [String]) async throws { try reach() }
    func forget(_ memory: String) async throws {}
    func change(routine id: String, _ body: [String: Any]) async throws {}
    func remove(routine id: String) async throws {}
    func search(_ words: String) async throws -> [SearchHit] { [] }
    func claudeMemory(_ name: String?, _ data: Data?) async throws -> ClaudeMemory? { nil }
    func forgetLogins() async throws {}
    func barkGuide() async throws -> URL? { nil }
    func calendar(_ events: [[String: Any]]?) async throws {}
    func file(_ path: String) async throws -> Data { Data() }
    func machine(_ thread: String, _ action: String) async throws -> Machine { throw ServerError.unreachable }
    func input(_ thread: String, _ body: [String: Any]) async throws -> Server.InputReply { throw ServerError.unreachable }
    func picture(_ thread: String) async throws -> Data { Data() }
    func frames(_ thread: String) async -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }
    func rightNow() async throws -> RightNow { throw ServerError.unreachable }
    func home() async throws -> HomeState { throw ServerError.unreachable }
    func home(do command: String) async throws -> HomeState { throw ServerError.unreachable }
    func homePicture() async throws -> Data { Data() }
}

@MainActor
final class ShelfTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var shelf: Shelf!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("prov-" + UUID().uuidString)
        shelf = Shelf(folder: folder)
    }
    override func tearDown() async throws {
        shelf.flush()
        try? FileManager.default.removeItem(at: folder)
    }

    private func until(_ what: String, _ ready: () -> Bool) async throws {
        for _ in 0..<250 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Hände aldrig: " + what)
    }

    /// Läst en gång med nät, och sedan stängd.
    private func readOnce(_ server: FakeServer) async throws {
        let store = Store(backend: server, shelf: shelf)
        try await until("alla trådar hämtade") { store.messages["a"]?.isEmpty == false }
        store.sleep()
        shelf.flush()
    }

    /// Serverns hälsning bestämmer var ett svar som skrivs fortsätter, men aldrig över det jag hann göra under tiden.
    func testHelloContinuesTheAnswerAndKeepsWhatIDid() async throws {
        let server = FakeServer()
        server.stored.append(Message(id: "m2", threadId: "a", role: "ai", at: 1001, text: "Tåget går", streaming: true))
        let store = Store(backend: server, shelf: nil)
        defer { store.sleep() }
        try await until("trådarna") { store.threads["a"] != nil }
        store.go("a")
        try await until("svaret") { store.list?.last?.text == "Tåget går" }
        let old = ServerEvent.Packed(state: try await server.state(),
                                     sida: ThreadPage(thread: server.threads[1], messages: [server.stored[0], Message(id: "m2", threadId: "a", role: "ai", at: 1001, text: "Tåget", streaming: true)],
                                                      docs: [server.doc], more: false))
        let picture = Blob(Data([9, 8, 7]))
        var sent = ""
        server.failures["a"] = .unreachable
        server.hello = {
            // Medan hälsningen är på väg.
            sent = store.present(picture, in: "a")
            var event = ServerEvent(type: "hello")
            event.packed = old
            return event
        }
        server.drop()
        server.online = true
        try await until("hälsningen") { !sent.isEmpty && store.messages["a"]?.first { $0.id == "m2" }?.text == "Tåget" }
        server.emit(ServerEvent(type: "delta", id: "m2", threadId: "a", text: " går"))
        try await until("fortsättningen") { store.messages["a"]?.first { $0.id == "m2" }?.text == "Tåget går" }
        XCTAssertEqual(store.messages["a"]?.last?.row, sent)
        // Kvitteras bilden av en sida i stället för av svaret ska den ändå finnas kvar i telefonen, men bara en gång.
        let local = try XCTUnwrap(store.messages["a"]?.last?.data.images?.first)
        XCTAssertEqual(OwnPictures.data(local), picture.data)
        var data = MessageData()
        data.images = ["/api/files/aa.jpeg"]
        server.stored.append(Message(id: "s9", threadId: "a", role: "me", at: Clock.now, text: "", data: data, clientId: sent))
        let now = ServerEvent.Packed(state: try await server.state(), sida: ThreadPage(thread: server.threads[1], messages: server.stored, docs: [server.doc], more: false))
        server.hello = {
            var event = ServerEvent(type: "hello")
            event.packed = now
            return event
        }
        server.drop()
        server.online = true
        try await until("kvitteringen") { store.outbox.isEmpty }
        XCTAssertEqual(store.messages["a"]?.last?.data.images, ["/api/files/aa.jpeg"])
        XCTAssertNil(OwnPictures.data(local))
    }

    func testOpensWithoutNetwork() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let store = Store(backend: server, shelf: shelf)
        // Direkt, innan någon har svarat.
        XCTAssertEqual(store.threads.count, 2)
        XCTAssertEqual(store.messages["a"]?.first?.text, "Här är listan")
        XCTAssertEqual(store.pocket.compactMap { store.docs[$0]?.title }, ["Packlista"])
        try await until("utan nät") { store.offline }
        XCTAssertNil(store.toast)
        let hits = await store.search("listan")
        XCTAssertEqual(hits?.first?.messageId, "m1")
        store.sleep()
    }

    func testRemovedThreadCanBeKept() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        try await until("trådarna") { store.threads["a"] != nil }
        store.go("a")
        store.removeThread("a")
        XCTAssertEqual(store.at, ChatThread.mainID)
        XCTAssertEqual(store.ordered.map(\.id), ["allt"])
        try XCTUnwrap(store.undo)()
        XCTAssertEqual(store.at, "a")
        XCTAssertEqual(store.ordered.count, 2)
        XCTAssert(server.gone.isEmpty)
        // Lämnar man appen är det bestämt.
        store.removeThread("a")
        store.sleep()
        try await until("borta på servern") { server.gone == ["a"] }
        XCTAssertNil(store.undo)
        XCTAssertNil(store.threads["a"])
    }

    func testMessagesWaitAndArriveOnceInOrder() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let first = Store(backend: server, shelf: shelf)
        first.go("a")
        first.draft.text = "Fråga nummer 1"
        first.draft.photos = [Blob(Data([1, 2, 3]))]
        first.draft.files = [PickedFile(name: "Biljett.pdf", blob: Blob(Data([4, 5])))]
        first.send()
        first.draft.text = "Fråga nummer 2"
        first.send()
        first.draft.text = "Påbörjat"
        try await until("väntar på nät") { first.outbox.first.flatMap { first.journey($0.id) } == .waiting }
        first.sleep()
        shelf.flush()

        // Appen startas om, fortfarande utan nät.
        let second = Store(backend: server, shelf: shelf)
        XCTAssertEqual(second.messages["a"]?.filter(\.mine).map(\.text), ["Fråga nummer 1", "Fråga nummer 2"])
        XCTAssertEqual(second.drafts["a"]?.text, "Påbörjat")
        XCTAssertEqual(second.outbox.first?.draft.files.first?.blob.data, Data([4, 5]))
        server.online = true
        server.losesReply = true
        second.wake()
        try await until("allt framme") { second.outbox.isEmpty }
        XCTAssertEqual(server.received.compactMap { $0["text"] as? String }, ["Fråga nummer 1", "Fråga nummer 2"])
        XCTAssertEqual((server.received.first?["files"] as? [[String: Any]])?.first?["name"] as? String, "Biljett.pdf")
        XCTAssertEqual(second.messages["a"]?.filter(\.mine).count, 2)
        second.sleep()
        shelf.flush()
        // Bilagorna städas bort när de har kommit fram.
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("bilagor").path)) ?? [], [])
    }

    /// Utan nät svarar telefonen ur det som är sparat, och svaret följer med till servern.
    func testPhoneAnswersWhileOffline() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let first = Store(backend: server, shelf: shelf)
        defer { first.sleep() }
        first.go("a")
        try await until("utan nät") { first.offline }
        XCTAssertEqual(first.docs.count, 1)
        first.draft.text = "Vad står det på packlistan?"
        first.send()
        first.draft.text = "Tack!"
        first.send()
        try await until("telefonens svar") { first.list?.first { $0.text.hasPrefix("Vad står") }?.data.telefon != nil }
        let answer = try XCTUnwrap(first.outbox.first?.telefon)
        XCTAssertFalse(answer.isEmpty)
        XCTAssertNil(first.outbox.last?.telefon)
        XCTAssertTrue(first.sketches.isEmpty)
        first.sleep()
        shelf.flush()
        // Det finns kvar när appen öppnas igen.
        let second = Store(backend: server, shelf: shelf)
        defer { second.sleep() }
        XCTAssertEqual(second.messages["a"]?.first { $0.text.hasPrefix("Vad står") }?.data.telefon, answer)
        server.online = true
        second.wake()
        try await until("framme") { second.outbox.isEmpty }
        XCTAssertEqual(server.received.first?["telefon"] as? String, answer)
        XCTAssertNil(server.received.last?["telefon"])
    }

    /// Tar man bort frågan som telefonen håller på med går den vidare till nästa. En senare fråga hör inte till samtalet före.
    func testNextQuestionIsAnsweredWhenTheFirstIsRemoved() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        var talks: [String: [String]] = [:]
        store.mind = { question, stock, _ in
            talks[question] = stock.talk
            if question.hasPrefix("Första") { try? await Task.sleep(for: .seconds(30)) }
            return Task.isCancelled ? nil : "Svar på: " + question
        }
        store.go("a")
        for text in ["Första frågan om passet?", "Andra frågan om packlistan?"] {
            store.draft.text = text
            store.send()
        }
        try await until("första frågan") { talks["Första frågan om passet?"] != nil }
        XCTAssertFalse(talks["Första frågan om passet?"]?.contains { $0.contains("Andra") } ?? true)
        store.discard(try XCTUnwrap(store.outbox.first?.id))
        try await until("svaret på den andra") { store.outbox.first?.telefon != nil }
        XCTAssertEqual(store.outbox.first?.telefon, "Svar på: Andra frågan om packlistan?")
    }

    /// Telefonen släcks mitt i sitt eget svar. Tänds den igen utan nät ska svaret börja om.
    func testPhoneAnswerStartsAgainAfterSleep() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        var rounds = 0
        store.mind = { _, _, _ in
            rounds += 1
            if rounds == 1 { try? await Task.sleep(for: .seconds(30)) }
            return Task.isCancelled ? nil : "Klockan sju"
        }
        store.go("a")
        store.draft.text = "Vad står det om bussen i morgon?"
        store.send()
        try await until("svaret börjar") { rounds == 1 }
        store.sleep()
        store.wake()
        try await until("svaret börjar om") { store.outbox.first?.telefon == "Klockan sju" }
    }

    /// Biljetten ligger kvar bland papperen även när raden har blivit för gammal för att sparas.
    func testPapersOutliveTheirRows() async throws {
        let server = FakeServer()
        var data = MessageData()
        data.files = [SentFile(name: "Biljett.pdf", url: "/api/files/biljett.pdf", size: 10, sort: "pdf")]
        server.stored.insert(Message(id: "m0", threadId: "a", role: "me", at: 500, text: "Här är den", data: data), at: 0)
        try await readOnce(server)
        server.stored.removeFirst()
        let next = Store(backend: server, shelf: shelf)
        defer { next.sleep() }
        next.go("a")
        try await until("bara det senaste") { next.messages["a"]?.map(\.id) == ["m1"] }
        XCTAssertEqual(next.papers.map(\.name), ["Biljett.pdf"])
        XCTAssertEqual(next.papers.first?.threadId, "a")
    }

    /// iOS får tömma cachen när som helst. Biljetterna ligger någon annanstans.
    func testPapersAreKeptOutsideTheCache() async throws {
        let path = "/api/files/prov-\(UUID().uuidString.lowercased()).pdf"
        var missing = await PictureShelf.secure([path])
        XCTAssertEqual(missing, [path])
        PictureShelf.save(Data("biljett".utf8), path)
        missing = await PictureShelf.secure([path])
        XCTAssertEqual(missing, [])
        try FileManager.default.removeItem(at: PictureShelf.file(path))
        let kept = await PictureShelf.load(path)
        XCTAssertEqual(kept, Data("biljett".utf8))
        PictureShelf.tidy([])
        missing = await PictureShelf.secure([path])
        XCTAssertEqual(missing, [path])
    }

    /// Det man betalar utan nät syns direkt, ligger kvar när appen öppnas igen och skickas en gång när nätet är tillbaka.
    func testSpendingWaitsForTheNetwork() async throws {
        func spend(_ id: String, _ kronor: Double) -> Spend {
            Spend(id: id, belopp: kronor, valuta: "SEK", sek: kronor, text: "Fika", sort: "mat", at: Clock.now)
        }
        let server = FakeServer()
        server.spends = [spend("gammal", 100)]
        try await readOnce(server)
        server.drop()
        let first = Store(backend: server, shelf: shelf)
        try await until("det sparade") { first.purse.map(\.id) == ["gammal"] }
        first.pay(spend("ny", 40))
        first.pay(spend("fel", 7))
        first.refund("fel")
        first.refund("gammal")
        XCTAssertEqual(first.purse.map(\.id), ["ny"])
        XCTAssertEqual(first.spentToday, 40)
        XCTAssertTrue(first.waits("ny"))
        try await until("första försöket") { server.purseTries > 0 }
        first.sleep()
        shelf.flush()
        let second = Store(backend: server, shelf: shelf)
        defer { second.sleep() }
        XCTAssertEqual(second.purse.map(\.id), ["ny"])
        server.online = true
        second.wake()
        try await until("allt framme") { !second.waits("ny") && !second.waits("gammal") && !second.waits("fel") }
        XCTAssertEqual(server.paid.map(\.id), ["ny", "fel", "gammal"])
        XCTAssertEqual(server.spends.map(\.id), ["ny"])
        XCTAssertEqual(second.purse.map(\.id), ["ny"])
        // Det servern inte vill ha försvinner, med ett besked.
        server.refuses = "Beloppet gick inte att läsa."
        second.pay(spend("konstig", 1))
        try await until("nej från servern") { second.toast == "Beloppet gick inte att läsa." }
        XCTAssertEqual(second.purse.map(\.id), ["ny"])
    }

    /// Duet hann rätta köpet i chatten innan svaret på det jag skrev kom fram. Rättningen ska stå kvar.
    func testCorrectionBeatsAnOlderAnswer() async throws {
        func spend(_ kronor: Double) -> Spend { Spend(id: "taxi", belopp: kronor, valuta: "SEK", sek: kronor, text: "Taxi", sort: "resa", at: Clock.now) }
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("trådarna") { store.threads["a"] != nil }
        server.afterPay = { _ in
            server.emit(ServerEvent(type: "kassa", kassa: Loose([spend(180)])))
            server.emit(ServerEvent(type: "kassa", kassa: Loose([spend(18)])))
            try await Task.sleep(for: .milliseconds(150))
        }
        store.pay(spend(180))
        try await until("framme") { !store.waits("taxi") }
        XCTAssertEqual(store.purse.map(\.belopp), [18])
    }

    /// Biljetten jag nyss skickade går att öppna direkt i flygläge, fast den aldrig har hämtats tillbaka.
    func testSentFileOpensWithoutNetwork() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf, demo: false)
        defer { store.sleep() }
        try await until("trådarna") { store.threads["a"] != nil }
        store.go("a")
        let bytes = Data("boardingkort".utf8)
        store.draft.text = "Biljetten"
        store.draft.files = [PickedFile(name: "Biljett.pdf", blob: Blob(bytes))]
        store.send()
        try await until("skickad") { store.outbox.isEmpty && !store.papers.isEmpty }
        server.drop()
        let paper = try XCTUnwrap(store.papers.first)
        XCTAssertEqual(paper.name, "Biljett.pdf")
        let kept = await store.fetch(paper.path)
        XCTAssertEqual(kept, bytes)
        var flight = Flight(id: "ut", fran: .init(kod: "ARN", ort: "Stockholm", zon: "Europe/Stockholm"), till: .init(kod: "HAN", ort: "Hanoi", zon: "Asia/Ho_Chi_Minh"), lyfter: 0, landar: 1)
        XCTAssertEqual(store.tickets(of: flight), [])
        flight.biljett = [paper.path, "/api/files/bokning.png", "https://exempel.se/x.pdf"]
        XCTAssertEqual(store.tickets(of: flight).map(\.name), ["Biljett.pdf", "Biljett.png"])
        XCTAssertEqual(store.tickets(of: flight).map(\.isPicture), [false, true])
    }

    /// Byter man plan är det nästa flyg som gäller, annars ligger det som landade kvar en stund.
    func testWhichFlightIsUp() async throws {
        let hour = 3_600_000.0, now = 1_800_000_000_000.0
        func flight(_ id: String, _ from: Double, _ to: Double) -> Flight {
            Flight(id: id, fran: .init(kod: "AAA", ort: "A", zon: "Europe/Stockholm"), till: .init(kod: "BBB", ort: "B", zon: "Asia/Bangkok"), lyfter: now + from * hour, landar: now + to * hour)
        }
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("trådarna") { store.threads["a"] != nil }
        XCTAssertNil(store.flight(at: now))
        server.emit(ServerEvent(type: "flyg", flyg: Loose([flight("hem", 500, 512), flight("ett", 0, 10), flight("två", 13, 15)])))
        try await until("flygen") { store.flights.count == 3 }
        func up(_ hours: Double) -> String? { store.flight(at: now + hours * hour)?.id }
        XCTAssertEqual([up(-5), up(5), up(10.2), up(14), up(15.5), up(16), up(513)], ["ett", "ett", "två", "två", "två", "hem", "hem"])
    }

    /// Ett försök som väntar på wifi löser sig självt. Ett som har fastnat gör det inte.
    func testStuckRenewalIsNotCalledReady() throws {
        func read(_ text: String) throws -> Renewal { try JSONDecoder().decode(Renewal.self, from: Data(text.utf8)) }
        XCTAssertNil(try read(#"{"inloggad":true,"parkopplad":true,"fel":"Telefonen är inte på wifi just nu.","sort":"borta"}"#).stuck)
        XCTAssertNil(try read(#"{"inloggad":true,"parkopplad":true,"fel":null,"sort":null}"#).stuck)
        XCTAssertEqual(try read(#"{"inloggad":true,"parkopplad":true,"fel":"Telefonen har glömt servern.","sort":"parkoppling"}"#).stuck, "Telefonen har glömt servern.")
    }

    func testRefusedMessageStaysAndCanBeChanged() async throws {
        let server = FakeServer()
        server.refuses = "Filen är för stor."
        let store = Store(backend: server, shelf: shelf)
        try await until("trådarna") { store.threads["a"] != nil }
        store.go("a")
        store.draft.text = "Fråga nummer 3"
        store.send()
        try await until("nej från servern") { store.outbox.first?.problem != nil }
        let row = try XCTUnwrap(store.outbox.first?.id)
        XCTAssertEqual(store.journey(row), .refused("Filen är för stor."))
        XCTAssertEqual(store.list?.last?.text, "Fråga nummer 3")
        store.takeBack(row)
        XCTAssertEqual(store.draft.text, "Fråga nummer 3")
        XCTAssertTrue(store.outbox.isEmpty)
        XCTAssertEqual(store.list?.filter(\.mine).count, 0)
        store.sleep()
    }

    func testVoiceNeverWaitsForTheNetwork() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let store = Store(backend: server, shelf: shelf)
        await store.post("Köad", to: "a")
        let answer = await store.post("Sagt högt", to: "a", now: true)
        XCTAssertNil(answer)
        XCTAssertEqual(store.outbox.map(\.draft.text), ["Köad"])
        store.sleep()
    }

    func testTicksWaitAndLandOnTheNewestVersion() async throws {
        let server = FakeServer()
        try await readOnce(server)
        server.drop()
        let first = Store(backend: server, shelf: shelf)
        let seen = try XCTUnwrap(first.docs["a.lista"]?.text)
        first.toggle("a.lista", line: 2, seen: seen)
        XCTAssertEqual(first.docs["a.lista"]?.text, "- [ ] Pass\n- [ ] Laddare\n- [x] Pass")
        first.sleep()
        shelf.flush()
        // Under tiden har Duet lagt till en rad överst.
        server.doc.text = "- [ ] Visum\n" + server.doc.text
        server.doc.version += 1
        let second = Store(backend: server, shelf: shelf)
        XCTAssertEqual(second.docs["a.lista"]?.text, "- [ ] Pass\n- [ ] Laddare\n- [x] Pass")
        server.online = true
        second.wake()
        try await until("bocken sparad") { !server.saves.isEmpty }
        XCTAssertEqual(server.doc.text, "- [ ] Visum\n- [ ] Pass\n- [ ] Laddare\n- [x] Pass")
        try await until("samma i telefonen") { second.docs["a.lista"]?.text == server.doc.text }
        XCTAssertEqual(server.saves.count, 1)
        second.sleep()
    }

    func testServerFollowsThePhonesTimeZone() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: nil)
        try await until("inställningarna") { store.settings.name == "Kim" }
        try await until("telefonens zon") { store.settings.zon == TimeZone.current.identifier }
        store.followZone(TimeZone(identifier: "Asia/Ho_Chi_Minh")!)
        try await until("zonen på servern") { server.zones.last == "Asia/Ho_Chi_Minh" }
        let count = server.zones.count
        store.followZone(TimeZone(identifier: "Asia/Ho_Chi_Minh")!)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(server.zones.count, count)
        store.sleep()
    }

    func testShelfForgetsEverything() throws {
        shelf.save(Shelf.Known(settings: Settings(name: "Kim")))
        shelf.save(Shelf.Mine(home: "x", drafts: ["a": Draft(text: "Hej")]))
        shelf.flush()
        XCTAssertEqual(shelf.known()?.settings.name, "Kim")
        XCTAssertEqual(shelf.mine()?.drafts["a"]?.text, "Hej")
        shelf.clear()
        shelf.flush()
        XCTAssertNil(shelf.known())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testTicksHitTheRightRow() {
        let text = "# Lista\r\n- [ ] Mjölk\n- [x] Bröd\n* [ ] Mjölk"
        let tick = DocText.tick(text, line: 3, doc: "d")
        XCTAssertEqual(tick, Tick(doc: "d", label: "Mjölk", nth: 1, on: true))
        XCTAssertNil(DocText.tick(text, line: 0, doc: "d"))
        XCTAssertEqual(DocText.apply([tick!], to: "- [ ] Mjölk"), "- [ ] Mjölk")
        XCTAssertEqual(DocText.apply([Tick(doc: "d", label: "Bröd", nth: 0, on: false)], to: "- [x] Bröd"), "- [ ] Bröd")
    }

    func testOlderShelfKeepsDraftAndClientID() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = #"{"home":"","drafts":{"allt":{"text":"Hej"}},"outbox":[{"id":"c1","thread":"a","at":1,"draft":{"text":"Fråga"}}]}"#
        try Data(old.utf8).write(to: folder.appendingPathComponent("mitt.json"))
        let mine = try XCTUnwrap(shelf.mine())
        XCTAssertEqual(mine.drafts["allt"], Draft(text: "Hej"))
        XCTAssertEqual(mine.outbox, [Outgoing(id: "c1", thread: "a", at: 1, draft: Draft(text: "Fråga"))])
        XCTAssertTrue(mine.ticks.isEmpty)
    }

    func testBrokenFilesDoNotDestroyEachOtherOrTheirAttachments() throws {
        let photo = Blob(Data([4, 5]))
        shelf.save(Shelf.Mine(drafts: ["a": Draft(photos: [photo])]))
        shelf.flush()
        try Data("{".utf8).write(to: folder.appendingPathComponent("samtal.json"))
        XCTAssertNil(shelf.known())
        XCTAssertEqual(shelf.mine()?.drafts["a"]?.photos.first?.data, photo.data)
        try Data("{".utf8).write(to: folder.appendingPathComponent("mitt.json"))
        XCTAssertNil(shelf.mine())
        shelf.save(Shelf.Mine(drafts: ["a": Draft(text: "Nytt")]))
        XCTAssertEqual(shelf.mine()?.drafts["a"]?.text, "Nytt")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let archive = folder.appendingPathComponent(try XCTUnwrap(names.first { $0.hasPrefix("oläst-") }))
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent("bilagor/" + photo.name)), photo.data)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent("mitt.json")), Data("{".utf8))
    }

    func testBadAttachmentNeverSendsPartialMessage() async throws {
        let server = FakeServer()
        let file = Blob(Data([4, 5]))
        let item = Outgoing(id: "c1", thread: "allt", at: 2, draft: Draft(text: "Biljett", files: [PickedFile(name: "a.pdf", blob: file)]))
        shelf.save(Shelf.Mine(outbox: [item, item]))
        shelf.flush()
        try Data([1]).write(to: folder.appendingPathComponent("bilagor/" + file.name))
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("samtal öppnat") { store.here != nil }
        XCTAssertEqual(store.outbox.count, 1)
        XCTAssertNotNil(store.outbox.first?.problem)
        store.tryAgain(item.id)
        await Task.yield()
        XCTAssertTrue(server.attempts.isEmpty)
        store.takeBack(item.id)
        XCTAssertEqual(store.draft, Draft(text: "Biljett"))
    }

    func testFailedBlobWriteKeepsPreviousShelfAndStopsSend() async throws {
        let server = FakeServer()
        shelf.save(Shelf.Mine(drafts: ["allt": Draft(text: "Sparat")]))
        shelf.flush()
        try Data([0]).write(to: folder.appendingPathComponent("bilagor"))
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        store.draft.photos = [Blob(Data([1, 2]))]
        store.send()
        try await until("skrivfel visas") { store.outbox.first?.problem != nil }
        XCTAssertTrue(server.received.isEmpty)
        XCTAssertEqual(shelf.mine()?.drafts["allt"]?.text, "Sparat")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("bilagor"))
        store.tryAgain(try XCTUnwrap(store.outbox.first?.id))
        try await until("skickat efter ny skrivning") { store.outbox.isEmpty }
        XCTAssertEqual(server.received.count, 1)
    }

    func testTakeBackIsOneSaveEvenBeforeSleep() async throws {
        let server = FakeServer()
        server.refuses = "Nej"
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        store.draft = Draft(text: "Ångrar", photos: [Blob(Data([8]))])
        store.send()
        try await until("avslag") { store.outbox.first?.problem != nil }
        let row = try XCTUnwrap(store.outbox.first?.id)
        store.draft.reply = server.stored[0]
        store.takeBack(row)
        XCTAssertEqual(store.outbox.count, 1)
        store.draft.reply = nil
        store.takeBack(row)
        let saved = try XCTUnwrap(shelf.mine())
        XCTAssertEqual(saved.drafts["allt"]?.photos.first?.data, Data([8]))
        XCTAssertTrue(saved.outbox.isEmpty)
    }

    func testLoginKeepsQueueButNeverReplaysVoice() async throws {
        let server = FakeServer()
        server.failures["allt"] = .login
        let store = Store(backend: server, shelf: shelf)
        store.draft.text = "Behåll"
        store.send()
        let row = try XCTUnwrap(store.outbox.first?.id)
        try await until("utloggad") { !store.paired }
        XCTAssertEqual(shelf.mine()?.outbox.map(\.id), [row])
        server.failures = [:]
        let again = Store(backend: server, shelf: shelf)
        try await until("återkopplad") { again.outbox.isEmpty && again.list != nil }
        XCTAssertEqual(server.attempts, [row, row])
        server.failures["allt"] = .login
        let result = await again.post("Pratat", to: "allt", now: true)
        XCTAssertNil(result)
        XCTAssertTrue(shelf.mine()?.outbox.isEmpty ?? true)
    }

    func testEventConfirmsVoiceBeforeLostReply() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("lyssnar") { store.here != nil }
        var release: CheckedContinuation<Void, Never>?
        server.afterSend = { [weak server] message in
            server?.emit(ServerEvent(type: "message", message: message))
            await withCheckedContinuation { release = $0 }
            throw ServerError.unreachable
        }
        var answer: Message?
        let task = Task { answer = await store.post("Hör du?", to: "allt", now: true) }
        try await until("händelsen räcker") { answer != nil }
        release?.resume()
        task.cancel()
        await task.value
        XCTAssertEqual(answer?.id, "s1")
        XCTAssertTrue(store.outbox.isEmpty)
        XCTAssertEqual(store.list?.filter(\.mine).count, 1)
        XCTAssertTrue(shelf.mine()?.outbox.isEmpty ?? true)
    }

    func testPageConfirmsMessageWhileSending() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("lyssnar") { store.list != nil }
        var release: CheckedContinuation<Void, Never>?
        server.afterSend = { _ in await withCheckedContinuation { release = $0 } }
        store.draft.text = "Bara en"
        store.send()
        let row = try XCTUnwrap(store.outbox.first?.id)
        try await until("på servern") { release != nil }
        XCTAssertEqual(shelf.mine()?.outbox.first?.id, row)
        store.takeBack(row)
        XCTAssertTrue(store.draft.empty)
        server.afterSend = nil
        await store.post("Nästa", to: "allt")
        store.go("allt")
        try await until("sidan bekräftar") { store.outbox.isEmpty }
        server.emit(ServerEvent(type: "message", message: server.stored.first { $0.clientId == row }))
        release?.resume()
        await Task.yield()
        XCTAssertEqual(store.list?.map(\.text), ["Bara en", "Nästa"])
        XCTAssertEqual(server.attempts.filter { $0 == row }.count, 1)
    }

    func testOneThreadWaitsInOrderWhileAnotherGetsThrough() async throws {
        for status in [400, 409, 413, 500] {
            let server = FakeServer()
            server.failures["a"] = .refused(status, "Nej")
            let store = Store(backend: server, shelf: nil)
            defer { store.sleep() }
            // När servern hälsar skickas allt som väntar direkt. Det ska vara gjort innan försöken räknas.
            try await until("hälsningen") { store.threads["a"] != nil }
            await store.post("Först", to: "a")
            await store.post("Sedan", to: "a")
            await store.post("Oberoende", to: "allt")
            try await until("Allt framme") { server.received.count == 1 }
            let row = try XCTUnwrap(store.outbox.first?.id)
            XCTAssertEqual(store.outbox.map(\.draft.text), ["Först", "Sedan"])
            XCTAssertEqual(store.journey(row), status == 500 ? .waiting : .refused("Nej"))
            for _ in 0..<20 {
                server.emit(ServerEvent(type: "delta"))
                store.deliver()
            }
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(server.attempts.count, 2)
            server.failures = [:]
            store.tryAgain(row)
            try await until("båda framme") { store.outbox.isEmpty }
            XCTAssertEqual(server.received.compactMap { $0["text"] as? String }, ["Oberoende", "Först", "Sedan"])
            XCTAssertEqual(server.attempts.filter { $0 == row }.count, 2)
        }
    }

    func testDeletedThreadRescuesDraftAndQueueWithoutSendingToAllt() async throws {
        let server = FakeServer()
        server.failures["a"] = .refused(413, "Nej")
        let store = Store(backend: server, shelf: shelf)
        try await until("tråden") { store.threads["a"] != nil }
        store.go("a")
        await store.post("Köad", to: "a")
        store.draft.text = "Påbörjad"
        try await until("avslag") { store.outbox.first?.problem != nil }
        server.hasTrip = false
        server.emit(ServerEvent(type: "thread-gone", id: "a"))
        try await until("räddat") { store.at == "allt" && store.outbox.count == 2 }
        store.sleep()
        let again = Store(backend: server, shelf: shelf)
        defer { again.sleep() }
        try await until("hämtat") { again.settings.name == "Kim" }
        XCTAssertEqual(again.list?.filter(\.mine).map(\.text), ["Köad", "Påbörjad"])
        let row = try XCTUnwrap(again.outbox.first?.id)
        again.tryAgain(row)
        again.takeBack(row)
        XCTAssertEqual(again.draft.text, "Köad")
        XCTAssertTrue(server.received.isEmpty)
    }

    func testDeletedWhileClosedAndDraftBeyondFortyThreads() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        try await until("tråden") { store.threads["a"] != nil }
        store.drafts["a"] = Draft(text: "Resan")
        for index in 1...45 {
            let thread = ChatThread(id: "ny\(index)", title: "Ny", main: false, busy: false, status: nil, unread: 0,
                                    needs: false, updatedAt: 5000, last: "")
            server.emit(ServerEvent(type: "thread", thread: thread))
        }
        try await until("många trådar") { store.threads.count > 46 }
        store.sleep()
        server.hasTrip = false
        let again = Store(backend: server, shelf: shelf)
        defer { again.sleep() }
        XCTAssertNotNil(again.threads["a"])
        try await until("räddad") { again.outbox.first?.removed == true }
        XCTAssertEqual(again.list?.last?.text, "Resan")
        XCTAssertTrue(server.received.isEmpty)
    }

    func testLatePrefetchAfterSleepIsIgnored() async throws {
        let server = FakeServer()
        let page = try await server.open("a", before: nil)
        var release: CheckedContinuation<ThreadPage?, Never>?
        server.onOpen = { thread in
            guard thread == "a" else { return nil }
            return await withCheckedContinuation { release = $0 }
        }
        let store = Store(backend: server, shelf: shelf)
        try await until("hämtning pågår") { release != nil }
        store.sleep()
        release?.resume(returning: page)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(store.messages["a"])
        XCTAssertNil(shelf.known()?.messages["a"])
    }

    func testSearchPageConfirmsPendingAndCatchUpKeepsFinalEvent() async throws {
        let server = FakeServer()
        server.failures["a"] = .unreachable
        let store = Store(backend: server, shelf: nil)
        defer { store.sleep() }
        try await until("lyssnar") { store.list != nil }
        let sent = await store.post("Hitta", to: "a")
        let row = try XCTUnwrap(sent?.id)
        try await until("försökt") { store.journey(row) == .waiting }
        let real = Message(id: "äldre", threadId: "a", role: "me", at: 1, text: "Hitta", clientId: row)
        let thread = server.threads[1]
        server.around = ThreadPage(thread: thread, messages: [real, real], docs: [], more: false, newer: true)
        let hit = SearchHit(id: "träff", threadId: "a", thread: "Resan", messageId: real.id, at: 1, text: real.text, kind: "jag")
        let search = Task { await store.open(hit) }
        try await until("äldre sida") { store.parted.contains("a") }
        search.cancel()
        XCTAssertTrue(store.outbox.isEmpty)
        XCTAssertEqual(store.list?.map(\.row), [row])
        let live = Message(id: "svar", threadId: "a", role: "ai", at: 2, text: "Halv", streaming: true)
        var release: CheckedContinuation<ThreadPage?, Never>?
        server.onOpen = { _ in await withCheckedContinuation { release = $0 } }
        let catchUp = Task { await store.catchUp() }
        try await until("hämtar") { release != nil }
        var final = real
        final.text = "Ändrad"
        var complete = live
        complete.text = "Klar"
        complete.streaming = false
        server.emit(ServerEvent(type: "message", message: complete))
        server.emit(ServerEvent(type: "message", message: final))
        try await until("nyare händelse") { store.list?.first?.text == "Ändrad" }
        release?.resume(returning: ThreadPage(thread: thread, messages: [real, live], docs: [], more: false))
        await catchUp.value
        XCTAssertEqual(store.list?.map(\.text), ["Ändrad", "Klar"])
        XCTAssertFalse(store.parted.contains("a"))
    }

    func testTicksWithoutCachedDocumentWaitForServer() async throws {
        let server = FakeServer()
        let tick = Tick(doc: server.doc.id, label: "Pass", nth: 1, on: true)
        shelf.save(Shelf.Mine(ticks: [tick]))
        server.drop()
        let store = Store(backend: server, shelf: shelf)
        store.deliver()
        await Task.yield()
        store.sleep()
        XCTAssertEqual(shelf.mine()?.ticks, [tick])
        server.online = true
        store.wake()
        try await until("bocken kom fram") { server.saves.count == 1 }
        XCTAssertTrue(server.doc.text.hasSuffix("[x] Pass"))
        store.sleep()
    }

    func testTickConflictWithSameVersionPausesAndRetries() async throws {
        let server = FakeServer()
        var attempts = 0
        server.onSave = {
            attempts += 1
            if attempts == 1 { throw ServerError.refused(409, "Upptagen") }
        }
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("dokument") { store.docs[server.doc.id] != nil }
        store.toggle(server.doc.id, line: 0, seen: server.doc.text)
        try await until("försökt") { attempts > 0 }
        for _ in 0..<20 { store.deliver() }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(attempts, 1)
        try await until("automatiskt omförsök") { server.saves.count == 1 }
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(shelf.mine()?.ticks.isEmpty ?? true)
    }

    func testTickLoginFailureKeepsTick() async throws {
        let server = FakeServer()
        server.onSave = { throw ServerError.login }
        let store = Store(backend: server, shelf: shelf)
        try await until("dokument") { store.docs[server.doc.id] != nil }
        store.toggle(server.doc.id, line: 0, seen: server.doc.text)
        try await until("utloggad") { !store.paired }
        XCTAssertEqual(shelf.mine()?.ticks.first?.label, "Pass")
    }

    func testLastTimeZoneWinsEvenIfFirstUpdateFailsLate() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: nil)
        defer { store.sleep() }
        try await until("inställningar") { store.list != nil }
        let zones = ["Asia/Tokyo", "America/New_York", "Europe/London"].filter { $0 != TimeZone.current.identifier }
        var release: CheckedContinuation<Void, Never>?
        server.onZone = { zone in
            if zone == zones[0] {
                await withCheckedContinuation { release = $0 }
                throw ServerError.unreachable
            }
        }
        store.followZone(try XCTUnwrap(TimeZone(identifier: zones[0])))
        try await until("första zonen på väg") { release != nil }
        store.followZone(try XCTUnwrap(TimeZone(identifier: zones[1])))
        release?.resume()
        try await until("senaste zonen sparad") { server.zones.last == zones[1] }
        XCTAssertEqual(store.settings.zon, zones[1])
    }

    func testPendingMessageDoesNotHideServerNotification() throws {
        let name = "prov-" + UUID().uuidString
        let box = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { box.removePersistentDomain(forName: name) }
        let log = NewsLog(box: box)
        var thread = FakeServer().threads[0]
        thread.busy = true
        let received = Message(id: "s", threadId: "allt", role: "me", at: 100, text: "Mottagen", clientId: "c1")
        let pending = Outgoing(id: "c2", thread: "allt", at: 500, draft: Draft(text: "Köad")).message
        log.saw([thread], ["allt": [received, pending]])
        XCTAssertTrue(log.isOld("allt", 100))
        XCTAssertFalse(log.isOld("allt", 101))
    }

    func testFileReadLimitsAndBadPDF() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.txt")
        let pdf = folder.appendingPathComponent("a.pdf")
        try Data([1, 2, 3]).write(to: file)
        try Data([1]).write(to: pdf)
        try await Task.detached {
            XCTAssertThrowsError(try FilePick.read(file, limit: 2))
            XCTAssertEqual(try FilePick.read(file, limit: 3).data, Data([1, 2, 3]))
            XCTAssertThrowsError(try FilePick.read(pdf))
            try Data().write(to: file)
            XCTAssertThrowsError(try FilePick.read(file))
        }.value
    }

    func testLockedPDFIsRejected() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("låst.pdf")
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextUserPassword as String: "read", kCGPDFContextOwnerPassword as String: "owner"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 100), format: format)
        try renderer.writePDF(to: file) { $0.beginPage() }
        let locked = await Task.detached { () -> Bool in
            do { _ = try FilePick.read(file) } catch FilePick.Problem.locked { return true } catch {}
            return false
        }.value
        XCTAssertTrue(locked)
    }

    func testImageIsResizedAndNeverFallsThroughAsFile() async throws {
        let store = Store(backend: FakeServer(), shelf: nil)
        defer { store.sleep() }
        try await until("tråd") { store.here != nil }
        await store.attach("a.heic", Data([1, 2]), to: "allt")
        XCTAssertTrue(store.draft.empty)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 40))
        let image = renderer.pngData { $0.fill(CGRect(x: 0, y: 0, width: 1800, height: 40)) }
        await store.attach("a.png", image, to: "allt")
        let bytes = try XCTUnwrap(store.draft.photos.first?.data)
        XCTAssertEqual(Array(bytes.prefix(2)), [0xff, 0xd8])
        XCTAssertEqual(UIImage(data: bytes)?.size.width, 1600)
        XCTAssertEqual(FilePick.thumbnail(image, size: 96)?.size.width, 96)
    }

    func testScanAndMixedAttachmentsRespectLimits() async throws {
        let store = Store(backend: FakeServer(), shelf: nil)
        defer { store.sleep() }
        try await until("tråd") { store.here != nil }
        await store.attach("Stor.pdf", Data(count: FilePick.biggest + 1), to: "allt")
        XCTAssertTrue(store.draft.empty)
        store.draft.photos = [Blob(Data(count: 5_000_001))]
        await store.attach("Anteckningar.txt", Data(count: FilePick.biggest), to: "allt")
        XCTAssertTrue(store.draft.files.isEmpty)
    }

    func testPreviewOpensRightCopyAndOnlyRemovesItsOwnFiles() async throws {
        let server = FakeServer()
        server.failures["allt"] = .unreachable
        let store = Store(backend: server, shelf: nil)
        defer { store.sleep() }
        let other = try XCTUnwrap(Peek.write(Data([3]), "Andra.pdf"))
        defer { Peek.remove([other]) }
        store.draft.files = [1, 2].map { PickedFile(name: "Fil.txt", blob: Blob(Data([UInt8($0)]))) }
        store.send()
        let message = try XCTUnwrap(store.list?.last)
        let file = try XCTUnwrap(message.data.files?.last)
        await store.peek(file, of: message, index: 1)
        let url = try XCTUnwrap(store.peeking)
        XCTAssertEqual(try Data(contentsOf: url), Data([2]))
        store.closePeek()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testOlderConversationCacheAndExtremeDates() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let threads = FakeServer().threads
        let data = try JSONEncoder().encode(["threads": threads])
        try data.write(to: folder.appendingPathComponent("samtal.json"))
        XCTAssertEqual(shelf.known()?.threads, threads)
        var thread = threads[0]
        thread.updatedAt = 1e200
        XCTAssertEqual(Clock.date(thread.updatedAt).timeIntervalSince1970, 0)
        XCTAssertEqual(Clock.ago(thread.updatedAt), "okänd tid")
        let server = Server(base: try XCTUnwrap(URL(string: "https://example.invalid")), token: "")
        XCTAssertEqual(server.answerRequest(thread).url?.query, "efter=0")
    }

    func testDistinctFilePathsDoNotSharePreviewCache() {
        let a = PictureShelf.file("/api/files/a/Biljett.pdf")
        let b = PictureShelf.file("/api/files/b/Biljett.pdf")
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(PictureShelf.file("/api/files/Biljett.pdf").lastPathComponent, "Biljett.pdf")
    }

    func testAlreadyAcknowledgedItemIsNotSentAfterRestart() async throws {
        let server = FakeServer()
        let sent = Message(id: "server", threadId: "allt", role: "me", at: 1, text: "Redan framme", clientId: "c1")
        server.stored.append(sent)
        shelf.save(Shelf.Known(threads: server.threads, messages: ["allt": [sent]]))
        shelf.save(Shelf.Mine(outbox: [Outgoing(id: "c1", thread: "allt", at: 1, draft: Draft(text: sent.text))]))
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("uppdaterad") { store.settings.name == "Kim" }
        XCTAssertEqual(store.list, [sent])
        XCTAssertTrue(store.outbox.isEmpty)
        XCTAssertTrue(server.attempts.isEmpty)
    }

    func testVoiceIsNotPersistedDuringAnUnansweredRequest() async throws {
        let server = FakeServer()
        var release: CheckedContinuation<Void, Never>?
        server.afterSend = { _ in await withCheckedContinuation { release = $0 } }
        let store = Store(backend: server, shelf: shelf)
        try await until("hämtat") { store.list != nil }
        let task = Task { await store.post("Nu", to: "allt", now: true) }
        try await until("skickat") { release != nil }
        store.sleep()
        XCTAssertTrue(shelf.mine()?.outbox.isEmpty ?? true)
        task.cancel()
        try await until("avbrutet") { store.outbox.isEmpty }
        release?.resume()
        let result = await task.value
        XCTAssertNil(result)
    }

    func testRenameStaysInTheThreadThatWasBeingEdited() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: nil)
        defer { store.sleep() }
        try await until("trådar") { store.threads["a"] != nil }
        let other = ChatThread(id: "b", title: "Annan", main: false, busy: false, status: nil, unread: 0,
                               needs: false, updatedAt: 1, last: "")
        server.emit(ServerEvent(type: "thread", thread: other))
        try await until("andra tråden") { store.threads["b"] != nil }
        store.go("b")
        store.rename("Nytt namn", in: "a")
        XCTAssertEqual(store.threads["a"]?.title, "Nytt namn")
        XCTAssertEqual(store.here?.title, "Annan")
    }

    func testAttachmentInAlltBeforeFirstDownload() async {
        let server = FakeServer()
        server.drop()
        let store = Store(backend: server, shelf: nil)
        defer { store.sleep() }
        await store.attach("a.txt", Data([1]), to: "allt")
        XCTAssertEqual(store.draft.files.first?.name, "a.txt")
    }

    func testGoneEndsVoiceWhileHTTPStillWaits() async throws {
        let server = FakeServer()
        let store = Store(backend: server, shelf: shelf)
        defer { store.sleep() }
        try await until("tråden") { store.threads["a"] != nil }
        var release: CheckedContinuation<Void, Never>?
        server.afterSend = { _ in await withCheckedContinuation { release = $0 } }
        var ended = false
        let talk = Task {
            let result = await store.post("Nu", to: "a", now: true)
            XCTAssertNil(result)
            ended = true
        }
        try await until("svar dröjer") { release != nil }
        server.emit(ServerEvent(type: "thread-gone", id: "a"))
        try await until("samtalet avslutat") { ended }
        release?.resume()
        talk.cancel()
        await talk.value
        XCTAssertTrue(store.outbox.isEmpty)
        XCTAssertNil(store.messages["a"])
    }

    func testPinnedTripSurvivesCacheLimit() async throws {
        let server = FakeServer()
        server.doc.text = String(repeating: "a", count: 400_001)
        try await readOnce(server)
        XCTAssertEqual(shelf.known()?.docs.first?.text, server.doc.text)
    }

    func testHTTPStatusMapping() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid"))
        for code in [400, 401, 409, 413, 500] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
            XCTAssertThrowsError(try Server.check(response, Data(#"{"error":"Fel"}"#.utf8))) { error in
                let expected: ServerError = code == 401 ? .login : .refused(code, "Fel")
                XCTAssertEqual(error as? ServerError, expected)
            }
        }
    }

    func testBigTextHasOneLinePerPage() {
        XCTAssertEqual(BigText.lines(of: "## Hotellet\n\n- **Adress:** 12 Exempelgatan\n---\n"), ["Hotellet", "Adress: 12 Exempelgatan"])
    }

    func testDocumentBecomesPages() throws {
        let long = (1...120).map { "Stycke \($0) med lite text som räcker en bit över sidan." }.joined(separator: "\n\n")
        let doc = Doc(id: "d", threadId: "a", title: "Resplan", icon: "plan", text: long, updatedAt: 0, editing: false, version: 1)
        let url = try XCTUnwrap(Paper.pdf(doc))
        defer { Peek.remove([url]) }
        XCTAssertEqual(url.lastPathComponent, "Resplan.pdf")
        XCTAssertGreaterThan(CGPDFDocument(url as CFURL)?.numberOfPages ?? 0, 2)
    }
}
