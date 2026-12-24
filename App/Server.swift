import Foundation
import os

/// Adressen och koden som kopplar telefonen, från en länk eller från det man skriver.
struct PairLink: Equatable {
    let base: URL
    let code: String

    /// `stamma://koppla?adress=https://exempel.ts.net:10000&kod=123456` eller `https://exempel.ts.net:10000/?kod=123456`.
    init?(link: String) {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let items = parts.queryItems ?? []
        let code = items.first { $0.name == "kod" }?.value ?? ""
        if parts.scheme == "stamma" {
            guard parts.host == "koppla", let address = items.first(where: { $0.name == "adress" })?.value else { return nil }
            self.init(address: address, code: code)
        } else {
            self.init(address: link, code: code)
        }
    }

    init?(address: String, code: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }),
              let parts = URLComponents(string: text), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil else { return nil }
        var base = URLComponents()
        base.scheme = "https"
        base.host = host
        base.port = parts.port
        guard let url = base.url else { return nil }
        self.base = url
        self.code = code
    }
}

extension Server {
    func rightNow() async throws -> RightNow { try await rightNow(12) }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(T.self, from: await load("GET", path))
    }

    private struct MessageReply: Decodable {
        let message: Message
        var thread: ChatThread?
    }
    private struct ThreadReply: Decodable { let thread: ChatThread }

    static func pair(_ link: PairLink) async throws -> Server {
        struct Reply: Decodable { let token: String }
        var request = Server(base: link.base, token: "").request("POST", "/api/pair", ["code": link.code, "app": true])
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await Server.line.data(for: request) } catch { throw ServerError.unreachable }
        if (response as? HTTPURLResponse)?.statusCode == 401 { throw ServerError.refused(401, "Koden stämmer inte.") }
        try check(response, data)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return Server(base: link.base, token: reply.token)
    }

    func state() async throws -> Snapshot { try await get("/api/state") }

    /// Samtalet runt ett meddelande långt bak, från en sökning.
    func open(_ thread: String, around message: String) async throws -> ThreadPage {
        try await get("/api/threads/\(thread)?kring=\(message)")
    }

    func open(_ thread: String, before: Double? = nil) async throws -> ThreadPage {
        let tail = before.map { "?before=\(Int64(exactly: $0.rounded(.towardZero)) ?? 0)" } ?? ""
        return try await get("/api/threads/\(thread)" + tail)
    }

    func create(title: String? = nil, prompt: String? = nil) async throws -> ChatThread {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let prompt { body["prompt"] = prompt }
        let data = try await load("POST", "/api/threads", body)
        return try JSONDecoder().decode(ThreadReply.self, from: data).thread
    }

    func patch(_ thread: String, _ body: [String: Any]) async throws { try await load("PATCH", "/api/threads/\(thread)", body) }
    func remove(_ thread: String) async throws { try await load("DELETE", "/api/threads/\(thread)") }
    func stop(_ thread: String) async throws { try await load("POST", "/api/threads/\(thread)/stop", [:]) }

    func send(_ thread: String, _ body: [String: Any]) async throws -> Message {
        let data = try await load("POST", "/api/threads/\(thread)/messages", body)
        return try JSONDecoder().decode(MessageReply.self, from: data).message
    }

    func pace(_ rows: [Pace.Row]) async { _ = try? await load("POST", "/api/matt", ["rader": rows.map { ["vad": $0.vad, "ms": $0.ms] }]) }

    /// När händelserna senast hördes av. Serverns hjärtslag räknas också.
    static let heard = OSAllocatedUnfairLock(initialState: Date.distantPast)

    /// En ensam bild skickas som den är. Som text i JSON blir den en tredjedel större.
    /// Ren text kvitteras på en gång. Dröjer det är linan troligen död, och samma meddelande kan skickas om utan att det kommer två gånger.
    func send(_ item: Outgoing) async throws -> Message {
        guard item.draft.attached > 0 else {
            let data = try await load("POST", "/api/threads/\(item.thread)/messages", item.body, patience: min(60, 10 + Double(item.tries) * 10))
            return try JSONDecoder().decode(MessageReply.self, from: data).message
        }
        guard item.draft.photos.count == 1, item.draft.files.isEmpty, let photo = item.draft.photos.first?.data,
              let about = try? JSONSerialization.data(withJSONObject: item.about), about.count < 4000 else { return try await send(item.thread, item.body) }
        var sending = request("POST", "/api/threads/\(item.thread)/messages")
        sending.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        sending.setValue(about.base64EncodedString(), forHTTPHeaderField: "X-Duet")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await Self.line.upload(for: sending, from: photo) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        try Self.check(response, data)
        return try JSONDecoder().decode(MessageReply.self, from: data).message
    }

    func act(_ message: String, _ body: [String: Any]) async throws -> (message: Message, thread: ChatThread?) {
        let data = try await load("POST", "/api/messages/\(message)", body)
        let reply = try JSONDecoder().decode(MessageReply.self, from: data)
        return (reply.message, reply.thread)
    }

    func save(doc: String, text: String, version: Int) async throws -> Doc? {
        struct Reply: Decodable { var doc: Doc? }
        let data = try await load("POST", "/api/docs/\(doc)", ["text": text, "version": version])
        return try? JSONDecoder().decode(Reply.self, from: data).doc
    }
    func pocket(_ docs: [String]) async throws { try await load("POST", "/api/fickan", ["docs": docs]) }
    func forget(_ memory: String) async throws { try await load("DELETE", "/api/memory/\(memory)") }
    func change(_ settings: [String: Any]) async throws { try await load("PATCH", "/api/settings", settings) }
    func change(routine id: String, _ body: [String: Any]) async throws { try await load("PATCH", "/api/rutiner/\(id)", body) }
    func remove(routine id: String) async throws { try await load("DELETE", "/api/rutiner/\(id)") }
    func remove(card id: String) async throws {
        try await load("DELETE", "/api/kort/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    }
    func remove(flight id: String) async throws {
        try await load("DELETE", "/api/flyg/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    }
    func purse(_ change: PurseChange) async throws -> [Spend] {
        struct Reply: Decodable { let kassa: Loose<Spend> }
        let data = if let spend = change.spend { try await load("POST", "/api/kassa", spend.body.merging(["nyckel": change.key]) { $1 }) } else {
            try await load("DELETE", "/api/kassa/" + (change.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + "?nyckel=" + change.key)
        }
        return try JSONDecoder().decode(Reply.self, from: data).kassa.items
    }
    func search(_ words: String) async throws -> [SearchHit] {
        struct Reply: Decodable { let hits: [SearchHit] }
        return try JSONDecoder().decode(Reply.self, from: await load("POST", "/api/sok", ["q": words])).hits
    }
    /// Nil: sluta dela.
    func calendar(_ events: [[String: Any]]?) async throws {
        if let events { try await load("POST", "/api/kalender", ["events": events]) } else { try await load("DELETE", "/api/kalender") }
    }
    /// En guide i Safari där adressen och nyckeln till Bark kopieras. Länken gäller i ett dygn.
    func barkGuide() async throws -> URL? {
        struct Reply: Decodable { let link: URL }
        return try JSONDecoder().decode(Reply.self, from: await load("POST", "/api/bark", [:])).link
    }
    func forgetLogins() async throws { try await load("DELETE", "/api/inloggningar") }
    /// Utan fil tas det hämtade minnet bort.
    func claudeMemory(_ name: String?, _ data: Data?) async throws -> ClaudeMemory? {
        struct Reply: Decodable { let claude: ClaudeMemory? }
        let raw: Data
        if let name, let data {
            raw = try await load("POST", "/api/claude-minne", ["name": name, "data": data.base64EncodedString()])
        } else { raw = try await load("DELETE", "/api/claude-minne") }
        return try JSONDecoder().decode(Reply.self, from: raw).claude
    }
    func file(_ path: String) async throws -> Data { try await load("GET", path) }

    func home() async throws -> HomeState { try await get("/api/hem") }
    func home(do command: String) async throws -> HomeState {
        try JSONDecoder().decode(HomeState.self, from: await load("POST", "/api/hem", ["gor": command]))
    }
    func homePicture() async throws -> Data { try await load("GET", "/api/hem/bild") }

    /// `signal`: Genvägar väckte appen efter en signal från servern.
    func notices(seen: [String], signal: Bool = false) async throws -> News {
        try JSONDecoder().decode(News.self, from: await load("POST", "/api/notiser", ["sedda": seen, "signal": signal, "samtal": true]))
    }
    /// Appen tar hand om de här nyheterna. Svarar med dem som Bark redan har visat.
    func claim(_ ids: [String]) async throws -> [String] {
        struct Reply: Decodable { let redan: [String] }
        var asking = request("POST", "/api/notiser/visad", ["ids": ids])
        asking.timeoutInterval = 6
        let (data, response) = try await Server.line.data(for: asking)
        try Self.check(response)
        return try JSONDecoder().decode(Reply.self, from: data).redan
    }
    /// Svarar när något nytt har hänt, annars tomt efter fyra minuter. `pulse` körs varje gång servern hör av sig.
    func awaitNotices(seen: [String], pulse: @MainActor () -> Void) async throws -> News {
        var data = Data()
        do {
            let (bytes, response) = try await Self.waiting.bytes(for: request("POST", "/api/notiser", ["sedda": seen, "vanta": true, "samtal": true]))
            try Self.check(response)
            for try await byte in bytes {
                if data.isEmpty { await pulse() }
                // Servern skickar mellanslag medan den väntar.
                if byte != 0x20 || !data.isEmpty { data.append(byte) }
            }
        } catch let error as ServerError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        return try JSONDecoder().decode(News.self, from: data)
    }
    /// Servern hör av sig var 50:e sekund. Tystnad i två minuter betyder att linjen är död.
    private static let waiting: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        // Fortsätter av sig själv när nätet är tillbaka.
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 10 * 60
        return URLSession(configuration: config)
    }()
    func answerRequest(_ thread: ChatThread) -> URLRequest {
        request("GET", "/api/threads/\(thread.id)/svar?efter=\(Int64(exactly: thread.updatedAt.rounded(.towardZero)) ?? 0)")
    }

    // MARK: Webbläsaren

    func machine(_ thread: String, _ action: String) async throws -> Machine {
        struct Reply: Decodable { let dator: Machine }
        let data = try await load("POST", "/api/dator/\(thread)", ["action": action])
        return try JSONDecoder().decode(Reply.self, from: data).dator
    }

    struct InputReply: Decodable {
        var typing: Bool?
        var secret: Bool?
        var fill: String?
    }

    @discardableResult
    func input(_ thread: String, _ body: [String: Any]) async throws -> InputReply {
        let data = try await load("POST", "/api/dator/\(thread)/input", body)
        return try JSONDecoder().decode(InputReply.self, from: data)
    }

    func picture(_ thread: String) async throws -> Data { try await load("GET", "/api/dator/\(thread)/bild") }

    // MARK: Strömmar

    /// Servern hör av sig minst var 20:e sekund, och var åttonde på händelserna. Är det tyst längre är linjen död.
    func stream(_ method: String, _ path: String, _ body: [String: Any]? = nil, patience: TimeInterval = 45) async throws -> URLSession.AsyncBytes {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        var asking = request(method, path, body)
        asking.timeoutInterval = patience
        do {
            (bytes, response) = try await Self.line.bytes(for: asking)
        } catch {
            throw ServerError.unreachable
        }
        try Self.check(response)
        return bytes
    }

    /// Bilderna från webbläsaren när de kommer: fyra byte med längden och sedan en jpeg. Läses i hela stycken,
    /// eftersom en byte i taget skulle ta för mycket av telefonens kraft.
    func live(_ thread: String) -> AsyncThrowingStream<Data, Error> {
        let request = request("GET", "/api/dator/\(thread)/live")
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            let reader = FrameReader(continuation)
            let config = URLSessionConfiguration.ephemeral
            // Servern skickar en bild minst var tionde sekund även när inget händer.
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 24 * 3600
            let session = URLSession(configuration: config, delegate: reader, delegateQueue: nil)
            let task = session.dataTask(with: request)
            continuation.onTermination = { _ in
                task.cancel()
                session.invalidateAndCancel()
            }
            task.resume()
        }
    }
}

extension Server {
    func interpreter(_ talk: String, on: Bool) async {
        guard !Task.isCancelled else { return }
        var asking = request("POST", "/api/tolka", on ? ["samtal": talk] : ["samtal": talk, "slut": true])
        asking.timeoutInterval = 6
        _ = try? await Server.line.data(for: asking)
    }

    func account(_ body: [String: Any]?) async throws -> ClaudeAccount {
        let data = try await load(body == nil ? "GET" : "POST", "/api/konto", body)
        return try JSONDecoder().decode(ClaudeAccount.self, from: data)
    }
    func watched() async throws -> [Watched] {
        struct Reply: Decodable { let lappar: [Watched] }
        return try JSONDecoder().decode(Reply.self, from: await load("GET", "/api/lappar")).lappar
    }
    func forget(watched id: String) async throws {
        do { try await load("DELETE", "/api/lappar/\(id)") }
        catch ServerError.refused(404, _) { return }
    }

    func translate(_ talk: String, to language: String, _ text: String) async throws -> String {
        try Task.checkCancellation()
        struct Reply: Decodable { let text: String }
        var asking = request("POST", "/api/tolka", ["samtal": talk, "till": language, "text": text])
        // Den andra står och väntar, så hellre ett besked än en lång tystnad.
        asking.timeoutInterval = 20
        let data: Data
        let response: URLResponse
        do { (data, response) = try await Server.line.data(for: asking) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        try Task.checkCancellation()
        try Self.check(response, data)
        return try JSONDecoder().decode(Reply.self, from: data).text
    }
}

/// Delar upp strömmen i bilder. Nätet delar datan var som helst.
struct FrameSplitter {
    private var buffer = Data()

    /// Nil betyder att strömmen är trasig.
    mutating func add(_ data: Data) -> [Data]? {
        buffer.append(data)
        var frames: [Data] = []
        while buffer.count >= 4 {
            let head = [UInt8](buffer.prefix(4))
            let size = head.reduce(0) { $0 << 8 | Int($1) }
            guard size > 0, size < 8_000_000 else { return nil }
            guard buffer.count >= 4 + size else { break }
            frames.append(Data(buffer.dropFirst(4).prefix(size)))
            buffer = Data(buffer.dropFirst(4 + size))
        }
        return frames
    }
}

private final class FrameReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var splitter = FrameSplitter()

    init(_ continuation: AsyncThrowingStream<Data, Error>.Continuation) { self.continuation = continuation }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            try Server.check(response)
            completionHandler(.allow)
        } catch {
            continuation.finish(throwing: error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let frames = splitter.add(data) else {
            dataTask.cancel()
            return
        }
        for frame in frames { continuation.yield(frame) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
}
