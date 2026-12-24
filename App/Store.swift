import Foundation
import Observation
import SwiftUI
import WidgetKit

/// Det appen behöver av en server. `Server` pratar med den riktiga, `Demo` hittar på allt i telefonen.
@MainActor
protocol Backend {
    func state() async throws -> Snapshot
    func open(_ thread: String, before: Double?) async throws -> ThreadPage
    func open(_ thread: String, around message: String) async throws -> ThreadPage
    func create(title: String?, prompt: String?) async throws -> ChatThread
    func patch(_ thread: String, _ body: [String: Any]) async throws
    func remove(_ thread: String) async throws
    func stop(_ thread: String) async throws
    func send(_ thread: String, _ body: [String: Any]) async throws -> Message
    func send(_ item: Outgoing) async throws -> Message
    /// En fråga är på väg. Servern ställer Claude i ordning, så att svaret börjar direkt.
    /// Falskt om servern inte svarade.
    func awaken(_ thread: String, camera: Bool) async -> Bool
    func pace(_ rows: [Pace.Row]) async
    func act(_ message: String, _ body: [String: Any]) async throws -> (message: Message, thread: ChatThread?)
    /// Svarar med dokumentet som det blev på servern.
    func save(doc: String, text: String, version: Int) async throws -> Doc?
    func pocket(_ docs: [String]) async throws
    func forget(_ memory: String) async throws
    func change(_ settings: [String: Any]) async throws
    func change(routine id: String, _ body: [String: Any]) async throws
    func remove(routine id: String) async throws
    func remove(card id: String) async throws
    func remove(flight id: String) async throws
    func purse(_ change: PurseChange) async throws -> [Spend]
    func search(_ words: String) async throws -> [SearchHit]
    func claudeMemory(_ name: String?, _ data: Data?) async throws -> ClaudeMemory?
    func forgetLogins() async throws
    func barkGuide() async throws -> URL?
    func calendar(_ events: [[String: Any]]?) async throws
    func file(_ path: String) async throws -> Data
    func machine(_ thread: String, _ action: String) async throws -> Machine
    func input(_ thread: String, _ body: [String: Any]) async throws -> Server.InputReply
    func picture(_ thread: String) async throws -> Data
    func frames(_ thread: String) async -> AsyncThrowingStream<Data, Error>
    func events() async throws -> AsyncThrowingStream<ServerEvent, Error>
    /// Hälsningen har med sig läget och tråden.
    func events(in thread: String) async throws -> AsyncThrowingStream<ServerEvent, Error>
    func rightNow() async throws -> RightNow
    func home() async throws -> HomeState
    func home(do command: String) async throws -> HomeState
    func homePicture() async throws -> Data
    func interpreter(_ talk: String, on: Bool) async
    func watched() async throws -> [Watched]
    /// Tomt börjar en ny inloggning i Claude, med kod avslutas den. Utan något alls: hur det står till.
    func account(_ body: [String: Any]?) async throws -> ClaudeAccount
    func renewal(_ ask: Renewal.Ask) async throws -> Renewal.Reply
    func forget(watched id: String) async throws
    func translate(_ talk: String, to language: String, _ text: String) async throws -> String
}

extension Backend {
    func send(_ item: Outgoing) async throws -> Message { try await send(item.thread, item.body) }
    func awaken(_ thread: String, camera: Bool) async -> Bool { true }
    func events(in thread: String) async throws -> AsyncThrowingStream<ServerEvent, Error> { try await events() }
    func pace(_ rows: [Pace.Row]) async {}
    func interpreter(_ talk: String, on: Bool) async {}
    func watched() async throws -> [Watched] { [] }
    func remove(card id: String) async throws {}
    func remove(flight id: String) async throws {}
    func purse(_ change: PurseChange) async throws -> [Spend] { change.spend.map { [$0] } ?? [] }
    func account(_ body: [String: Any]?) async throws -> ClaudeAccount { throw ServerError.unreachable }
    func renewal(_ ask: Renewal.Ask) async throws -> Renewal.Reply { throw ServerError.unreachable }
    func forget(watched id: String) async throws {}
    func translate(_ talk: String, to language: String, _ text: String) async throws -> String { throw ServerError.unreachable }
}

extension Server: Backend {
    func frames(_ thread: String) async -> AsyncThrowingStream<Data, Error> { live(thread) }

    func events() async throws -> AsyncThrowingStream<ServerEvent, Error> { try await events(from: "/api/events") }

    func events(in thread: String) async throws -> AsyncThrowingStream<ServerEvent, Error> {
        try await events(from: "/api/events?trad=" + (thread.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    }

    func awaken(_ thread: String, camera: Bool) async -> Bool {
        do { try await load("POST", "/api/vakna", camera ? ["trad": thread, "kamera": true] : ["trad": thread], patience: 6) } catch ServerError.unreachable { return false } catch {}
        return true
    }

    private func events(from path: String) async throws -> AsyncThrowingStream<ServerEvent, Error> {
        let bytes = try await stream("GET", path, patience: 22)
        return AsyncThrowingStream { continuation in
            let reading = Task.detached {
                do {
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        Server.heard.withLock { $0 = Date() }
                        guard line.hasPrefix("data: ") else { continue }
                        let data = Data(line.dropFirst(6).utf8)
                        // En händelse som appen inte förstår får inte stoppa resten.
                        guard var event = try? decoder.decode(ServerEvent.self, from: data) else { continue }
                        if let paket = event.paket {
                            event.packed = ServerEvent.Packed(paket)
                            event.paket = nil
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reading.cancel()
                bytes.task.cancel()
            }
        }
    }
}

@MainActor @Observable
final class Store {
    enum Sheet: Identifiable, Equatable {
        case doc(String), settings, thread, routines, widgets, devices, watched, account, calls, renewal, journey, trip, papers, purse, flight(String)
        var id: String {
            switch self {
            case .doc(let id): "doc." + id
            case .settings: "settings"
            case .thread: "thread"
            case .routines: "routines"
            case .widgets: "widgets"
            case .devices: "devices"
            case .watched: "watched"
            case .account: "account"
            case .calls: "calls"
            case .renewal: "renewal"
            case .journey: "journey"
            case .trip: "trip"
            case .papers: "papers"
            case .purse: "purse"
            // Ett annat flyg byts på samma sida.
            case .flight: "flight"
            }
        }
    }

    private(set) var backend: Backend?
    private(set) var loading = false
    private(set) var isDemo = false
    private(set) var threads: [String: ChatThread] = [:]
    private(set) var messages: [String: [Message]] = [:]
    private(set) var docs: [String: Doc] = [:]
    private(set) var machines: [String: Machine] = [:]
    private(set) var memory: [Memory] = []
    private(set) var settings = Settings()
    private(set) var usage: Usage?
    private(set) var claude: ClaudeMemory?
    private(set) var barkOn = false
    private(set) var renewal: Renewal?
    private(set) var sharesCalendar = CalendarLink.shared.on
    private(set) var routines: [Routine] = []
    /// Raden man letade upp med sök. Listan rullar dit och lyser upp den en stund.
    private(set) var spot: String?
    private(set) var at = ChatThread.mainID
    private(set) var hasOlder: Set<String> = []
    private(set) var offline = false
    var drafts: [String: Draft] = [:] { didSet { if drafts != oldValue { keepMine(soon: true) } } }
    /// Det jag har skickat som servern inte har fått än, i ordning.
    private(set) var outbox: [Outgoing] = []
    /// Dokumenten jag vill ha nära till, överst i menyn.
    private(set) var pocket: [String] = []
    /// Kort att räcka över, och dagens kurser. De finns kvar utan nät.
    private(set) var cards: [HandCard] = []
    private(set) var flights: [Flight] = []
    /// Papperen från förr, även de vars rader har blivit för gamla för att sparas i telefonen.
    @ObservationIgnored private(set) var oldPapers: [SavedFile] = []
    private(set) var rates: Rates?
    var menuOpen = false
    var sheet: Sheet?
    /// Webbläsaren som visas i helskärm.
    var watching: String?
    /// Rader som visas i jättestor text, för att visa upp för någon annan.
    var big: [String]?
    /// Filer och bilder som är öppna i telefonens visare.
    var peeking: URL?
    private(set) var peeks: [URL] = []
    var talking = false {
        didSet { if talking { interpreting = false; looking = false; extra = nil } }
    }
    /// Tolken, för samtal med någon som pratar ett annat språk.
    var interpreting = false
    /// Kameran är framme.
    var looking = false
    /// Korten eller vägen hem.
    var extra: Extra?
    /// En hel sida ligger över samtalet.
    var away: Bool { interpreting || looking || extra != nil }
    /// Svaret i samtalet som visas i sin bild.
    var pointed: Message?
    /// Så många meningar som är framdragna ur punkten i varje svar.
    var pulled: [String: Int] = [:]
    /// Det figuren har på sig i dag.
    private(set) var figur = Store.worn { didSet { if figur != oldValue, !isDemo { Store.worn = figur } } }
    /// Sparas till nästa dag, så att hatten sitter på redan när appen öppnas.
    private static var worn: String? {
        get {
            let parts = UserDefaults.standard.string(forKey: "figur")?.split(separator: " ")
            return parts?.count == 2 && String(parts![0]) == Clock.stamp.prefix(10) ? String(parts![1]) : nil
        }
        set { UserDefaults.standard.set(newValue.map { Clock.stamp.prefix(10) + " " + $0 }, forKey: "figur") }
    }
    @ObservationIgnored var afterClosing: (() -> Void)?
    @ObservationIgnored private var woken: (key: String, at: Date)?
    /// Duets egen ö med datorn och tv:n, från åtgärdsknappen.
    var island = false
    /// Tangentbordet ska fram, från ett reglage eller en genväg.
    var writing = false
    /// Ökar när man trycker på åtgärdsknappen medan ön redan är framme.
    private(set) var islandPress = 0
    /// Ökar när man trycker i chatten, så att skrivfältet släpper tangentbordet.
    var tappedAway = 0
    /// Figuren hälsar stort innan den går till sin plats.
    var greeting = false
    /// När appen lämnades.
    @ObservationIgnored private var left: Date?
    var toast: String?
    /// En annan tråd blev klar eller behöver dig.
    var banner: ChatThread?
    /// Räknas upp när man själv skickar något, så att samtalet rullar ner.
    private(set) var sent = 0
    /// Meddelanden som kom medan man tittade på. Bara de glider in.
    @ObservationIgnored private(set) var fresh: Set<String> = []

    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var syncing: Task<Void, Never>?
    @ObservationIgnored private var changingZone: Task<Void, Never>?
    @ObservationIgnored private var nextZone: TimeZone?
    @ObservationIgnored private var offlineTimer: Task<Void, Never>?
    @ObservationIgnored private var doubted = Date.distantFuture
    @ObservationIgnored private var linked = false
    @ObservationIgnored private var restarted = Date.distantPast
    /// Det telefonen skriver själv medan nätet är borta, per meddelande. Tomt medan den tänker.
    private(set) var sketches: [String: String] = [:]
    private(set) var answersHere = false
    @ObservationIgnored private var sketching: Task<Void, Never>?
    /// Den som svarar när nätet är borta. Testerna kan byta ut den.
    typealias Mind = @MainActor (String, Stock, @escaping @MainActor (String) -> Void) async -> String?
    @ObservationIgnored var mind: Mind?
    private static let real: Mind = { await PhoneMind.answer($0, $1, write: $2) }
    /// Det påhittade har ingen språkmodell, så det svarar ur ett manus.
    private static let script: Mind = { question, _, write in await DemoScenes.phone(question, write) }
    /// Dem hade telefonen inget att säga om.
    @ObservationIgnored private var unknown: Set<String> = []
    @ObservationIgnored private var toastTimer: Task<Void, Never>?
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?
    @ObservationIgnored private var seenTimer: Task<Void, Never>?
    /// Mina bubblor som servern inte har svarat på än, efter clientId.
    @ObservationIgnored private var pending: [String: Message] = [:]
    @ObservationIgnored private let shelf: Shelf?
    @ObservationIgnored private var delivering: Task<Void, Never>?
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var sending: String?
    /// Så länge kan man ångra en borttagen tråd.
    private static let regret = 6.0
    private(set) var undo: (() -> Void)?
    private var hidden: Set<String> = []
    @ObservationIgnored private var leaving: String?
    @ObservationIgnored private var leavingTimer: Task<Void, Never>?
    /// Trådar man själv tar bort. Ur dem ska inget räddas.
    @ObservationIgnored private var removing: Set<String> = []
    /// Samtalet med rösten väntar på besked direkt i stället för att lägga sig i kö.
    @ObservationIgnored private var impatient: [String: CheckedContinuation<Message?, Never>] = [:]
    @ObservationIgnored private var ticks: [Tick] = []
    /// Reskassan som servern har den, och det som inte har kommit fram än.
    private var spends: [Spend] = []
    private var unpaid: [PurseChange] = []
    /// Räknar hur många gånger servern har skickat kassan.
    @ObservationIgnored private var purseTurn = 0
    @ObservationIgnored private var paying: Task<Void, Never>?
    /// Dokumenten som servern har dem, medan mina avbockningar är på väg.
    @ObservationIgnored private var solid: [String: Doc] = [:]
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var tickRetry: Task<Void, Never>?
    @ObservationIgnored private var tickPause = 2.0
    @ObservationIgnored private var keepingKnown: Task<Void, Never>?
    @ObservationIgnored private var keepingMine: Task<Void, Never>?
    @ObservationIgnored private var restoring = false
    /// Hur ny varje tråd var när den hämtades, så att inget hämtas två gånger i onödan.
    @ObservationIgnored private var fetched: [String: Double] = [:]
    /// Trådar där en sökning visar något långt bak. Nya meddelanden får inte hamna direkt under det gamla.
    private(set) var parted: Set<String> = []
    @ObservationIgnored private(set) var session = 0
    @ObservationIgnored private var refreshing = 0
    @ObservationIgnored private var reading = 0
    @ObservationIgnored private var incoming: [Message]?
    @ObservationIgnored private(set) var active = true
    /// När jag skickade, och när jag kom tillbaka till appen.
    @ObservationIgnored private var asked: (thread: String, at: Date)?
    @ObservationIgnored private var woke: Date?

    var paired: Bool { backend != nil }
    var here: ChatThread? { threads[at] }
    var list: [Message]? { messages[at] }
    var ordered: [ChatThread] {
        threads.values.filter { !hidden.contains($0.id) }.sorted { a, b in
            if a.main != b.main { return a.main }
            return a.updatedAt > b.updatedAt
        }
    }
    var elsewhere: Int { threads.values.filter { $0.id != at && !hidden.contains($0.id) && ($0.unread > 0 || $0.needs) }.count }
    var draft: Draft {
        get { drafts[at] ?? Draft() }
        set { drafts[at] = newValue }
    }

    init(demo: Bool = false) {
        shelf = .shared
        if demo {
            useDemo()
            if ProcessInfo.processInfo.arguments.contains("entre") { greet() }
        } else { unlock() }
        KeepAwake.shared.onContact = { [weak self] in self?.deliver() }
        KeepAwake.shared.onNetwork = { [weak self] in
            guard let self, self.active else { return }
            self.restart()
        }
    }

    /// För testerna: en egen server och en egen hylla.
    init(backend: Backend, shelf: Shelf?, demo: Bool = true) {
        self.shelf = shelf
        self.backend = backend
        isDemo = demo
        mind = Self.real
        restore(shelf?.known(), shelf?.mine())
        follow()
    }

    deinit { following?.cancel() }

    @ObservationIgnored private var home = ""

    // MARK: Hyllan

    /// Klockan kan ha startat appen innan nyckelringen gick att läsa.
    func unlock() {
        guard !loading, !paired, session == 0, let server = Keychain.load(), let shelf else { return }
        loading = true
        Task {
            let (known, mine) = await Task.detached(priority: .userInitiated) { (shelf.known(), shelf.mine()) }.value
            backend = server
            home = server.base.absoluteString
            restore(known, mine)
            loading = false
            if active {
                greet()
                wake()
            }
        }
    }

    /// Det som sparades senast visas innan servern har svarat.
    private func restore(_ known: Shelf.Known?, _ mine: Shelf.Mine?) {
        restoring = true
        defer { restoring = false }
        if let known {
            threads = Dictionary(known.threads.map { thread in
                var still = thread
                // Om den fortfarande arbetar säger servern det.
                still.busy = false
                still.status = nil
                return (still.id, still)
            }, uniquingKeysWith: { $1 })
            messages = known.messages
            hasOlder = known.older
            docs = Dictionary(known.docs.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            memory = known.memory
            settings = known.settings
            routines = known.routines
            claude = known.claude
            pocket = known.pocket
            cards = known.cards ?? []
            flights = known.flights ?? []
            spends = known.spends ?? []
            oldPapers = known.papers ?? []
            rates = known.rates
            fetched = known.fetched
        }
        restoreMine(mine)
    }

    private func restoreMine(_ mine: Shelf.Mine?) {
        guard let mine, mine.home == home else { return }
        drafts = mine.drafts.mapValues(\.whole)
        if drafts != mine.drafts { say("En bilaga saknas i ett utkast.") }
        var ids: Set<String> = []
        outbox = mine.outbox.compactMap { item in
            guard !item.draft.empty, ids.insert(item.id).inserted,
                  messages[item.thread]?.contains(where: { $0.mine && $0.clientId == item.id }) != true else { return nil }
            var item = item
            if item.draft != item.draft.whole { item.problem = "En bilaga saknas. Ändra meddelandet." }
            return item
        }
        ticks = mine.ticks
        unpaid = mine.unpaid
        for item in outbox {
            let message = item.message
            pending[item.id] = message
            messages[item.shownIn, default: []].append(message)
        }
        for id in Set(ticks.map(\.doc)) {
            guard let doc = docs[id] else { continue }
            solid[id] = doc
            docs[id]?.text = DocText.apply(ticks.filter { $0.doc == id }, to: doc.text)
        }
    }

    /// Provet i appen är påhittat och sparas aldrig. Testerna har en egen hylla.
    private var keeps: Bool { shelf != nil && (!isDemo || shelf !== Shelf.shared) && !restoring && paired }

    /// Sparar samtalen när det har varit lugnt en stund. När appen lämnas sparas allt genast.
    private func keepKnown(now: Bool = false) {
        guard keeps, let shelf else { return }
        if now {
            keepingKnown?.cancel()
            keepingKnown = nil
            oldPapers = papers
            return shelf.save(knownNow)
        }
        guard keepingKnown == nil else { return }
        keepingKnown = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self else { return }
            self.keepingKnown = nil
            self.oldPapers = self.papers
            shelf.save(self.knownNow)
        }
    }

    private var knownNow: Shelf.Known {
        let mine = Set(outbox.map(\.shownIn)).union(drafts.keys)
        let recent = ordered.enumerated().compactMap { $0.offset < 40 || mine.contains($0.element.id) ? $0.element : nil }
        var kept: [String: [Message]] = [:]
        var older: Set<String> = []
        for thread in recent where !parted.contains(thread.id) {
            guard let list = messages[thread.id]?.filter({ pending[$0.row] == nil && !$0.streaming }) else { continue }
            kept[thread.id] = Array(list.suffix(80))
            if list.count > 80 || hasOlder.contains(thread.id) { older.insert(thread.id) }
        }
        let important = Set(pocket).union(ticks.map(\.doc))
        let papers = docs.values.map { solid[$0.id] ?? $0 }.filter { !$0.editing && ($0.text.utf8.count < 400_000 || important.contains($0.id)) }
            .sorted { $0.updatedAt > $1.updatedAt }.enumerated().compactMap { $0.offset < 150 || important.contains($0.element.id) ? $0.element : nil }
        return Shelf.Known(threads: recent, messages: kept, older: older, docs: papers,
                           memory: memory, settings: settings, routines: routines, claude: claude, pocket: pocket, cards: cards, rates: rates, flights: flights, papers: oldPapers, spends: spends,
                           fetched: fetched.filter { kept[$0.key] != nil })
    }

    /// Det jag själv har skrivit sparas genast när det skickas, och strax efter att man har slutat skriva.
    private func keepMine(soon: Bool = false) {
        guard keeps, let shelf else { return }
        keepingMine?.cancel()
        let save = { [self] in
            let queue = outbox.filter { impatient[$0.id] == nil }
            shelf.save(Shelf.Mine(home: home, drafts: drafts.filter { !$0.value.empty || $0.value.reply != nil }, outbox: queue, ticks: ticks, unpaid: unpaid)) { [weak self] in
                Task { @MainActor in self?.say("Det gick inte att spara i telefonen.") }
            }
        }
        guard soon else { return save() }
        keepingMine = Task {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            save()
        }
    }

    // MARK: Koppla

    func useDemo() {
        guard !paired, !loading else { return }
        isDemo = true
        forgetAll()
        backend = Demo()
        follow()
    }

    func pair(_ link: PairLink) async throws {
        let current = session
        let server = try await Server.pair(link)
        let mine = await Task.detached { [shelf] in shelf?.mine() }.value
        guard current == session, !loading else { throw CancellationError() }
        guard Keychain.save(server) else { throw ServerError.refused(0, "Telefonen kunde inte spara kopplingen.") }
        forgetAll()
        isDemo = false
        backend = server
        home = server.base.absoluteString
        // Gick kopplingen ut ligger det jag hade skrivit kvar.
        restoring = true
        restoreMine(mine)
        restoring = false
        follow()
        KeepAwake.shared.front()
    }

    /// `keeping`: kopplingen gick ut av sig själv, så det som inte har skickats sparas till nästa koppling.
    func unpair(keeping: Bool = false) {
        if keeping { keepMine() }
        // Det som töms här nedanför får inte sparas som tomt.
        restoring = true
        defer { restoring = false }
        if !isDemo {
            if keeping { shelf?.forgetKnown() } else { shelf?.clear() }
            if keeping {
                Common.write(nil as [ThreadTag]?, ThreadTag.file)
                Common.write(nil as TripNow?, TripNow.file)
            } else { Common.clear() }
            sharedTrip = nil
            PictureShelf.clear()
            Sketch.clear()
            Keychain.save(nil)
            KeepAwake.shared.rest()
            NewsLog.shared.clear()
            WatchLink.shared.unpair()
            LockScreen.shared.clear()
            FlightWatch.shared.clear()
            CalendarLink.shared.stop()
            LocalAlerts.bark(false)
            LocalAlerts.brief(Settings.Brief())
            sharesCalendar = false
            WidgetCenter.shared.reloadAllTimelines()
        }
        forgetAll()
        isDemo = false
        backend = nil
    }

    private func forgetAll() {
        session += 1
        changingZone?.cancel()
        changingZone = nil
        nextZone = nil
        sleep()
        active = true
        toastTimer?.cancel()
        bannerTimer?.cancel()
        delivering?.cancel()
        delivering = nil
        sending = nil
        ticking?.cancel()
        ticking = nil
        paying?.cancel()
        paying = nil
        keepingKnown?.cancel()
        keepingKnown = nil
        keepingMine?.cancel()
        for waiting in impatient.values { waiting.resume(returning: nil) }
        impatient = [:]
        toast = nil
        banner = nil
        offline = false
        unknown = []
        hasOlder = []
        fresh = []
        RemotePicture.clearCache()
        outbox = []
        ticks = []
        solid = [:]
        pocket = []
        cards = []
        flights = []
        oldPapers = []
        spends = []
        unpaid = []
        rates = nil
        parted = []
        fetched = [:]
        threads = [:]
        messages = [:]
        docs = [:]
        machines = [:]
        memory = []
        settings = Settings()
        usage = nil
        claude = nil
        figur = nil
        pointed = nil
        pulled = [:]
        woken = nil
        afterClosing = nil
        barkOn = false
        renewal = nil
        spot = nil
        if !isDemo { LocalAlerts.schedule([]) }
        routines = []
        at = ChatThread.mainID
        drafts = [:]
        sheet = nil
        big = nil
        peeking = nil
        closePeek()
        watching = nil
        talking = false
        interpreting = false
        looking = false
        extra = nil
        island = false
        menuOpen = false
        pending = [:]
    }

    // MARK: Kontakt

    /// Bara när man möts av Allt, och inte när man är mitt i något.
    func greet() {
        guard paired, at == ChatThread.mainID, !menuOpen, sheet == nil, watching == nil, !talking, !away, !island, draft.empty,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning else { return }
        greeting = true
    }

    func showIsland() {
        guard paired else { return }
        if island { return islandPress += 1 }
        extra = nil
        sheet = nil
        watching = nil
        talking = false
        interpreting = false
        looking = false
        menuOpen = false
        banner = nil
        greeting = false
        left = nil
        tappedAway += 1
        island = true
    }

    func wake() {
        active = true
        unlock()
        guard paired else { return }
        woke = Date()
        NSTimeZone.resetSystemTimeZone()
        if let left {
            let away = Date().timeIntervalSince(left)
            if away > 20 * 60 { greet() }
            // iOS stänger linjen när appen sover.
            if away > 15, !isDemo { renew() }
        }
        left = nil
        follow()
        seen()
        followFlights()
        shareTrip()
        arrive()
        if !isDemo { LockScreen.shared.clearAnswered() }
        resetRetries()
        collect()
        deliver()
    }

    func sleep() {
        active = false
        asked = nil
        woke = nil
        greeting = false
        island = false
        left = Date()
        keepKnown(now: true)
        keepMine()
        resetRetries()
        finishRemoving()
        if !restoring {
            tellOutside()
            sendWhileLeaving()
        }
        incoming = nil
        reading += 1
        refreshing += 1
        seenTimer?.cancel()
        following?.cancel()
        following = nil
        syncing?.cancel()
        syncing = nil
        offlineTimer?.cancel()
        offlineTimer = nil
        stopSketching()
        if !isDemo, paired, !restoring { WatchLink.shared.beat() }
    }

    private func follow() {
        following?.cancel()
        syncing?.cancel()
        refreshing += 1
        linked = false
        guard let backend else { return }
        following = Task { [weak self] in
            // Första gången görs det om genast, sedan glesare och glesare.
            let pauses: [Double] = [0, 0.25, 0.75, 1.5, 3, 6, 10, 15]
            var tries = 0
            while let thread = self?.at, !Task.isCancelled {
                // På ett wifi där man inte har loggat in än svarar ingen, men det kommer inget fel heller.
                if self?.linked == false { self?.doubt(8) }
                do {
                    // Det som ändras medan hälsningen är på väg har företräde framför den.
                    guard let base = self?.base else { return }
                    let events = try await backend.events(in: thread)
                    guard !Task.isCancelled else { return }
                    // Servern svarar. På en långsam lina kan hälsningen ändå dröja, men nätet är inte borta.
                    self?.contact(true)
                    let began = Date()
                    for try await event in events {
                        guard !Task.isCancelled else { return }
                        if tries > 0, Date().timeIntervalSince(began) > 5 { tries = 0 }
                        self?.linked = true
                        self?.contact(true)
                        self?.take(event, base)
                    }
                } catch ServerError.login {
                    guard !Task.isCancelled else { return }
                    self?.lostLogin()
                    return
                } catch {}
                guard !Task.isCancelled else { return }
                self?.linked = false
                self?.contact(false)
                if backend is Server { self?.renew() }
                let pause = pauses[min(tries, pauses.count - 1)]
                tries += 1
                if pause > 0 { do { try await Task.sleep(for: .seconds(pause)) } catch { return } }
            }
        }
    }

    /// Linan ser hel ut men svarar inte, som efter en stund med dålig täckning.
    /// Då är det snabbare att börja på en ny än att vänta på att den gamla ger upp.
    /// `asked`: när det som inte fick svar skickades. Har servern hörts av efter det är linan bara långsam.
    private func stale(_ asked: Date) {
        let row = outbox.first { $0.id == sending }
        // En bild på väg upp kan fylla linan utan att den är död.
        guard active, linked, backend is Server, Server.heard.withLock({ $0 < asked }), Date().timeIntervalSince(restarted) > 5,
              (row?.draft.attached ?? 0) == 0 else { return }
        doubt(3)
        restart()
    }

    private func restart() {
        restarted = Date()
        renew()
        follow()
    }

    /// Byter till en ny lina. Texten som var på väg på den gamla skickas om, och servern tar bara emot den en gång.
    private func renew() {
        Server.renew()
        guard let row = outbox.first(where: { $0.id == sending }), row.draft.attached == 0 else { return }
        stopSending(row.id)
        deliverLater(row)
    }

    private func contact(_ on: Bool) {
        guard on else { return doubt(2) }
        offlineTimer?.cancel()
        offlineTimer = nil
        doubted = .distantFuture
        if offline { offline = false }
        stopSketching()
    }

    /// Har linan inte svarat om så här många sekunder räknas nätet som borta. Den tidigaste tiden gäller.
    private func doubt(_ seconds: Double) {
        let until = Date().addingTimeInterval(seconds)
        guard offlineTimer == nil || until < doubted else { return }
        doubted = until
        offlineTimer?.cancel()
        offlineTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.answersHere = self.isDemo || PhoneMind.status == .ready
            self.offline = true
            self.answerHere()
        }
    }

    private func lostLogin() {
        unpair(keeping: true)
        say("Telefonen behöver kopplas igen.")
    }

    /// Kör något och visar felet om det inte gick. Svarar nil då. Med `quiet` sägs inget om att nätet är borta,
    /// för det som redan finns i telefonen går att läsa ändå.
    @discardableResult
    private func attempt<T>(quiet: Bool = false, _ work: () async throws -> T) async -> T? {
        let current = session
        do {
            let result = try await work()
            return current == session ? result : nil
        } catch is CancellationError { return nil } catch ServerError.login {
            if current == session, !Task.isCancelled { lostLogin() }
            return nil
        } catch {
            guard current == session else { return nil }
            if quiet, case ServerError.unreachable = error { return nil }
            say((error as? LocalizedError)?.errorDescription ?? "Det gick inte.")
            return nil
        }
    }

    func say(_ text: String, undo: (() -> Void)? = nil) {
        toast = text
        self.undo = undo
        toastTimer?.cancel()
        toastTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(undo == nil ? 3.2 : Self.regret)) } catch { return }
            self?.toast = nil
            self?.undo = nil
        }
    }

    /// Det som fanns när en hämtning började. Det som har ändrats sedan dess har företräde.
    private struct Before {
        let threads: [String: ChatThread], machines: [String: Machine], memory: [Memory], settings: Settings
        let pocket: [String], cards: [HandCard], routines: [Routine], claude: ClaudeMemory?, renewal: Renewal?, flights: [Flight], spends: [Spend]
    }
    private var before: Before {
        Before(threads: threads, machines: machines, memory: memory, settings: settings, pocket: pocket, cards: cards, routines: routines, claude: claude,
               renewal: renewal, flights: flights, spends: spends)
    }

    /// Allt som hälsningen kan ändra, som det var innan den hämtades.
    private struct Base {
        let before: Before, request: Int, rows: [Message], docs: [String: Doc]
    }
    private var base: Base { Base(before: before, request: reading, rows: messages[at] ?? [], docs: docs) }

    private func refresh() async {
        guard active, !Task.isCancelled, let backend else { return }
        refreshing += 1
        let number = refreshing
        let request = reading
        let before = before
        guard let state = await attempt(quiet: true, { try await backend.state() }), number == refreshing, !Task.isCancelled else { return }
        settle(state, before)
        if request == reading { await read() }
        guard active, number == refreshing else { return }
        keepKnown()
        await fetchAhead()
    }

    /// Läget och tråden kom med hälsningen, så allt står rätt utan en enda fråga till.
    private func greeted(_ packed: ServerEvent.Packed, _ base: Base) {
        guard active else { return }
        refreshing += 1
        settle(packed.state, base.before)
        for doc in packed.sida.docs where base.docs[doc.id] == docs[doc.id] { take(doc) }
        if at == packed.sida.thread.id, base.request == reading {
            reading += 1
            incoming = nil
            parted.remove(at)
            fetched[at] = packed.sida.thread.updatedAt
            load(packed.sida, before: Dictionary(base.rows.map { ($0.row, $0) }, uniquingKeysWith: { $1 }), exact: true)
            seen()
            if let woke { Pace.add(.ikapp, since: woke) }
            woke = nil
        } else { Task { await read() } }
        syncing = Task { [weak self] in await self?.fetchAhead() }
    }

    private func settle(_ state: Snapshot, _ old: Before) {
        guard let backend else { return }
        let oldThreads = old.threads
        threads = merged(state.threads, by: \.id, before: oldThreads, now: threads)
        machines = merged(state.datorer ?? [], by: \.threadId, before: old.machines, now: machines)
        if old.memory == memory { memory = state.memory }
        if old.settings == settings { settings = state.settings }
        usage = state.usage
        figur = state.figur
        if old.claude == claude { claude = state.claude }
        if old.pocket == pocket, let fickan = state.fickan { pocket = fickan }
        if old.cards == cards, let kort = state.kort { cards = kort }
        if let kurser = state.kurser { rates = kurser }
        if old.flights == flights, let flyg = state.flyg { put(flyg.items) }
        if old.spends == spends, let kassa = state.kassa { heard(kassa.items) }
        shareTrip()
        settleUp()
        take(old.renewal == renewal ? state.fornyelse : nil)
        state.fickdokument?.forEach { take($0) }
        barkOn = state.bark == true
        if !isDemo { LocalAlerts.bark(barkOn) }
        if old.routines == routines { put(state.rutiner ?? [], again: true) }
        if !isDemo {
            LockScreen.shared.sync(threads)
            LocalAlerts.brief(settings.brief)
            CalendarLink.shared.sync(backend)
        }
        followZone()
        // Trådar som togs bort någon annanstans medan appen var stängd.
        let local = Set(oldThreads.keys).union(drafts.keys).union(outbox.filter { $0.removed != true }.map(\.thread))
        for id in local where id != ChatThread.mainID && threads[id] == nil { gone(id) }
        if threads[at] == nil { at = ChatThread.mainID }
        messages = messages.filter { threads[$0.key] != nil }
        docs = docs.filter { threads[$0.value.threadId] != nil }
        hasOlder = hasOlder.filter { threads[$0] != nil }
    }

    /// De senaste trådarna hämtas i förväg, så att de finns även när nätet försvinner.
    private func fetchAhead() async {
        guard keeps, let backend else { return }
        let number = refreshing
        for thread in ordered.prefix(12) where thread.id != at && !thread.last.isEmpty {
            guard active, number == refreshing, !Task.isCancelled, isDemo || KeepAwake.shared.canFetchAhead else { return }
            guard !parted.contains(thread.id), threads[thread.id] != nil else { continue }
            if messages[thread.id] != nil, fetched[thread.id] == thread.updatedAt { continue }
            let old = docs
            let before = Dictionary((messages[thread.id] ?? []).map { ($0.row, $0) }, uniquingKeysWith: { $1 })
            let request = reading
            let page: ThreadPage
            do { page = try await backend.open(thread.id, before: nil) }
            catch ServerError.login {
                if number == refreshing, !Task.isCancelled { lostLogin() }
                return
            } catch ServerError.unreachable { return } catch { continue }
            guard active, number == refreshing, !Task.isCancelled else { return }
            guard request == reading, thread.id != at, !parted.contains(thread.id), threads[thread.id] != nil,
                  page.thread.id == thread.id else { continue }
            for doc in page.docs where old[doc.id] == docs[doc.id] { take(doc) }
            load(page, before: before)
            fetched[thread.id] = page.thread.updatedAt
            keepKnown()
        }
        await fetchPapers(free: true)
    }

    /// Serverns klocka går som telefonens, så att morgonen kommer på morgonen även på resa.
    func followZone(_ here: TimeZone = .current) {
        let zone = here.identifier
        guard let backend, let old = settings.zon else { return }
        if changingZone != nil { return nextZone = here }
        guard old != zone else {
            if !isDemo { ZoneLink.told(zone) }
            return
        }
        let moved = TimeZone(identifier: old)?.secondsFromGMT() != here.secondsFromGMT()
        settings.zon = zone
        if !isDemo {
            LocalAlerts.schedule(routines)
            LocalAlerts.brief(settings.brief)
        }
        let current = session
        changingZone = Task {
            defer {
                if current == session {
                    changingZone = nil
                    if let nextZone {
                        self.nextZone = nil
                        followZone(nextZone)
                    }
                }
            }
            // Gick det inte fram görs det om vid nästa hämtning.
            guard !Task.isCancelled else { return }
            do { try await backend.change(["zon": zone]) } catch {
                if current == session, settings.zon == zone { settings.zon = old }
                return
            }
            guard current == session else { return }
            settings.zon = zone
            if !isDemo { ZoneLink.told(zone) }
            if moved, nextZone == nil { say("Ny tidszon. Nu går jag på lokal tid.") }
        }
    }

    /// Händelser som kom under hämtningen har företräde, även borttagningar.
    private func merged<T: Equatable>(_ values: [T], by key: KeyPath<T, String>,
                                      before: [String: T], now: [String: T]) -> [String: T] {
        var result = Dictionary(values.map { ($0[keyPath: key], $0) }, uniquingKeysWith: { $1 })
        for id in Set(before.keys).union(now.keys) where before[id] != now[id] { result[id] = now[id] }
        return result
    }

    /// Bara den senast begärda hämtningen får rita. Ett äldre svar kan komma fram sist.
    private func read() async {
        guard active, let backend else { return }
        reading += 1
        let number = reading
        let id = at
        // Medan en gammal sökträff syns hör nya rader till sidan som är på väg.
        incoming = parted.contains(id) ? [] : nil
        defer { if number == reading { incoming = nil } }
        let oldThread = threads[id], oldDocs = docs
        let before = Dictionary((messages[id] ?? []).map { ($0.row, $0) }, uniquingKeysWith: { $1 })
        guard let page = await attempt(quiet: messages[id] != nil, { try await backend.open(id, before: nil) }),
              !Task.isCancelled, number == reading, id == at, page.thread.id == id else { return }
        fetched[id] = page.thread.updatedAt
        if oldThread == threads[id] { put(page.thread) }
        for doc in page.docs where oldDocs[doc.id] == docs[doc.id] { take(doc) }
        parted.remove(id)
        incoming?.forEach { put($0) }
        load(page, before: before)
        seen()
        keepKnown()
    }

    /// `exact`: sidan kom på samma linje som orden som följer, så ett svar som skrivs fortsätter precis där den slutar.
    private func load(_ page: ThreadPage, before: [String: Message], around: Bool = false, exact: Bool = false) {
        let id = page.thread.id
        let current = messages[id] ?? []
        var rows: [Message] = []
        var indices: [String: Int] = [:]
        for message in page.messages where message.threadId == id {
            arrived(message)
            if let index = indices[message.row] ?? indices[message.id] {
                rows[index] = message
                continue
            }
            indices[message.row] = rows.count
            indices[message.id] = rows.count
            rows.append(message)
        }
        let last = rows.last?.at ?? 0
        // Behåll inläst historik om sidorna överlappar.
        let start = rows.first.flatMap { first in current.firstIndex { $0.row == first.row } } ?? 0
        let overlap = page.more && !around ? start : 0
        let history = current.prefix(overlap).filter { indices[$0.row] == nil }
        for message in current.dropFirst(overlap) {
            let changed = before[message.row] != message
            if let index = indices[message.row] ?? indices[message.id] {
                let fetched = rows[index]
                guard message.id == fetched.id, !(exact && fetched.streaming && message.streaming) else { continue }
                let longer = message.text.count > fetched.text.count
                if fetched.streaming && (longer || !message.streaming) || changed && !message.streaming { rows[index] = message }
            } else if pending[message.id] != nil || (!around && (changed || message.at >= last)) {
                rows.append(message)
            }
        }
        messages[id] = Array(history) + rows
        if !history.isEmpty { return }
        if page.more { hasOlder.insert(id) } else { hasOlder.remove(id) }
    }

    /// Svarar med id:t på raden som låg överst, så att vyn kan stå kvar.
    func older() async -> String? {
        let id = at
        guard let backend, hasOlder.contains(id), let first = messages[id]?.first else { return nil }
        let number = reading
        hasOlder.remove(id)
        let result = await attempt { try await backend.open(id, before: first.at) }
        guard number == reading, id == at, first.id == messages[id]?.first?.id else {
            if threads[id] != nil { hasOlder.insert(id) }
            return nil
        }
        guard let page = result else {
            hasOlder.insert(id)
            return nil
        }
        guard page.thread.id == id else { hasOlder.insert(id); return nil }
        for message in page.messages where message.threadId == id && message.mine {
            if let client = message.clientId, pending[client]?.threadId == id { adopt(client, message) }
        }
        var known = Set((messages[id] ?? []).map(\.row))
        messages[id] = page.messages.filter { $0.threadId == id && known.insert($0.row).inserted } + (messages[id] ?? [])
        for doc in page.docs where docs[doc.id] == nil { take(doc) }
        if page.more { hasOlder.insert(id) }
        return first.row
    }

    // MARK: Händelser

    private func take(_ event: ServerEvent, _ base: Base) {
        switch event.type {
        case "hello":
            syncing?.cancel()
            if let packed = event.packed { greeted(packed, base) } else { syncing = Task { [weak self] in await self?.refresh() } }
            // Det som väntar ska iväg nu, inte när dess egen paus är slut.
            resetRetries()
            deliver()
        case "figur": figur = event.figur
        case "thread": if let thread = event.thread { put(thread) }
        case "thread-gone": if let id = event.id { gone(id) }
        case "message": if let message = event.message { put(message) }
        case "delta": grow(event)
        case "doc": if let doc = event.doc { take(doc) }
        case "docdelta": if let id = event.id, let text = event.text, docs[id]?.editing == true { docs[id]?.text += text }
        case "memory": if let memory = event.memory { self.memory = memory }
        case "settings": if let settings = event.settings { self.settings = settings }
        case "rutiner": if let list = event.rutiner { put(list) }
        case "claude": claude = event.claude
        case "fickan": if let list = event.fickan { pocket = list }
        case "kort": if let list = event.kort { cards = list }
        case "flyg": if let list = event.flyg { put(list.items) }
        case "kassa":
            if let list = event.kassa { heard(list.items) }
            shareTrip()
        case "kurser": if let latest = event.kurser { rates = latest }
        case "fornyelse": if let latest = event.fornyelse { take(latest) }
        case "dator": if let machine = event.dator { put(machine) }
        case "samtal": if !isDemo { Phone.shared.heard(event.samtal) }
        default: break
        }
        // Texten som växer fram sparas när den är klar.
        if event.type != "delta", event.type != "docdelta", event.type != "dator", event.type != "samtal" { keepKnown() }
    }

    /// Hur långt ett svar har kommit just nu. När tråden är klar skrivs inget mer, även om slutet kom bort på vägen.
    func goal(of message: Message) -> Reveal.Goal? {
        guard let now = messages[message.threadId]?.last(where: { $0.id == message.id }) else { return nil }
        return Reveal.Goal(count: now.text.count, streaming: now.streaming && threads[message.threadId]?.busy == true)
    }

    private func grow(_ event: ServerEvent) {
        guard let id = event.id, let thread = event.threadId, let text = event.text else { return }
        if let index = messages[thread]?.lastIndex(where: { $0.id == id && $0.streaming }) {
            messages[thread]?[index].text += text
            heard(in: thread)
        } else if let index = incoming?.lastIndex(where: { $0.threadId == thread && $0.id == id && $0.streaming }) {
            incoming?[index].text += text
        }
    }

    /// Det första ordet av svaret på det jag skrev.
    private func heard(in thread: String) {
        guard let asked, asked.thread == thread else { return }
        self.asked = nil
        Pace.add(.svar, since: asked.at)
    }

    private func take(_ latest: Renewal?) {
        if let latest { renewal = latest }
        guard !isDemo else { return }
        if let till = latest?.till { UserDefaults.standard.set(till, forKey: Signing.key) }
        LocalAlerts.signing(renewal)
    }

    func arrange(_ ask: Renewal.Ask) async throws -> Renewal.Reply {
        guard let backend else { throw ServerError.unreachable }
        let current = session
        let before = renewal
        let reply = try await backend.renewal(ask)
        guard current == session else { throw CancellationError() }
        // Händelserna går en annan väg och kan ha hunnit före. Då gäller de.
        if case .state(let latest) = reply, renewal == before { take(latest) }
        return reply
    }

    private func put(_ machine: Machine) {
        machines[machine.threadId] = machine.state == nil ? nil : machine
        if machine.state == nil, watching == machine.threadId { watching = nil }
    }

    private func put(_ thread: ChatThread) {
        let old = threads[thread.id]
        guard old != thread else { return }
        threads[thread.id] = thread
        if thread.id == at { if thread.unread > 0 { seen() } }
        let ended = old?.busy == true && !thread.busy
        let asked = old?.needs == false && thread.needs
        if ended || asked, thread.id != at, !thread.last.isEmpty { show(thread) }
        if ended, !isDemo, let backend, !Pace.rows.isEmpty {
            let rows = Pace.take()
            Task { await backend.pace(rows) }
        }
        // Skyddsnät: tråden är klar men en bubbla är det inte, så något kom bort på vägen.
        if ended, thread.id == at, messages[at]?.contains(where: { $0.streaming }) == true { Task { await read() } }
        if !isDemo { LockScreen.shared.follow(thread) }
    }

    private func show(_ thread: ChatThread) {
        guard active, sheet == nil, !talking, !away, !island, watching == nil else { return }
        banner = thread
        Haptics.landed()
        bannerTimer?.cancel()
        bannerTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5.2)) } catch { return }
            self?.banner = nil
        }
    }

    private func gone(_ id: String) {
        guard id != ChatThread.mainID else { return }
        threads[id] = nil
        messages[id] = nil
        oldPapers.removeAll { $0.threadId == id }
        fetched[id] = nil
        hasOlder.remove(id)
        // Rädda det oskickade i Allt. Bara användaren får välja att skicka det där.
        if removing.contains(id) {
            for item in outbox where item.thread == id {
                stopSending(item.id)
                discard(item.id)
            }
        } else if let draft = drafts[id], !draft.empty {
            outbox.append(Outgoing(id: "c" + UUID().uuidString.lowercased(), thread: id, at: Clock.now, draft: draft))
        }
        for index in outbox.indices.reversed() where outbox[index].thread == id && outbox[index].removed != true {
            let row = outbox[index].id
            stopSending(row)
            retries.removeValue(forKey: row)?.cancel()
            if let waiting = impatient.removeValue(forKey: row) {
                waiting.resume(returning: nil)
                pending[row] = nil
                outbox.remove(at: index)
                continue
            }
            outbox[index].removed = true
            outbox[index].problem = "Tråden är borttagen. Välj Ändra för att skriva i Allt."
            pending[row] = outbox[index].message
        }
        let rescued = outbox.filter { $0.thread == id && $0.removed == true }.compactMap { pending[$0.id] }
        for message in rescued where messages[ChatThread.mainID]?.contains(where: { $0.row == message.row }) != true {
            messages[ChatThread.mainID, default: []].append(message)
        }
        parted.remove(id)
        if watching == id { watching = nil }
        if !isDemo { LockScreen.shared.remove(id) }
        drafts[id] = nil
        for doc in docs.values where doc.threadId == id { drop(doc: doc.id) }
        machines[id] = nil
        keepMine()
        deliver()
        if banner?.id == id { banner = nil }
        if at == id {
            reading += 1
            sheet = nil
            talking = false
            go(ChatThread.mainID)
        }
    }

    private func put(_ message: Message) {
        if message.mine, let client = message.clientId, pending[client]?.threadId == message.threadId { return adopt(client, message) }
        if !message.mine, message.streaming, !message.text.isEmpty { heard(in: message.threadId) }
        guard let index = messages[message.threadId]?.firstIndex(where: { $0.id == message.id || $0.row == message.row }) else {
            if parted.contains(message.threadId) {
                if message.threadId == at {
                    if let index = incoming?.firstIndex(where: { $0.row == message.row }) { incoming?[index] = message }
                    else { incoming?.append(message) }
                }
                return
            }
            guard message.threadId == at || messages[message.threadId] != nil else { return }
            if message.threadId == at { fresh.insert(message.row) }
            messages[message.threadId, default: []].append(message)
            return
        }
        messages[message.threadId]?[index] = message
    }

    /// Servern ger meddelandet ett eget id. Det kan komma både som svar och som händelse, i valfri ordning.
    private func adopt(_ client: String, _ real: Message) {
        arrived(real)
        guard var list = messages[real.threadId], let index = list.firstIndex(where: { $0.id == client }) else { return put(real) }
        if real.id != client, list.contains(where: { $0.id == real.id }) { list.remove(at: index) } else { list[index] = real }
        messages[real.threadId] = list
    }

    private func seen() {
        seenTimer?.cancel()
        seenTimer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, self.active, let backend = self.backend, let thread = self.here, thread.unread > 0 else { return }
            self.threads[thread.id]?.unread = 0
            try? await backend.patch(thread.id, ["read": true])
        }
    }

    // MARK: Trådar

    /// Den har glidit in. Kommer man tillbaka till tråden står den bara där.
    func landed(_ row: String) { fresh.remove(row) }

    func go(_ id: String) {
        menuOpen = false
        banner = nil
        guard threads[id] != nil || id == ChatThread.mainID else { return }
        greeting = false
        at = id
        reading += 1
        let number = reading
        Task { if number == reading, id == at { await read() } }
    }

    /// Från en notis, klockan eller låsskärmen. Tråden kan vara ny för appen.
    func jump(_ id: String) {
        extra = nil
        sheet = nil
        watching = nil
        talking = false
        interpreting = false
        looking = false
        greeting = false
        left = nil
        guard threads[id] == nil else { return go(id) }
        at = id
        Task { await refresh() }
    }

    func newThread() async -> Bool {
        if offline {
            say("Nya trådar går att starta när nätet är tillbaka. Skriv i Allt så länge.")
            return false
        }
        if let empty = threads.values.first(where: { !$0.main && $0.last.isEmpty && !$0.busy }) {
            go(empty.id)
            return true
        }
        guard let backend, let thread = await attempt({ try await backend.create(title: nil, prompt: nil) }) else { return false }
        put(thread)
        go(thread.id)
        return true
    }

    func branch(_ message: Message) async {
        guard let backend else { return }
        let prompt = (message.mine ? "" : "Fortsätt på det här: ") + message.text
        let title = DocText.plain(message.text, limit: 34)
        guard let thread = await attempt({ try await backend.create(title: title, prompt: prompt) }) else { return }
        put(thread)
        go(thread.id)
    }

    func rename(_ title: String, in id: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let backend, let old = threads[id], !old.main, !clean.isEmpty, clean != old.title else { return }
        threads[old.id]?.title = clean
        Task {
            if await attempt({ try await backend.patch(old.id, ["title": clean]) }) == nil,
               threads[old.id]?.title == clean { threads[old.id]?.title = old.title }
        }
    }

    /// Tråden göms direkt men tas bort på servern först när det inte går att ångra längre.
    func removeThread(_ id: String) {
        guard id != ChatThread.mainID, threads[id] != nil else { return }
        finishRemoving()
        sheet = nil
        if at == id { go(ChatThread.mainID) }
        hidden.insert(id)
        leaving = id
        say("Tråden är borttagen") { [weak self] in self?.keepThread() }
        leavingTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.regret)) } catch { return }
            self?.finishRemoving()
        }
    }

    private func keepThread() {
        guard let id = leaving else { return }
        leavingTimer?.cancel()
        leaving = nil
        hidden.remove(id)
        toast = nil
        undo = nil
        go(id)
    }

    /// När tiden är ute, eller när man lämnar appen innan dess.
    private func finishRemoving() {
        guard let id = leaving, let backend else { return }
        leavingTimer?.cancel()
        leaving = nil
        if undo != nil {
            undo = nil
            toast = nil
        }
        let errand = isDemo ? nil : Errand("ta bort")
        removing.insert(id)
        Task {
            // Gick det inte fram kommer tråden tillbaka.
            if await attempt({ try await backend.remove(id) }) != nil { gone(id) }
            removing.remove(id)
            hidden.remove(id)
            errand?.end()
        }
    }

    // MARK: Skriva

    func send() {
        let thread = at
        var draft = self.draft
        guard paired, !draft.empty else { return }
        guard draft.strike == nil || draft.attached == 0 else { return say("Skicka bilden eller filen för sig.") }
        draft.text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        drafts[thread] = nil
        asked = (thread, Date())
        put(draft, doc: nil, in: thread)
        deliver()
    }

    /// Två saker kan inte ligga framme samtidigt. Det här görs så fort den första är borta.
    func closed() {
        let next = afterClosing
        afterClosing = nil
        next?()
    }

    /// Orden jag drog ett streck över är fel. Det rätta skrivs i fältet, eller lämnas tomt.
    func strike(_ words: String, in message: Message) {
        guard message.threadId == at else { return }
        var draft = self.draft
        // Det som redan står i fältet hör till något annat.
        guard draft.empty || draft.strike != nil else { return say("Skicka eller ta bort det du har börjat skriva först.") }
        draft.reply = message
        draft.strike = String(words.prefix(400))
        self.draft = draft
    }

    /// Man har börjat skriva, tala eller tagit fram kameran.
    func ready(camera: Bool = false) {
        guard let backend, !offline else { return }
        let key = at + (camera ? " kamera" : "")
        if let woken, woken.key == key, Date().timeIntervalSince(woken.at) < 45 { return }
        woken = (key, Date())
        let thread = at
        Task {
            let asked = Date()
            guard await !backend.awaken(thread, camera: camera) else { return }
            woken = nil
            stale(asked)
        }
    }

    /// Lägger det i utkorgen. Rösten väntar bara medan samtalet pågår.
    @discardableResult
    private func put(_ draft: Draft, doc: String?, in thread: String, now: Bool = false, id: String? = nil, at: Double? = nil) -> Outgoing {
        let item = Outgoing(id: id ?? "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                            thread: thread, at: at ?? Clock.now, draft: draft, doc: doc)
        outbox.append(item)
        if !now { keepMine() }
        let message = item.message
        pending[item.id] = message
        fresh.insert(item.id)
        messages[thread, default: []].append(message)
        sent += 1
        // Efter en sökträff långt bak ska samtalet tillbaka till nu, annars syns aldrig svaret.
        if parted.contains(thread) { Task { if thread == self.at { await catchUp() } } }
        if !isDemo { LocalAlerts.prepare() }
        answerHere()
        return item
    }

    @discardableResult
    func post(_ text: String, doc: String? = nil, to thread: String, now: Bool = false) async -> Message? {
        guard paired, !Task.isCancelled else { return nil }
        // Det som redan är på väg får komma fram först.
        for _ in 0..<60 where now && !offline && sending != nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard !Task.isCancelled else { return nil }
        if now, offline || sending != nil || next != nil || outbox.contains(where: { $0.thread == thread }) { return nil }
        let item = put(Draft(text: text), doc: doc, in: thread, now: now)
        guard now else {
            deliver()
            return item.message
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting in
                impatient[item.id] = waiting
                deliver()
            }
        } onCancel: {
            Task { @MainActor in
                if self.impatient[item.id] != nil { self.discard(item.id) }
            }
        }
    }

    /// Hur det går för en bubbla som inte har kommit fram.
    enum Journey: Equatable { case waiting, refused(String) }

    func journey(_ row: String) -> Journey? {
        guard let item = outbox.first(where: { $0.id == row }) else { return nil }
        if let problem = item.problem { return .refused(problem) }
        if outbox.first(where: { $0.thread == item.thread })?.id != row { return .waiting }
        return offline || item.tries > 0 ? .waiting : nil
    }

    func tryAgain(_ row: String) {
        guard let index = outbox.firstIndex(where: { $0.id == row }), row != sending else { return }
        let item = outbox[index]
        guard item.removed != true, item.draft == item.draft.whole else { return say("Välj Ändra först.") }
        retries.removeValue(forKey: row)?.cancel()
        outbox[index].problem = nil
        outbox[index].tries = 0
        keepMine()
        deliver()
    }

    /// Tillbaka till skrivfältet, om det är ledigt.
    func takeBack(_ row: String) {
        guard let item = outbox.first(where: { $0.id == row }) else { return }
        guard row != sending else { return say("Vänta på svaret från servern.") }
        let draft = drafts[item.shownIn] ?? Draft()
        guard draft.empty, draft.reply == nil else { return say("Skicka eller ta bort det du har börjat skriva först.") }
        var back = item.draft.whole
        if item.removed == true { back.reply = nil }
        drafts[item.shownIn] = back
        discard(row)
    }

    func discard(_ row: String) {
        guard let item = outbox.first(where: { $0.id == row }) else { return }
        guard row != sending || impatient[row] != nil else { return say("Vänta på svaret från servern.") }
        stopSending(row)
        if sketches[row] != nil { stopSketching() }
        outbox.removeAll { $0.id == row }
        retries.removeValue(forKey: row)?.cancel()
        let paths = pending[row]?.data.images ?? []
        pending[row] = nil
        release(paths)
        messages[item.shownIn]?.removeAll { $0.id == row }
        impatient.removeValue(forKey: row)?.resume(returning: nil)
        keepMine()
        deliver()
        answerHere()
    }

    /// Ett nej eller en paus i en tråd får inte stoppa en annan.
    private var next: Outgoing? {
        var seen: Set<String> = []
        return outbox.first { $0.removed != true && seen.insert($0.thread).inserted && $0.problem == nil && retries[$0.id] == nil }
    }

    func deliver() {
        saveTicks()
        guard delivering == nil, let backend, next != nil else { return }
        let current = session
        delivering = Task { [weak self] in
            await self?.deliverAll(backend, current)
            guard let self, current == self.session, !Task.isCancelled else { return }
            self.delivering = nil
            if self.active, self.next != nil { self.deliver() }
        }
    }

    private func stopSending(_ row: String) {
        guard sending == row else { return }
        sending = nil
        delivering?.cancel()
        delivering = nil
    }

    private func resetRetries() {
        for task in retries.values { task.cancel() }
        retries = [:]
        tickRetry?.cancel()
        tickRetry = nil
        tickPause = 2
    }

    private func deliverLater(_ item: Outgoing) {
        guard active else { return }
        retries[item.id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(30, 1.5 * pow(1.8, Double(item.tries))))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.retries[item.id] = nil
            self.deliver()
        }
    }

    private func deliverAll(_ backend: Backend, _ current: Int) async {
        while current == session, !Task.isCancelled, let item = next {
            if keeps, impatient[item.id] == nil, let shelf {
                // Skicka aldrig innan samma id och alla bilagor finns i telefonen.
                let saved = await shelf.written()
                // Telefonen kan ha hunnit svara under tiden. Då ska det svaret med.
                guard current == session, next == item else { continue }
                if !saved {
                    if let index = outbox.firstIndex(where: { $0.id == item.id }) {
                        outbox[index].problem = "Kunde inte spara i telefonen. Försök igen."
                    }
                    continue
                }
            }
            sending = item.id
            let asked = Date()
            do {
                var real = try await backend.send(item)
                guard current == session, !Task.isCancelled else { return }
                sending = nil
                guard real.mine, real.threadId == item.thread, real.clientId == nil || real.clientId == item.id else { throw ServerError.unreachable }
                real.clientId = item.id
                if pending[item.id]?.threadId == item.thread { adopt(item.id, real) }
            } catch {
                guard current == session, !Task.isCancelled else { return }
                sending = nil
                if case ServerError.login = error { return lostLogin() }
                guard let index = outbox.firstIndex(where: { $0.id == item.id }), outbox[index].removed != true else { continue }
                if impatient[item.id] != nil {
                    say((error as? LocalizedError)?.errorDescription ?? "Det gick inte fram.")
                    discard(item.id)
                    continue
                }
                if case ServerError.refused(let status, let why) = error, (400..<500).contains(status), status != 408, status != 429 {
                    outbox[index].problem = why
                    keepMine()
                    continue
                }
                outbox[index].tries = min(30, item.tries + 1)
                guard active else { return }
                // En bild får aldrig börja om linan. Då skulle den kunna skickas om och om igen.
                if item.draft.attached == 0, case ServerError.unreachable = error { stale(asked) }
                deliverLater(outbox[index])
            }
        }
    }

    // MARK: Utan nät

    /// Nätet är borta. Telefonen svarar själv på det som väntar, en fråga i taget.
    private func answerHere() {
        guard offline, active, sketching == nil, let item = outbox.first(where: isQuestion) else { return }
        let stock = stock(for: item)
        // Utan språkmodell kommer det sparade på en gång, eller ingenting. Då behövs inga prickar.
        if isDemo || PhoneMind.status == .ready { sketches[item.id] = "" }
        let write: @MainActor (String) -> Void = { [weak self] in
            if self?.sketching != nil { self?.sketches[item.id] = $0 }
        }
        let mind = self.mind ?? (isDemo ? Self.script : Self.real)
        sketching = Task { [weak self] in
            let text = await mind(item.draft.text, stock, write)
            guard let self, !Task.isCancelled else { return }
            self.sketching = nil
            self.sketched(item.id, text)
            self.answerHere()
        }
    }

    private func isQuestion(_ item: Outgoing) -> Bool {
        item.telefon == nil && item.removed != true && item.problem == nil && item.doc == nil && item.draft.strike == nil && impatient[item.id] == nil
            && item.draft.photos.isEmpty && item.draft.files.isEmpty && !unknown.contains(item.id) && PhoneMind.worth(item.draft.text)
    }

    private func sketched(_ id: String, _ text: String?) {
        if let text, let index = outbox.firstIndex(where: { $0.id == id }) {
            outbox[index].telefon = text
            let message = outbox[index].message
            if pending[id] != nil { pending[id] = message }
            if let row = messages[message.threadId]?.lastIndex(where: { $0.id == id }) { messages[message.threadId]?[row].data.telefon = text }
            keepMine()
        } else { unknown.insert(id) }
        sketches[id] = nil
    }

    private func stopSketching() {
        sketching?.cancel()
        sketching = nil
        if !sketches.isEmpty { sketches = [:] }
    }

    /// Hur långt telefonens svar har kommit.
    func sketch(of row: String, in thread: String) -> Reveal.Goal? {
        if let text = sketches[row] { return Reveal.Goal(count: text.count, streaming: true) }
        guard let text = messages[thread]?.last(where: { $0.row == row })?.data.telefon else { return nil }
        return Reveal.Goal(count: text.count, streaming: false)
    }

    private func stock(for item: Outgoing) -> Stock {
        var stock = Stock(name: settings.name)
        let odd: Set<Message.Kind> = [.error, .approve, .dator]
        stock.docs = docs.values.filter { !$0.editing }
        stock.messages = messages.values.joined().filter { pending[$0.row] == nil && !$0.streaming && !odd.contains($0.sort) }
        stock.memory = memory
        stock.cards = cards
        stock.flights = flights
        stock.spends = purse
        stock.local = currency
        stock.routines = routines
        stock.rates = rates
        stock.slots = isDemo ? [] : CalendarLink.shared.upcoming()
        // Bara det som sades före frågan. Nästa fråga kan redan ligga under den.
        for message in (messages[item.thread] ?? []).prefix(while: { $0.row != item.id }).filter({ !$0.streaming }).suffix(4) {
            let said = message.short(240)
            if !said.isEmpty { stock.talk.append((message.mine ? "Personen: " : "Duet: ") + said) }
            if let own = message.data.telefon { stock.talk.append("Duet: " + own.prefix(240)) }
        }
        return stock
    }

    /// Både en hämtad sida och en händelse kan hinna före HTTP-svaret.
    private func arrived(_ message: Message) {
        guard message.mine, let client = message.clientId, let own = pending[client], own.threadId == message.threadId else { return }
        // Bilderna finns redan i telefonen. De ska varken blinka till eller hämtas tillbaka.
        let paths = own.data.images ?? []
        if let sent = message.data.images, paths.count == sent.count {
            for (local, path) in zip(paths, sent) { RemotePicture.move(local, to: path, keep: !isDemo) }
        }
        keepFiles(message, client)
        stopSending(client)
        if sketches[client] != nil { stopSketching() }
        pending[client] = nil
        release(paths)
        retries.removeValue(forKey: client)?.cancel()
        outbox.removeAll { $0.id == client }
        impatient.removeValue(forKey: client)?.resume(returning: message)
        keepMine()
        deliver()
        answerHere()
    }

    /// Biljetten jag nyss skickade ska gå att öppna utan nät. Den finns redan här, så den behöver inte hämtas tillbaka.
    private func keepFiles(_ message: Message, _ client: String) {
        guard !isDemo else { return }
        if let files = message.data.files, let own = outbox.first(where: { $0.id == client })?.draft.files, own.count == files.count {
            for (file, picked) in zip(files, own) { if let path = file.url { PictureShelf.save(picked.blob.data, path) } }
        }
        let paths = message.papers.map(\.path)
        if !paths.isEmpty { Task { _ = await PictureShelf.secure(paths) } }
    }

    /// Egna bilder som inget väntande meddelande visar längre behöver inte ligga kvar i minnet.
    private func release(_ paths: [String]) {
        let used = Set(pending.values.flatMap { $0.data.images ?? [] })
        for path in paths where !used.contains(path) { OwnPictures.forget(path) }
    }

    // MARK: Widgetar och delat

    func write() {
        guard paired else { return }
        jump(ChatThread.mainID)
        menuOpen = false
        island = false
        writing = true
    }

    func interpret() {
        guard paired else { return }
        extra = nil
        sheet = nil
        watching = nil
        big = nil
        peeking = nil
        writing = false
        talking = false
        greeting = false
        menuOpen = false
        island = false
        banner = nil
        left = nil
        tappedAway += 1
        looking = false
        interpreting = true
    }

    /// Öppnar kameran. Från låsskärmen hamnar bilden alltid i Allt.
    func look(here: Bool = false) {
        guard paired else { return }
        if !here { jump(ChatThread.mainID) }
        extra = nil
        sheet = nil
        watching = nil
        big = nil
        peeking = nil
        writing = false
        talking = false
        interpreting = false
        greeting = false
        menuOpen = false
        island = false
        banner = nil
        left = nil
        tappedAway += 1
        pointed = nil
        looking = true
        ready(camera: true)
    }

    /// Visar svaret i sin bild, med öglan där han pekar.
    func point(at message: Message) {
        guard message.data.bild != nil, !looking else { return }
        tappedAway += 1
        pointed = message
        looking = true
    }

    /// En fråga till om bilden man har framme.
    func ask(_ text: String, about photo: Message, in thread: String) -> String {
        let item = put(Draft(text: text, reply: photo, camera: true), doc: nil, in: thread)
        deliver()
        return item.id
    }

    /// Skickar en bild från kameran. Svarar med raden, så att kameran kan följa vad som händer.
    func present(_ photo: Blob, in thread: String) -> String {
        let item = put(Draft(photos: [photo], camera: true), doc: nil, in: thread)
        deliver()
        return item.id
    }

    func open(doc id: String) {
        guard paired else { return }
        watching = nil
        talking = false
        interpreting = false
        looking = false
        greeting = false
        menuOpen = false
        left = nil
        Task {
            // Appen kan ha öppnats just nu.
            for _ in 0..<200 where docs[id] == nil { try? await Task.sleep(for: .milliseconds(30)) }
            guard docs[id] != nil else { return say("Dokumentet går inte att öppna just nu.") }
            sheet = .doc(id)
        }
    }

    /// Det som har bockats av i widgeten och delats från andra appar medan Duet var stängd.
    private func collect() {
        guard !isDemo, let server = backend as? Server else { return }
        Keychain.share(server)
        let waiting = WaitingTicks.load()
        let mine = waiting.filter { docs[$0.doc] != nil }
        if !mine.isEmpty {
            WaitingTicks.save(waiting.filter { docs[$0.doc] == nil })
            for tick in mine {
                if solid[tick.doc] == nil { solid[tick.doc] = docs[tick.doc] }
                ticks.removeAll { $0.doc == tick.doc && $0.label == tick.label && $0.nth == tick.nth }
                ticks.append(tick)
                docs[tick.doc]?.text = DocText.apply([tick], to: docs[tick.doc]?.text ?? "")
            }
            keepMine()
            saveTicks()
        }
        for parcel in Parcel.waiting() {
            let thread = threads.isEmpty || threads[parcel.thread] != nil ? parcel.thread : ChatThread.mainID
            guard !outbox.contains(where: { $0.id == parcel.id }), messages[thread]?.contains(where: { $0.row == parcel.id }) != true else {
                parcel.remove()
                continue
            }
            var draft = Draft(text: parcel.text)
            for piece in parcel.pieces {
                guard let data = parcel.content(piece) else { continue }
                if piece.picture { draft.photos.append(Blob(data)) } else { draft.files.append(PickedFile(name: piece.name, blob: Blob(data))) }
            }
            guard !draft.empty else {
                parcel.remove()
                continue
            }
            put(draft, doc: nil, in: thread, id: parcel.id, at: parcel.at)
            // Först när det ligger i appens egen utkorg får paketet försvinna.
            Task { [shelf] in if await shelf?.written() == true { parcel.remove() } }
        }
    }

    /// Trådarna som dela-knappen kan välja på. Widgetarna hämtar resten själva.
    private func tellOutside() {
        guard !isDemo, paired else { return }
        Common.write(ordered.prefix(10).map { ThreadTag(id: $0.id, title: $0.title) }, ThreadTag.file)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// iOS ger en halv minut när man lämnar appen. Det räcker oftast för att få iväg det sista.
    private func sendWhileLeaving() {
        guard !isDemo, paired, let shelf else { return }
        let errand = Errand("utkorg")
        deliver()
        Task { [weak self] in
            for _ in 0..<100 where self?.delivering != nil || self?.ticking != nil { try? await Task.sleep(for: .milliseconds(250)) }
            _ = await shelf.written()
            WidgetCenter.shared.reloadAllTimelines()
            errand.end()
        }
    }

    func stop(_ thread: String? = nil) {
        guard let backend else { return }
        let id = thread ?? at
        Task { await attempt { try await backend.stop(id) } }
    }

    func act(_ message: Message, state: String? = nil, reaction: String?? = nil, text: String? = nil) {
        guard let backend else { return }
        guard let original = messages[message.threadId]?.first(where: { $0.id == message.id }) else { return }
        if message.sort == .approve, original != message || original.state != nil { return }
        var next = original
        var body: [String: Any] = [:]
        if let state {
            next.state = state
            body["state"] = state
            sent += 1
        }
        if let reaction {
            next.reaction = reaction
            if let reaction { body["reaction"] = reaction } else { body["reaction"] = NSNull() }
        }
        if let text {
            next.text = text
            body["text"] = text
        }
        put(next)
        Task {
            let reply = await attempt { try await backend.act(message.id, body) }
            if messages[message.threadId]?.first(where: { $0.id == message.id }) == next {
                put(reply?.message ?? original)
            }
            if let thread = reply?.thread { put(thread) }
        }
    }

    // MARK: Dokument

    /// Ett dokument från servern. Det jag har bockat av men som inte har sparats än ligger kvar ovanpå.
    private func take(_ doc: Doc) {
        let mine = ticks.filter { $0.doc == doc.id }
        guard mine.isEmpty else {
            guard doc.version >= (solid[doc.id]?.version ?? 0) else { return }
            solid[doc.id] = doc
            var shown = doc
            if !doc.editing { shown.text = DocText.apply(mine, to: doc.text) }
            docs[doc.id] = shown
            if !doc.editing { saveTicks() }
            return
        }
        if doc.version >= (docs[doc.id]?.version ?? 0) { docs[doc.id] = doc }
    }

    private func drop(doc id: String) {
        docs[id] = nil
        solid[id] = nil
        ticks.removeAll { $0.doc == id }
    }

    /// Bockar av direkt i telefonen. Servern får veta det när den går att nå.
    func toggle(_ id: String, line: Int, seen: String) {
        guard paired, let doc = docs[id] else { return }
        if doc.editing { return say("Vänta tills Duet har skrivit klart.") }
        guard doc.text == seen, let text = DocText.toggle(doc.text, line: line), let tick = DocText.tick(doc.text, line: line, doc: id) else { return }
        if solid[id] == nil { solid[id] = doc }
        ticks.removeAll { $0.doc == id && $0.label == tick.label && $0.nth == tick.nth }
        ticks.append(tick)
        docs[id]?.text = text
        keepMine()
        saveTicks()
    }

    private var nextTick: String? { ticks.first { solid[$0.doc]?.editing == false }?.doc }

    private func saveTicks() {
        guard ticking == nil, tickRetry == nil, let backend, nextTick != nil else { return }
        let current = session
        ticking = Task { [weak self] in
            await self?.sendTicks(backend, current)
            guard let self, current == self.session else { return }
            self.ticking = nil
            guard self.nextTick != nil else { self.tickPause = 2; return }
            guard self.active else { return }
            let delay = self.tickPause
            self.tickPause = min(30, delay * 2)
            self.tickRetry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.tickRetry = nil
                self?.saveTicks()
            }
        }
    }

    private func sendTicks(_ backend: Backend, _ current: Int) async {
        var tries = 0
        while current == session, !Task.isCancelled, let id = nextTick, let base = solid[id], tries < 12 {
            tries += 1
            let batch = ticks.filter { $0.doc == id }
            let text = DocText.apply(batch, to: base.text)
            do {
                var saved = base
                if text != base.text {
                    let reply = try await backend.save(doc: id, text: text, version: base.version)
                    saved.text = text
                    if saved.version < Int.max { saved.version += 1 }
                    if let reply { saved = reply }
                }
                guard current == session, let latest = solid[id] else { return }
                if latest.version > saved.version || latest.editing { continue }
                ticks.removeAll { batch.contains($0) }
                keepMine()
                let left = ticks.filter { $0.doc == id }
                solid[id] = left.isEmpty ? nil : saved
                saved.text = DocText.apply(left, to: saved.text)
                docs[id] = saved
                keepKnown()
            } catch ServerError.refused(let status, _) {
                guard current == session else { return }
                // Någon annan hann före, eller så skriver Duet i det. Ta det som gäller och lägg bockarna ovanpå.
                guard status == 409 else {
                    if status == 404 || status == 400 || status == 413 {
                        ticks.removeAll { $0.doc == id }
                        docs[id] = solid.removeValue(forKey: id)
                        keepMine()
                        say("Det gick inte att bocka av.")
                        continue
                    }
                    return
                }
                guard let page = await attempt(quiet: true, { try await backend.open(base.threadId, before: nil) }),
                      current == session, solid[id] != nil, let fresh = page.docs.first(where: { $0.id == id }),
                      fresh.editing || fresh.version > base.version else { return }
                take(fresh)
            } catch ServerError.login {
                if current == session { lostLogin() }
                return
            } catch { return }
        }
    }

    // MARK: Fickan

    func inPocket(_ doc: String) -> Bool { pocket.contains(doc) }

    func pin(_ doc: String, _ on: Bool) {
        guard let backend else { return }
        let old = pocket
        pocket.removeAll { $0 == doc }
        if on { pocket.insert(doc, at: 0) }
        let wanted = pocket
        Task { if await attempt({ try await backend.pocket(wanted) }) == nil, pocket == wanted { pocket = old } }
    }

    // MARK: Framme

    @ObservationIgnored private var arriving: Task<Void, Never>?
    @ObservationIgnored private var sharedTrip: TripNow?

    /// Var på resan man är, för sidan och widgeten.
    var tripNow: TripNow {
        let away = TimeZone.current.identifier != TripNow.home
        let last = isDemo ? DemoScenes.arrived : away ? Arrival.stamps.last : nil
        let recent = Clock.now - 3 * 86_400_000
        return TripNow(flights: flights.filter { $0.landar > Clock.now - 60 * 86_400_000 }, costs: purse.filter { $0.at > recent }.map { .init(dag: $0.day, sek: $0.sek ?? 0) },
                       spot: last.map { .init(city: $0.city, zone: $0.zone, at: $0.at) })
    }

    /// Widgeten om resan läser det här, även när nätet är borta.
    private func shareTrip() {
        guard !isDemo, paired else { return }
        let trip = tripNow
        guard trip != sharedTrip else { return }
        sharedTrip = trip
        if trip != Common.read(TripNow.self, TripNow.file) {
            Common.write(trip, TripNow.file)
            WidgetCenter.shared.reloadTimelines(ofKind: "se.stamma.resan")
        }
    }

    /// Första gången appen öppnas efter landningen faller stämpeln. Gör man något annat just då väntar den till nästa gång.
    private func arrive() {
        guard !isDemo else { return }
        arriving?.cancel()
        arriving = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard let self, self.active, self.paired, self.extra == nil, self.sheet == nil, self.watching == nil, !self.away, !self.talking, !self.island, !Phone.shared.live,
                  self.draft.empty, let arrived = Arrival.due(zone: TimeZone.current.identifier, flights: self.flights, stamps: Arrival.stamps) else { return }
            Arrival.stamps.append(arrived)
            self.shareTrip()
            self.show(.arrival(arrived, fresh: true))
        }
    }

    // MARK: Reskassan

    /// Allt man har gjort av med, även det som bara finns i telefonen än.
    var purse: [Spend] {
        guard !unpaid.isEmpty else { return spends }
        let changed = Set(unpaid.map(\.id))
        return (spends.filter { !changed.contains($0.id) } + unpaid.compactMap(\.spend)).sorted { $0.at < $1.at }
    }
    func waits(_ spend: String) -> Bool { unpaid.contains { $0.id == spend } }

    /// Kronor i dag, med alla köp.
    var spentToday: Double {
        let today = TripNow.day(Clock.date(Clock.now))
        return purse.reduce(0) { $0 + ($1.day == today ? $1.sek ?? 0 : 0) }
    }

    /// Pengarna där man är. Telefonens klocka kan stå kvar hemma en stund efter landningen, så flyget dit räknas också.
    var currency: String? {
        if isDemo { return "VND" }
        if let code = QuickSum.currency(in: TimeZone.current.identifier) { return code }
        guard let last = flights.last(where: { $0.landar <= Clock.now }), Clock.now - last.landar < 40 * 86_400_000 else { return nil }
        return QuickSum.currency(in: last.till.zon)
    }

    func pay(_ spend: Spend) { change(PurseChange(id: spend.id, spend: spend)) }
    func refund(_ id: String) { change(PurseChange(id: id)) }

    private func change(_ one: PurseChange) {
        guard paired else { return }
        unpaid.removeAll { $0.id == one.id }
        unpaid.append(one)
        keepMine()
        shareTrip()
        settleUp()
    }

    private func heard(_ list: [Spend]) {
        purseTurn += 1
        spends = list
    }

    /// Skickar det som väntar, ett i taget. Samma post kan komma fram två gånger utan att räknas dubbelt.
    private func settleUp() {
        guard paying == nil, !unpaid.isEmpty, let backend else { return }
        let current = session
        paying = Task { [weak self] in
            await self?.settleAll(backend, current)
            if let self, current == self.session { self.paying = nil }
        }
    }

    private func settleAll(_ backend: Backend, _ current: Int) async {
        while current == session, !Task.isCancelled, let one = unpaid.first {
            let turn = purseTurn
            do {
                let list = try await backend.purse(one)
                guard current == session, !Task.isCancelled else { return }
                // Har kassan kommit två gånger under tiden är det en rättning i chatten, och då är svaret äldre.
                if purseTurn == turn || purseTurn == turn + 1 && !one.done(in: spends) { spends = list }
                shareTrip()
            } catch {
                guard current == session, !Task.isCancelled else { return }
                if case ServerError.login = error { return lostLogin() }
                // Utan nät ligger det kvar till nästa gång.
                guard case ServerError.refused(let status, let why) = error, (400..<500).contains(status), status != 408, status != 429 else { return }
                say(why)
            }
            unpaid.removeAll { $0 == one }
            keepMine()
            keepKnown()
        }
    }

    // MARK: Korten och vägen hem

    func show(_ page: Extra) {
        guard paired else { return }
        sheet = nil
        watching = nil
        big = nil
        peeking = nil
        writing = false
        talking = false
        interpreting = false
        looking = false
        greeting = false
        menuOpen = false
        island = false
        banner = nil
        left = nil
        tappedAway += 1
        extra = page
    }

    func remove(card id: String) {
        guard let backend, let place = cards.firstIndex(where: { $0.id == id }) else { return }
        let card = cards.remove(at: place)
        Task {
            guard await attempt({ try await backend.remove(card: id) }) == nil, !cards.contains(where: { $0.id == id }) else { return }
            cards.insert(card, at: min(place, cards.count))
        }
    }

    /// Man säger själv vad som ska ändras.
    func edit(card: HandCard) {
        write()
        draft.text += (draft.text.isEmpty ? "" : " ") + "Ändra kortet \(card.title): "
    }

    // MARK: Flygningarna

    private func put(_ list: [Flight]) {
        flights = list.sorted { $0.lyfter < $1.lyfter }
        shareTrip()
        followFlights()
    }

    /// Låsskärmen får bara ändras medan appen är framme. I flygläge finns inget läge att hämta, så det görs varje gång appen öppnas.
    private func followFlights() {
        guard !isDemo, active else { return }
        Task {
            for _ in 0..<20 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
            if active, paired { FlightWatch.shared.sync(flights) }
        }
    }

    /// Den som är på gång: i luften, eller nästa som lyfter. När allt är flyget den som landade sist.
    func flight(at now: Double = Clock.now) -> Flight? {
        let ahead = flights.first { $0.landar > now }
        // Man letar kanske fortfarande efter bagaget. Byter man plan är det nästa flyg som gäller.
        if let last = flights.last(where: { $0.landar <= now && $0.landar > now - 45 * 60_000 }), ahead.map({ $0.lyfter - last.landar > 24 * 3_600_000 }) ?? true { return last }
        return ahead ?? flights.last
    }

    func remove(flight id: String) {
        guard let backend, let flight = flights.first(where: { $0.id == id }) else { return }
        put(flights.filter { $0.id != id })
        Task {
            guard await attempt({ try await backend.remove(flight: id) }) == nil, !flights.contains(where: { $0.id == id }) else { return }
            put(flights + [flight])
        }
    }

    func askForCards() {
        jump(ChatThread.mainID)
        put(Draft(text: "Gör kort som jag kan räcka över på resan. Fråga om det du saknar, till exempel var jag bor."), doc: nil, in: ChatThread.mainID)
        deliver()
    }

    // MARK: Inställningar

    func change(_ edit: (inout Settings) -> Void) {
        guard let backend else { return }
        let old = settings
        edit(&settings)
        var body: [String: Any] = [:]
        if settings.name != old.name { body["name"] = settings.name }
        if !isDemo, settings.brief != old.brief { LocalAlerts.brief(settings.brief) }
        if settings.night != old.night { body["night"] = ["on": settings.night?.on ?? true] }
        if settings.kvall != old.kvall { body["kvall"] = ["on": settings.kvall?.on ?? true] }
        if settings.effort != old.effort { body["effort"] = settings.effort }
        if settings.initiativ != old.initiativ, let new = settings.initiativ { body["initiativ"] = new }
        if settings.brief != old.brief { body["brief"] = ["on": settings.brief.on, "time": settings.brief.time] }
        guard !body.isEmpty else { return }
        Task { await attempt { try await backend.change(body) } }
    }

    func forget(_ item: Memory) {
        guard let backend else { return }
        memory.removeAll { $0.id == item.id }
        Task { await attempt { try await backend.forget(item.id) } }
    }

    // MARK: Rutiner, sök och minnet från Claude

    /// Vid varje start läggs påminnelserna om, för en rutin kan ha försvunnit medan appen var stängd.
    private func put(_ list: [Routine], again: Bool = false) {
        guard again || list != routines else { return }
        routines = list
        if !isDemo { LocalAlerts.schedule(list) }
    }

    func change(_ routine: Routine) {
        guard let backend, let index = routines.firstIndex(where: { $0.id == routine.id }) else { return }
        let old = routines[index]
        guard old != routine else { return }
        var list = routines
        list[index] = routine
        put(list)
        var body: [String: Any] = [:]
        if old.on != routine.on { body["on"] = routine.on }
        if old.time != routine.time { body["time"] = routine.time }
        if (old.ring == true) != (routine.ring == true) { body["ring"] = routine.ring == true }
        if old.days != routine.days, let days = routine.days { body["days"] = days }
        if old.date != routine.date, let date = routine.date { body["date"] = date }
        Task {
            guard await attempt({ try await backend.change(routine: routine.id, body) }) == nil,
                  let now = routines.firstIndex(where: { $0.id == routine.id }), routines[now] == routine else { return }
            var list = routines
            list[now] = old
            put(list)
        }
    }

    func remove(_ routine: Routine) {
        guard let backend else { return }
        Task {
            guard await attempt({ try await backend.remove(routine: routine.id) }) != nil else { return }
            put(routines.filter { $0.id != routine.id })
        }
    }

    /// Nil: som i inställningarna.
    func think(_ level: String?, in thread: String) {
        guard let backend, let old = threads[thread], old.effort != level else { return }
        threads[thread]?.effort = level
        let wanted: Any = level.map { $0 as Any } ?? NSNull()
        Task {
            if await attempt({ try await backend.patch(thread, ["effort": wanted]) }) == nil,
               threads[thread]?.effort == level { threads[thread]?.effort = old.effort }
        }
    }

    func search(_ words: String) async -> [SearchHit]? {
        guard let backend else { return nil }
        if offline { return searchHere(words) }
        return await attempt { try await backend.search(words) }
    }

    /// Utan nät söks det som finns i telefonen.
    func searchHere(_ words: String) -> [SearchHit] {
        let wanted = words.split(separator: " ").map(String.init)
        func fits(_ text: String) -> Bool { wanted.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        func around(_ text: String) -> String {
            let plain = DocText.plain(text)
            guard let first = wanted.first, let place = plain.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(plain.prefix(160)) }
            let start = plain.index(place.lowerBound, offsetBy: -50, limitedBy: plain.startIndex) ?? plain.startIndex
            return (start == plain.startIndex ? "" : "…") + plain[start...].prefix(160)
        }
        var hits: [SearchHit] = []
        for thread in threads.values where !thread.main && fits(thread.title) {
            hits.append(SearchHit(id: thread.id, threadId: thread.id, thread: thread.title, at: thread.updatedAt, text: "", kind: "tråd"))
        }
        for doc in docs.values where fits(doc.title + " " + doc.text) {
            guard let thread = threads[doc.threadId] else { continue }
            hits.append(SearchHit(id: doc.id, threadId: thread.id, thread: doc.title, docId: doc.id, at: doc.updatedAt, text: around(doc.text), kind: "dokument"))
        }
        for (id, list) in messages {
            guard let thread = threads[id] else { continue }
            for message in list where !message.text.isEmpty && fits(message.text) {
                hits.append(SearchHit(id: message.row, threadId: id, thread: thread.title, messageId: message.id, at: message.at,
                                      text: around(message.text), kind: message.mine ? "jag" : "duet"))
            }
        }
        return Array(hits.sorted { $0.at > $1.at }.prefix(60))
    }

    func show(_ urls: [URL], first: URL) {
        closePeek()
        peeks = urls
        peeking = first
    }

    func closePeek() {
        Peek.remove(peeks)
        peeks = []
    }

    func open(_ hit: SearchHit) async {
        menuOpen = false
        banner = nil
        spot = nil
        guard threads[hit.threadId] != nil else { return }
        at = hit.threadId
        let request = reading + 1
        await read()
        guard active, request == reading, at == hit.threadId else { return }
        if let doc = hit.docId {
            if docs[doc] != nil { sheet = .doc(doc) }
            return
        }
        guard let id = hit.messageId else { return }
        if messages[at]?.contains(where: { $0.id == id }) != true { await reach(id) }
        guard at == hit.threadId, let message = messages[at]?.first(where: { $0.id == id }) else { return }
        // Listan måste hinna ritas innan den kan rulla dit.
        let number = reading
        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
        guard number == reading, at == hit.threadId else { return }
        spot = message.row
        do { try await Task.sleep(for: .seconds(2.4)) } catch {}
        if spot == message.row { spot = nil }
    }

    /// Hämtar samtalet runt ett meddelande långt bak i ett svep.
    private func reach(_ message: String) async {
        guard active, let backend else { return }
        let id = at
        reading += 1
        let number = reading
        let before = Dictionary((messages[id] ?? []).map { ($0.row, $0) }, uniquingKeysWith: { $1 })
        guard let page = await attempt({ try await backend.open(id, around: message) }), number == reading, at == id,
              page.thread.id == id, !Task.isCancelled else { return }
        load(page, before: before, around: page.newer == true)
        for doc in page.docs where docs[doc.id] == nil { take(doc) }
        if page.more { hasOlder.insert(id) } else { hasOlder.remove(id) }
        if page.newer == true { parted.insert(id) } else { parted.remove(id) }
    }

    /// Tillbaka från en sökträff långt bak till det som sägs nu.
    func catchUp() async {
        guard parted.contains(at) else { return }
        await read()
    }

    func fetchClaude(_ url: URL) async {
        guard let backend else { return }
        let current = session
        let data: Data
        do { data = try await Task.detached { try FilePick.read(url, limit: 2_499_999).data }.value }
        catch FilePick.Problem.big { return say("Filen är för stor.") }
        catch { return say("Filen gick inte att läsa.") }
        guard current == session else { return }
        guard let found = await attempt({ try await backend.claudeMemory(url.lastPathComponent, data) }) else { return }
        claude = found
        say("Nu känner jag till det Claude minns")
    }

    func shareCalendar(_ on: Bool) async {
        guard let backend else { return }
        sharesCalendar = on
        if isDemo { return }
        if on {
            guard await CalendarLink.shared.start() else {
                sharesCalendar = false
                return say("Tillåt kalendern för Duet i telefonens inställningar.")
            }
            CalendarLink.shared.sync(backend)
        } else {
            CalendarLink.shared.stop()
            await attempt { try await backend.calendar(nil) }
        }
    }

    func addToCalendar(_ message: Message) async {
        if !isDemo, let problem = await CalendarLink.shared.add(message) { return say(problem) }
        act(message, state: "added")
        say("Inlagt i kalendern")
    }

    func openBarkGuide(_ open: @escaping (URL) -> Void) {
        guard let backend else { return }
        Task { if let found = await attempt({ try await backend.barkGuide() }), let url = found { open(url) } }
    }

    func forgetLogins() {
        guard let backend else { return }
        Task { if await attempt({ try await backend.forgetLogins() }) != nil { say("Alla inloggningar är glömda") } }
    }

    func dropClaude() {
        guard let backend else { return }
        Task { if await attempt({ try await backend.claudeMemory(nil, nil) }) != nil { claude = nil } }
    }

    // MARK: Webbläsaren

    @discardableResult
    func machine(_ thread: String, _ action: String) async -> Bool {
        guard let backend, let machine = await attempt({ try await backend.machine(thread, action) }) else { return false }
        put(machine)
        return true
    }
}
