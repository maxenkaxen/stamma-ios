import XCTest
@testable import Stamma

/// En påhittad server där nätet kan försvinna när som helst.
@MainActor
private final class FakeServer: Backend {
    var online = true
    /// Tar emot, men svaret kommer aldrig fram.
    var losesReply = false
    var refuses: String?
    var received: [[String: Any]] = []
    var zones: [String] = []
    var saves: [String] = []
    var doc = Doc(id: "a.lista", threadId: "a", title: "Packlista", icon: "lista", text: "- [ ] Pass\n- [ ] Laddare\n- [ ] Pass", updatedAt: 5, editing: false, version: 3)
    var stored: [Message] = [Message(id: "m1", threadId: "a", role: "ai", at: 1000, text: "Här är listan")]
    private var listeners: [AsyncThrowingStream<ServerEvent, Error>.Continuation] = []

    private func reach() throws { if !online { throw ServerError.unreachable } }

    func drop() {
        online = false
        listeners.forEach { $0.finish(throwing: ServerError.unreachable) }
        listeners = []
    }

    private var threads: [ChatThread] {
        [ChatThread(id: "allt", title: "Allt", main: true, busy: false, status: nil, unread: 0, needs: false, updatedAt: 900, last: "Hej"),
         ChatThread(id: "a", title: "Resan", main: false, busy: false, status: nil, unread: 0, needs: false, updatedAt: stored.last?.at ?? 0, last: "Här är listan")]
    }

    func state() async throws -> Snapshot {
        try reach()
        return Snapshot(threads: threads, memory: [], settings: Settings(name: "Kim", zon: zones.last ?? "Europe/Stockholm"), usage: nil, datorer: [],
                        fickan: ["a.lista"], fickdokument: [doc])
    }
    func open(_ thread: String, before: Double?) async throws -> ThreadPage {
        try reach()
        return ThreadPage(thread: threads.first { $0.id == thread }!, messages: thread == "a" ? stored : [], docs: thread == "a" ? [doc] : [], more: false)
    }
    func open(_ thread: String, around message: String) async throws -> ThreadPage { try await open(thread, before: nil) }
    func send(_ thread: String, _ body: [String: Any]) async throws -> Message {
        try reach()
        if let refuses { throw ServerError.refused(400, refuses) }
        let client = body["clientId"] as? String
        if let old = stored.first(where: { $0.clientId == client }) { return old }
        received.append(body)
        let message = Message(id: "s\(received.count)", threadId: thread, role: "me", at: Clock.now, text: body["text"] as? String ?? "", clientId: client)
        stored.append(message)
        if losesReply {
            losesReply = false
            throw ServerError.unreachable
        }
        return message
    }
    func save(doc id: String, text: String, version: Int) async throws -> Doc? {
        try reach()
        guard version == doc.version else { throw ServerError.refused(409, "Ändrat.") }
        saves.append(text)
        doc.text = text
        doc.version += 1
        return doc
    }
    func change(_ settings: [String: Any]) async throws {
        try reach()
        if let zone = settings["zon"] as? String { zones.append(zone) }
    }
    func events() async throws -> AsyncThrowingStream<ServerEvent, Error> {
        try reach()
        return AsyncThrowingStream { listener in
            listeners.append(listener)
            listener.yield(ServerEvent(type: "hello"))
        }
    }

    func create(title: String?, prompt: String?) async throws -> ChatThread { throw ServerError.unreachable }
    func patch(_ thread: String, _ body: [String: Any]) async throws { try reach() }
    func remove(_ thread: String) async throws {}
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
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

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

    func testBigTextHasOneLinePerPage() {
        XCTAssertEqual(BigText.lines(of: "## Hotellet\n\n- **Adress:** 12 Exempelgatan\n---\n"), ["Hotellet", "Adress: 12 Exempelgatan"])
    }

    func testDocumentBecomesPages() throws {
        let long = (1...120).map { "Stycke \($0) med lite text som räcker en bit över sidan." }.joined(separator: "\n\n")
        let doc = Doc(id: "d", threadId: "a", title: "Resplan", icon: "plan", text: long, updatedAt: 0, editing: false, version: 1)
        let url = try XCTUnwrap(Paper.pdf(doc))
        XCTAssertEqual(url.lastPathComponent, "Resplan.pdf")
        XCTAssertGreaterThan(CGPDFDocument(url as CFURL)?.numberOfPages ?? 0, 2)
    }
}
