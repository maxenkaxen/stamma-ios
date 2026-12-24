import Network
import XCTest
@testable import Stamma

/// En liten server på en riktig lina, så att appens egen nätkod provas: långt borta, avbrott mitt i ett svar,
/// besked som försvinner på vägen och en lina som har dött utan att det märks.
private final class LineServer: @unchecked Sendable {
    private final class Line {
        let way: NWConnection
        var waiting: [Data] = []
        var streaming = false
        /// Inget kommer fram åt något håll, men ingen får veta det.
        var dead = false
        init(_ way: NWConnection) { self.way = way }
    }

    private static let words = "Bussen går klockan sju och tar två timmar så var klar i god tid".components(separatedBy: " ")
    static let answer = words.joined(separator: " ")

    /// Halva rundturen i sekunder, och byte i sekunden mot telefonen.
    private let lag: Double
    private let rate: Double
    /// Vad en ny lina kostar: två rundturer, om inget annat sägs.
    private let dial: Double
    private let queue = DispatchQueue(label: "lina")
    private var listener: NWListener?
    private var lines: [Line] = []
    private var rows: [[String: Any]] = []
    private var busy = false
    private var free = Date.distantPast
    private var pulse: DispatchSourceTimer?
    private var losing = 0
    private var hellos = 0
    private var holding = false
    private var deaf = Date.distantPast
    private var cut: Int?
    private(set) var port: UInt16 = 0

    init(lag: Double, rate: Double, dial: Double?, rows: Int) {
        self.lag = lag
        self.rate = rate
        self.dial = dial ?? lag * 4
        let start = Self.now - 3_600_000
        for number in 0..<rows { self.rows.append(row(number % 2 == 0 ? "me" : "ai", "Rad nummer \(number) om bussen, hotellet och vad vi ska äta i kväll.", nil, start + Double(number) * 1000)) }
    }

    func open(port: UInt16 = 0) throws {
        let way = NWParameters.tcp
        way.allowLocalEndpointReuse = true
        let listener = try NWListener(using: way, on: NWEndpoint.Port(rawValue: port) ?? .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.take($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let number = listener.port?.rawValue else { throw ServerError.unreachable }
        let pulse = DispatchSource.makeTimerSource(queue: queue)
        pulse.schedule(deadline: .now() + 8, repeating: 8)
        pulse.setEventHandler { [weak self] in self?.lines.filter(\.streaming).forEach { self?.chunk($0, ": ping\n\n") } }
        pulse.resume()
        queue.sync {
            self.port = number
            self.listener = listener
            self.pulse = pulse
        }
    }

    func close() {
        queue.sync {
            listener?.cancel()
            pulse?.cancel()
            lines.forEach { $0.way.forceCancel() }
            lines = []
        }
    }

    /// Så många besked om mottagna meddelanden försvinner på vägen.
    func lose(_ count: Int) { queue.sync { losing = count } }
    /// Linan bryts efter så här många ord av nästa svar.
    func cut(after words: Int) { queue.sync { cut = words } }
    /// De linor som är uppe tystnar för gott, och även de som rings upp den närmaste stunden.
    func kill(for seconds: Double = 0) {
        queue.sync {
            lines.forEach { $0.dead = true }
            deaf = Date().addingTimeInterval(seconds)
        }
    }
    /// Alla får ringa upp men ingen får svar, som på ett hotellnät där man inte har loggat in.
    func hold(_ on: Bool) { queue.sync { holding = on } }
    var greetings: Int { queue.sync { hellos } }
    var received: [String] { queue.sync { rows.filter { $0["clientId"] != nil }.compactMap { $0["text"] as? String } } }

    // MARK: Linan

    private func take(_ way: NWConnection) {
        let line = Line(way)
        line.dead = holding || Date() < deaf
        lines.append(line)
        way.start(queue: queue)
        queue.asyncAfter(deadline: .now() + dial) { self.read(line, Data()) }
    }

    private func read(_ line: Line, _ old: Data) {
        line.way.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self, !line.dead else { return }
            var all = old + (data ?? Data())
            while let (head, body, rest) = Self.split(all) {
                all = rest
                self.queue.asyncAfter(deadline: .now() + self.lag) { self.answer(line, head, body) }
            }
            if done || error != nil { return self.lines.removeAll { $0 === line } }
            self.read(line, all)
        }
    }

    private static func split(_ data: Data) -> (head: String, body: Data, rest: Data)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        let length = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
        let size = length.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        guard data.endIndex - end.upperBound >= size else { return nil }
        let stop = end.upperBound + size
        return (head, Data(data[end.upperBound..<stop]), Data(data[stop..<data.endIndex]))
    }

    /// Varje bit väntar på sin tur, i den takt som linan orkar.
    private func write(_ line: Line, _ data: Data) {
        free = max(free, Date()).addingTimeInterval(Double(data.count) / rate)
        line.waiting.append(data)
        queue.asyncAfter(deadline: .now() + free.timeIntervalSinceNow + lag) {
            guard !line.waiting.isEmpty else { return }
            let next = line.waiting.removeFirst()
            if !line.dead { line.way.send(content: next, completion: .idempotent) }
        }
    }

    private func drop(_ line: Line) {
        line.way.forceCancel()
        lines.removeAll { $0 === line }
    }

    // MARK: Svaren

    private func answer(_ line: Line, _ head: String, _ body: Data) {
        guard !line.dead else { return }
        let first = head.components(separatedBy: " ")
        let path = first.count > 1 ? first[1] : ""
        if path.hasPrefix("/api/events") {
            line.streaming = true
            hellos += 1
            write(line, Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))
            let whole = json(["state": state, "sida": page]) as NSData
            event("hello", ["paket": ((try? whole.compressed(using: .zlib)) as Data?)?.base64EncodedString() ?? ""], to: line)
        } else if first[0] == "POST", path.hasSuffix("/messages") {
            let asked = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let client = asked["clientId"] as? String ?? ""
            let known = rows.first { $0["clientId"] as? String == client }
            let mine = known ?? row("me", asked["text"] as? String ?? "", client)
            if losing > 0 {
                losing -= 1
                drop(line)
            } else { reply(line, ["message": mine]) }
            if known == nil {
                rows.append(mine)
                tell("message", ["message": mine])
                talk()
            }
        } else if path.hasPrefix("/api/state") {
            reply(line, state)
        } else {
            reply(line, path.hasPrefix("/api/threads/") ? page : [:])
        }
    }

    private func talk() {
        busy = true
        let place = rows.count
        var answer = row("ai", "", nil)
        answer["streaming"] = true
        rows.append(answer)
        tell("thread", ["thread": thread])
        tell("message", ["message": answer])
        for (number, word) in Self.words.enumerated() {
            queue.asyncAfter(deadline: .now() + 0.4 + Double(number) * 0.15) { [weak self] in self?.say(word, number, place) }
        }
    }

    private func say(_ word: String, _ number: Int, _ place: Int) {
        let more = (number == 0 ? "" : " ") + word
        rows[place]["text"] = (rows[place]["text"] as? String ?? "") + more
        tell("delta", ["id": rows[place]["id"] ?? "", "threadId": "allt", "text": more])
        if cut == number {
            cut = nil
            lines.filter(\.streaming).forEach(drop)
        }
        guard number == Self.words.count - 1 else { return }
        rows[place]["streaming"] = false
        busy = false
        tell("message", ["message": rows[place]])
        tell("thread", ["thread": thread])
    }

    private static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    private func row(_ role: String, _ text: String, _ client: String?, _ at: Double = LineServer.now) -> [String: Any] {
        var row: [String: Any] = ["id": "r\(rows.count)", "threadId": "allt", "role": role, "kind": "text", "at": at, "text": text, "data": [String: Any](), "streaming": false]
        row["clientId"] = client
        return row
    }
    private var thread: [String: Any] {
        ["id": "allt", "title": "Allt", "main": true, "busy": busy, "unread": 0, "needs": false, "updatedAt": rows.last?["at"] ?? 0, "last": rows.last?["text"] ?? ""]
    }
    private var state: [String: Any] {
        ["threads": [thread], "memory": [Any](), "settings": ["name": "Kim", "effort": "low", "brief": ["on": false, "time": "07:30"]] as [String: Any], "datorer": [Any]()]
    }
    private var page: [String: Any] { ["thread": thread, "messages": rows, "docs": [Any](), "more": false] }

    private func json(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }

    private func reply(_ line: Line, _ value: [String: Any]) {
        let data = json(value)
        write(line, Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\n\r\n".utf8) + data)
    }
    private func tell(_ type: String, _ contents: [String: Any]) { lines.filter(\.streaming).forEach { event(type, contents, to: $0) } }
    private func event(_ type: String, _ contents: [String: Any], to line: Line) {
        chunk(line, "data: " + String(decoding: json(contents.merging(["type": type]) { $1 }), as: UTF8.self) + "\n\n")
    }
    private func chunk(_ line: Line, _ text: String) {
        let data = Data(text.utf8)
        write(line, Data((String(data.count, radix: 16) + "\r\n").utf8) + data + Data("\r\n".utf8))
    }
}

@MainActor
final class LineTests: XCTestCase {
    private var server: LineServer!
    private var store: Store!

    private func begin(lag: Double = 0.02, rate: Double = 1_000_000, dial: Double? = nil, rows: Int = 2, holding: Bool = false) async throws {
        let rules = Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        try XCTSkipUnless(rules?["NSAllowsLocalNetworking"] as? Bool == true, "Bara provbygget får prata http med den egna datorn.")
        server = LineServer(lag: lag, rate: rate, dial: dial, rows: rows)
        try server.open()
        server.hold(holding)
        store = Store(backend: Server(base: try XCTUnwrap(URL(string: "http://localhost:\(server.port)")), token: "prov"), shelf: nil)
        if !holding { try await wait("samtalet syns", 30, under: 5 + lag * 8) { (self.store.list?.count ?? 0) >= rows } }
    }

    override func tearDown() async throws {
        store?.sleep()
        server?.close()
        store = nil
        server = nil
    }

    private func wait(_ what: String, _ most: Double, under good: Double, _ ready: () -> Bool) async throws {
        let began = Date()
        while !ready() {
            guard Date().timeIntervalSince(began) < most else { return XCTFail("Hände aldrig: " + what) }
            try await Task.sleep(for: .milliseconds(20))
        }
        let took = Date().timeIntervalSince(began)
        print("FELSÖK \(name) \(what): \(String(format: "%.1f", took)) s")
        XCTAssertLessThan(took, good, what)
    }

    private func write(_ text: String) {
        store.draft.text = text
        store.send()
        XCTAssertEqual(store.list?.last?.text, text, "Den egna bubblan ska synas direkt")
    }

    private var answered: Bool {
        guard let last = store.list?.last else { return false }
        return !last.mine && !last.streaming && last.text == LineServer.answer
    }

    private func once(_ text: String) {
        XCTAssertEqual(server.received, [text])
        XCTAssertEqual(store.list?.filter { $0.mine && $0.text == text }.count, 1)
        XCTAssertEqual(store.list?.filter { $0.text == LineServer.answer }.count, 1)
        XCTAssert(store.outbox.isEmpty)
    }

    /// Hanoi till Stockholm på ett segt hotellnät: 450 ms fram och tillbaka och en halv megabit.
    func testFarAway() async throws {
        try await begin(lag: 0.225, rate: 60_000, rows: 60)
        write("När går bussen?")
        try await wait("framme", 20, under: 3) { store.outbox.isEmpty }
        try await wait("hela svaret", 20, under: 6) { answered }
        once("När går bussen?")
    }

    func testCutInTheMiddle() async throws {
        try await begin(lag: 0.1)
        server.cut(after: 5)
        write("När går bussen?")
        try await wait("hela svaret trots avbrott", 60, under: 8) { answered }
        once("När går bussen?")
    }

    func testReceiptNeverArrives() async throws {
        try await begin(lag: 0.1)
        server.lose(1)
        write("När går bussen?")
        try await wait("framme trots tappat besked", 90, under: 8) { store.outbox.isEmpty }
        try await wait("hela svaret", 20, under: 6) { answered }
        once("När går bussen?")
    }

    func testSendsWhenTheServerIsBack() async throws {
        try await begin()
        let port = server.port
        server.close()
        write("När går bussen?")
        try await wait("märker att nätet är borta", 20, under: 5) { store.offline }
        try await Task.sleep(for: .seconds(14))
        XCTAssertEqual(store.outbox.count, 1)
        try server.open(port: port)
        try await wait("linan är tillbaka", 40, under: 12) { !store.offline }
        try await wait("framme när linan är tillbaka", 60, under: 1.5) { store.outbox.isEmpty }
        try await wait("hela svaret", 20, under: 6) { answered }
        once("När går bussen?")
    }

    func testHotelNetBeforeSigningIn() async throws {
        try await begin(holding: true)
        try await wait("märker att ingen svarar", 60, under: 10) { store.offline }
        server.hold(false)
        try await wait("linan är uppe", 60, under: 22) { !store.offline && store.list != nil }
        write("När går bussen?")
        try await wait("hela svaret", 20, under: 6) { answered }
        once("När går bussen?")
    }

    /// Tre sekunder fram och tillbaka är plågsamt men inte trasigt. Då ska appen vänta och inte börja om.
    /// På riktigt åker allt på en lina som redan är uppe, så här kostar en ny ingenting.
    func testVerySlowIsNotDead() async throws {
        try await begin(lag: 1.5, rate: 12_000, dial: 0)
        let before = server.greetings
        store.ready()
        write("När går bussen?")
        try await wait("hela svaret", 60, under: 20) { answered }
        XCTAssertEqual(server.greetings, before, "Linan ska inte startas om")
        XCTAssertFalse(store.offline)
        once("När går bussen?")
    }

    /// Linan ser hel ut men är död, som efter en stund med dålig täckning.
    func testDeadLineWhenWriting() async throws {
        try await begin()
        server.kill(for: 3)
        write("När går bussen?")
        try await wait("framme på en ny lina", 100, under: 14) { store.outbox.isEmpty }
        try await wait("hela svaret", 60, under: 8) { answered }
        once("När går bussen?")
    }

    /// Redan första bokstaven märker att linan är död. Då är en ny ofta uppe innan man har skrivit klart.
    func testDeadLineWhileTyping() async throws {
        try await begin()
        server.kill(for: 5)
        store.draft.text = "När"
        store.ready()
        try await Task.sleep(for: .seconds(4))
        write("När går bussen?")
        try await wait("framme på en ny lina", 100, under: 6) { store.outbox.isEmpty }
        try await wait("hela svaret", 60, under: 8) { answered }
        once("När går bussen?")
    }

    func testDeadLineInTheMiddle() async throws {
        try await begin()
        write("När går bussen?")
        try await wait("svaret börjar", 20, under: 3) { store.list?.last.map { !$0.mine && $0.text.count > 8 } ?? false }
        server.kill()
        try await wait("resten på en ny lina", 100, under: 26) { answered }
        once("När går bussen?")
    }
}
