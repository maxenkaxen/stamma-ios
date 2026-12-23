import AppIntents
import Foundation
import WidgetKit

/// En fäst lista med rutor att bocka av.
struct ListCard: Codable, Equatable {
    struct Row: Equatable, Identifiable {
        let id: Int
        let label: String
        let done: Bool
        let tick: Tick
    }
    let id: String
    let threadId: String
    let title: String
    var text: String
    var version: Int

    var rows: [Row] {
        DocText.ticks(text, doc: id).map { Row(id: $0.line, label: DocText.stripInline($0.tick.label), done: !$0.tick.on, tick: $0.tick) }
    }
    /// Det som är kvar först, i samma ordning som i dokumentet.
    var sorted: [Row] {
        let all = rows
        return all.filter { !$0.done } + all.filter(\.done)
    }
}

/// Allt widgetarna visar. Ligger i den delade mappen, så att något syns även utan nät.
struct Board: Codable, Equatable {
    static let file = "tavla.json"
    var now: RightNow
    var list: ListCard?
    /// Sekunder sedan 1970.
    var at: Double

    var age: TimeInterval { Date().timeIntervalSince1970 - at }

    static let demo = Board(now: .demo, list: ListCard(id: "rom.packa", threadId: "rom", title: "Packlista",
        text: "- [x] Pass\n- [ ] Laddare till telefonen\n- [ ] Regnjacka\n- [ ] Skriv ut biljetterna\n- [x] Reseförsäkring\n- [ ] Tandborste", version: 1), at: 0)
}

/// Bockar från widgeten som servern inte har fått. Appen skickar dem när den öppnas, om inte widgeten hinner före.
enum WaitingTicks {
    static let file = "bockar.json"

    static func load() -> [Tick] { Common.read([Tick].self, file) ?? [] }
    static func save(_ ticks: [Tick]) { Common.write(ticks.isEmpty ? nil : ticks, file) }
}

extension Server {
    private struct Lists: Decodable { var lista: ListCard? }

    func board() async throws -> Board {
        var asking = request("GET", "/api/nu?klockslag=1&lista=1")
        asking.timeoutInterval = 12
        let data: Data
        let response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: asking) } catch { throw ServerError.unreachable }
        try Self.check(response, data)
        let reader = JSONDecoder()
        return Board(now: try reader.decode(RightNow.self, from: data), list: try reader.decode(Lists.self, from: data).lista, at: Date().timeIntervalSince1970)
    }

    /// Lägger bockarna på den nyaste texten. Hann någon annan före kommer det nya dokumentet tillbaka, och då görs det en gång till.
    func deliverTicks() async {
        for _ in 0..<3 {
            guard var board = Common.read(Board.self, Board.file), let list = board.list else { return }
            let ticks = WaitingTicks.load().filter { $0.doc == list.id }
            guard !ticks.isEmpty else { return }
            let text = DocText.apply(ticks, to: list.text)
            func done() { WaitingTicks.save(WaitingTicks.load().filter { !ticks.contains($0) }) }
            guard text != list.text else { return done() }
            var asking = request("POST", "/api/docs/\(list.id)", ["text": text, "version": list.version])
            asking.timeoutInterval = 12
            guard let (data, response) = try? await URLSession.shared.data(for: asking), let status = (response as? HTTPURLResponse)?.statusCode else { return }
            struct Reply: Decodable { var doc: ListCard? }
            let fresh = try? JSONDecoder().decode(Reply.self, from: data).doc
            guard status == 200 || status == 409, let fresh else {
                if [400, 404, 413].contains(status) { done() }
                return
            }
            board.list = fresh
            Common.write(board, Board.file)
            if status == 200 { return done() }
        }
    }
}

struct TickIntent: AppIntent {
    static let title: LocalizedStringResource = "Bocka av"
    static let isDiscoverable = false

    @Parameter(title: "Dokument") var doc: String
    @Parameter(title: "Rad") var label: String
    @Parameter(title: "Ordning") var nth: Int
    @Parameter(title: "Klar") var on: Bool

    init() {}
    init(_ tick: Tick) {
        doc = tick.doc
        label = tick.label
        nth = tick.nth
        on = tick.on
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        var ticks = WaitingTicks.load().filter { !($0.doc == doc && $0.label == label && $0.nth == nth) }
        ticks.append(Tick(doc: doc, label: label, nth: nth, on: on))
        WaitingTicks.save(ticks)
        await Keychain.load()?.deliverTicks()
        return .result()
    }
}
