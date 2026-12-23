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
    func act(_ message: String, _ body: [String: Any]) async throws -> (message: Message, thread: ChatThread?)
    /// Svarar med dokumentet som det blev på servern.
    func save(doc: String, text: String, version: Int) async throws -> Doc?
    func pocket(_ docs: [String]) async throws
    func forget(_ memory: String) async throws
    func change(_ settings: [String: Any]) async throws
    func change(routine id: String, _ body: [String: Any]) async throws
    func remove(routine id: String) async throws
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
    func rightNow() async throws -> RightNow
    func home() async throws -> HomeState
    func home(do command: String) async throws -> HomeState
    func homePicture() async throws -> Data
}

extension Server: Backend {
    func frames(_ thread: String) async -> AsyncThrowingStream<Data, Error> { live(thread) }

    func events() async throws -> AsyncThrowingStream<ServerEvent, Error> {
        let bytes = try await stream("GET", "/api/events")
        return AsyncThrowingStream { continuation in
            let reading = Task.detached {
                do {
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines where line.hasPrefix("data: ") {
                        let data = Data(line.dropFirst(6).utf8)
                        // En händelse som appen inte förstår får inte stoppa resten.
                        if let event = try? decoder.decode(ServerEvent.self, from: data) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }
}

@MainActor @Observable
final class Store {
    enum Sheet: Identifiable, Equatable {
        case doc(String), settings, thread, routines, widgets, devices
        var id: String {
            switch self {
            case .doc(let id): "doc." + id
            case .settings: "settings"
            case .thread: "thread"
            case .routines: "routines"
            case .widgets: "widgets"
            case .devices: "devices"
            }
        }
    }

    private(set) var backend: Backend?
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
    var menuOpen = false
    var sheet: Sheet?
    /// Webbläsaren som visas i helskärm.
    var watching: String?
    /// Rader som visas i jättestor text, för att visa upp för någon annan.
    var big: [String]?
    /// Filer och bilder som är öppna i telefonens visare.
    var peeking: URL?
    private(set) var peeks: [URL] = []
    var talking = false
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
    @ObservationIgnored private var offlineTimer: Task<Void, Never>?
    @ObservationIgnored private var toastTimer: Task<Void, Never>?
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?
    @ObservationIgnored private var seenTimer: Task<Void, Never>?
    /// Mina bubblor som servern inte har svarat på än, efter clientId.
    @ObservationIgnored private var pending: [String: Message] = [:]
    @ObservationIgnored private let shelf: Shelf?
    @ObservationIgnored private var delivering: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Samtalet med rösten väntar på besked direkt i stället för att lägga sig i kö.
    @ObservationIgnored private var impatient: [String: CheckedContinuation<Message?, Never>] = [:]
    @ObservationIgnored private var ticks: [Tick] = []
    /// Dokumenten som servern har dem, medan mina avbockningar är på väg.
    @ObservationIgnored private var solid: [String: Doc] = [:]
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var keepingKnown: Task<Void, Never>?
    @ObservationIgnored private var keepingMine: Task<Void, Never>?
    @ObservationIgnored private var restoring = false
    /// Hur ny varje tråd var när den hämtades, så att inget hämtas två gånger i onödan.
    @ObservationIgnored private var fetched: [String: Double] = [:]
    /// Trådar där en sökning visar något långt bak. Nya meddelanden får inte hamna direkt under det gamla.
    private(set) var parted: Set<String> = []
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var refreshing = 0
    @ObservationIgnored private var reading = 0
    @ObservationIgnored private(set) var active = true

    var paired: Bool { backend != nil }
    var here: ChatThread? { threads[at] }
    var list: [Message]? { messages[at] }
    var ordered: [ChatThread] {
        threads.values.sorted { a, b in
            if a.main != b.main { return a.main }
            return a.updatedAt > b.updatedAt
        }
    }
    var elsewhere: Int { threads.values.filter { $0.id != at && ($0.unread > 0 || $0.needs) }.count }
    var draft: Draft {
        get { drafts[at] ?? Draft() }
        set { drafts[at] = newValue }
    }

    init(demo: Bool = false) {
        shelf = .shared
        if demo {
            useDemo()
            if ProcessInfo.processInfo.arguments.contains("entre") { greet() }
        } else if let server = Keychain.load() {
            backend = server
            home = server.base.absoluteString
            restore()
            greet()
        }
        KeepAwake.shared.onContact = { [weak self] in self?.deliver() }
        KeepAwake.shared.onNetwork = { [weak self] in
            guard let self, self.active else { return }
            self.follow()
        }
    }

    /// För testerna: en egen server och en egen hylla.
    init(backend: Backend, shelf: Shelf?) {
        self.shelf = shelf
        self.backend = backend
        isDemo = true
        restore()
        follow()
    }

    @ObservationIgnored private var home = ""

    // MARK: Hyllan

    /// Det som sparades senast visas direkt, innan servern har svarat.
    private func restore() {
        restoring = true
        defer { restoring = false }
        if let known = shelf?.known() {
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
            fetched = known.fetched
        }
        restoreMine()
    }

    private func restoreMine() {
        guard let mine = shelf?.mine(), mine.home == home else { return }
        drafts = mine.drafts.mapValues(\.whole)
        outbox = mine.outbox.map { item in
            var item = item
            item.draft = item.draft.whole
            return item
        }.filter { !$0.draft.empty }
        ticks = mine.ticks
        for item in outbox {
            pending[item.id] = item.message
            if messages[item.thread]?.contains(where: { $0.row == item.id }) != true { messages[item.thread, default: []].append(item.message) }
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
            return shelf.save(knownNow)
        }
        guard keepingKnown == nil else { return }
        keepingKnown = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self else { return }
            self.keepingKnown = nil
            shelf.save(self.knownNow)
        }
    }

    private var knownNow: Shelf.Known {
        let recent = Array(ordered.prefix(40))
        var kept: [String: [Message]] = [:]
        var older: Set<String> = []
        for thread in recent where !parted.contains(thread.id) {
            guard let list = messages[thread.id]?.filter({ pending[$0.row] == nil && !$0.streaming }) else { continue }
            kept[thread.id] = Array(list.suffix(80))
            if list.count > 80 || hasOlder.contains(thread.id) { older.insert(thread.id) }
        }
        let papers = docs.values.map { solid[$0.id] ?? $0 }.filter { !$0.editing && $0.text.utf8.count < 400_000 }
        return Shelf.Known(threads: recent, messages: kept, older: older, docs: papers.sorted { $0.updatedAt > $1.updatedAt }.prefix(150).map { $0 },
                           memory: memory, settings: settings, routines: routines, claude: claude, pocket: pocket,
                           fetched: fetched.filter { kept[$0.key] != nil })
    }

    /// Det jag själv har skrivit sparas genast när det skickas, och strax efter att man har slutat skriva.
    private func keepMine(soon: Bool = false) {
        guard keeps, let shelf else { return }
        keepingMine?.cancel()
        let save = { [self] in
            shelf.save(Shelf.Mine(home: home, drafts: drafts.filter { !$0.value.empty || $0.value.reply != nil }, outbox: outbox, ticks: ticks))
        }
        guard soon else { return save() }
        keepingMine = Task {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            save()
        }
    }

    // MARK: Koppla

    func useDemo() {
        guard !paired else { return }
        forgetAll()
        isDemo = true
        backend = Demo()
        follow()
    }

    func pair(_ link: PairLink) async throws {
        let current = session
        let server = try await Server.pair(link)
        guard current == session else { throw CancellationError() }
        guard Keychain.save(server) else { throw ServerError.refused(0, "Telefonen kunde inte spara kopplingen.") }
        forgetAll()
        isDemo = false
        backend = server
        home = server.base.absoluteString
        // Gick kopplingen ut ligger det jag hade skrivit kvar.
        restoring = true
        restoreMine()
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
            if keeping { Common.write(nil as [ThreadName]?, ThreadName.file) } else { Common.clear() }
            PictureShelf.clear()
            Keychain.save(nil)
            KeepAwake.shared.rest()
            NewsLog.shared.clear()
            WatchLink.shared.unpair()
            LockScreen.shared.clear()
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
        sleep()
        active = true
        toastTimer?.cancel()
        bannerTimer?.cancel()
        delivering?.cancel()
        delivering = nil
        retry?.cancel()
        retry = nil
        ticking?.cancel()
        ticking = nil
        keepingKnown?.cancel()
        keepingKnown = nil
        keepingMine?.cancel()
        for waiting in impatient.values { waiting.resume(returning: nil) }
        impatient = [:]
        toast = nil
        banner = nil
        offline = false
        hasOlder = []
        fresh = []
        RemotePicture.clearCache()
        outbox = []
        ticks = []
        solid = [:]
        pocket = []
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
        barkOn = false
        spot = nil
        if !isDemo { LocalAlerts.schedule([]) }
        routines = []
        at = ChatThread.mainID
        drafts = [:]
        sheet = nil
        watching = nil
        talking = false
        island = false
        menuOpen = false
        pending = [:]
    }

    // MARK: Kontakt

    /// Bara när man möts av Allt, och inte när man är mitt i något.
    func greet() {
        guard paired, at == ChatThread.mainID, !menuOpen, sheet == nil, watching == nil, !talking, !island, draft.empty,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning else { return }
        greeting = true
    }

    func showIsland() {
        guard paired else { return }
        if island { return islandPress += 1 }
        sheet = nil
        watching = nil
        talking = false
        menuOpen = false
        banner = nil
        greeting = false
        left = nil
        tappedAway += 1
        island = true
    }

    func wake() {
        active = true
        NSTimeZone.resetSystemTimeZone()
        if let left, Date().timeIntervalSince(left) > 20 * 60 { greet() }
        left = nil
        follow()
        seen()
        if !isDemo { LockScreen.shared.clearAnswered() }
        collect()
        deliver()
    }

    func sleep() {
        active = false
        greeting = false
        island = false
        left = Date()
        keepKnown(now: true)
        keepMine()
        tellOutside()
        sendWhileLeaving()
        reading += 1
        refreshing += 1
        seenTimer?.cancel()
        following?.cancel()
        following = nil
        offlineTimer?.cancel()
        offlineTimer = nil
        if !isDemo { WatchLink.shared.beat() }
    }

    private func follow() {
        following?.cancel()
        guard let backend else { return }
        following = Task { [weak self] in
            var pause = 1.0
            while !Task.isCancelled {
                do {
                    let events = try await backend.events()
                    for try await event in events {
                        guard !Task.isCancelled else { return }
                        pause = 1
                        self?.contact(true)
                        self?.take(event)
                    }
                } catch ServerError.login {
                    guard !Task.isCancelled else { return }
                    self?.lostLogin()
                    return
                } catch {}
                guard !Task.isCancelled else { return }
                self?.contact(false)
                do { try await Task.sleep(for: .seconds(pause)) } catch { return }
                pause = min(15, pause * 1.7)
            }
        }
    }

    private func contact(_ on: Bool) {
        if on {
            offlineTimer?.cancel()
            offlineTimer = nil
            if offline { offline = false }
            if !outbox.isEmpty || !ticks.isEmpty { deliver() }
        } else if offlineTimer == nil {
            offlineTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.offline = true
            }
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
            if current == session { lostLogin() }
            return nil
        } catch {
            guard current == session else { return nil }
            if quiet, case ServerError.unreachable = error { return nil }
            say((error as? LocalizedError)?.errorDescription ?? "Det gick inte.")
            return nil
        }
    }

    func say(_ text: String) {
        toast = text
        toastTimer?.cancel()
        toastTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3.2)) } catch { return }
            self?.toast = nil
        }
    }

    private func refresh() async {
        guard active, let backend else { return }
        refreshing += 1
        let number = refreshing
        let oldThreads = threads, oldMachines = machines, oldMemory = memory, oldSettings = settings
        guard let state = await attempt(quiet: true, { try await backend.state() }), number == refreshing else { return }
        threads = merged(state.threads, by: \.id, before: oldThreads, now: threads)
        machines = merged(state.datorer ?? [], by: \.threadId, before: oldMachines, now: machines)
        if oldMemory == memory { memory = state.memory }
        if oldSettings == settings { settings = state.settings }
        usage = state.usage
        claude = state.claude
        if let fickan = state.fickan { pocket = fickan }
        state.fickdokument?.forEach { take($0) }
        barkOn = state.bark == true
        if !isDemo { LocalAlerts.bark(barkOn) }
        put(state.rutiner ?? [], again: true)
        if !isDemo {
            LockScreen.shared.sync(threads)
            LocalAlerts.signing()
            LocalAlerts.brief(settings.brief)
            CalendarLink.shared.sync(backend)
        }
        followZone()
        if threads[at] == nil { at = ChatThread.mainID }
        // Trådar som togs bort någon annanstans medan appen var stängd.
        messages = messages.filter { threads[$0.key] != nil }
        docs = docs.filter { threads[$0.value.threadId] != nil }
        hasOlder = hasOlder.filter { threads[$0] != nil }
        await read()
        keepKnown()
        await fetchAhead()
    }

    /// De senaste trådarna hämtas i förväg, så att de finns även när nätet försvinner.
    private func fetchAhead() async {
        guard keeps, let backend else { return }
        let number = refreshing
        for thread in ordered.prefix(12) where thread.id != at && !thread.last.isEmpty {
            guard active, number == refreshing, !Task.isCancelled else { return }
            if messages[thread.id] != nil, fetched[thread.id] == thread.updatedAt { continue }
            let old = docs
            let before = Dictionary((messages[thread.id] ?? []).map { ($0.row, $0) }, uniquingKeysWith: { $1 })
            guard let page = try? await backend.open(thread.id, before: nil), threads[thread.id] != nil else { continue }
            for doc in page.docs where old[doc.id] == docs[doc.id] { take(doc) }
            load(page, before: before)
            fetched[thread.id] = page.thread.updatedAt
            keepKnown()
        }
    }

    /// Serverns klocka går som telefonens, så att morgonen kommer på morgonen även på resa.
    func followZone(_ here: TimeZone = .current) {
        let zone = here.identifier
        guard let backend, let old = settings.zon else { return }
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
        Task {
            // Gick det inte fram görs det om vid nästa hämtning.
            do { try await backend.change(["zon": zone]) } catch { return settings.zon = old }
            if !isDemo { ZoneLink.told(zone) }
            if moved { say("Ny tidszon. Nu går jag på lokal tid.") }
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
        let oldThread = threads[id], oldDocs = docs
        let before = Dictionary((messages[id] ?? []).map { ($0.row, $0) }, uniquingKeysWith: { $1 })
        guard let page = await attempt(quiet: messages[id] != nil, { try await backend.open(id, before: nil) }),
              number == reading, id == at, page.thread.id == id else { return }
        fetched[id] = page.thread.updatedAt
        if oldThread == threads[id] { put(page.thread) }
        for doc in page.docs where oldDocs[doc.id] == docs[doc.id] { take(doc) }
        parted.remove(id)
        load(page, before: before)
        seen()
        keepKnown()
    }

    private func load(_ page: ThreadPage, before: [String: Message]) {
        let id = page.thread.id
        let current = messages[id] ?? []
        var rows: [Message] = []
        var indices: [String: Int] = [:]
        for message in page.messages {
            if let client = message.clientId {
                pending[client] = nil
                arrived(client)
            }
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
        let overlap = page.more ? start : 0
        let history = current.prefix(overlap).filter { indices[$0.row] == nil }
        for message in current.dropFirst(overlap) {
            let changed = before[message.row] != message
            if let index = indices[message.row] ?? indices[message.id] {
                let fetched = rows[index]
                guard message.id == fetched.id else { continue }
                let longer = message.text.count > fetched.text.count
                if fetched.streaming && (longer || !message.streaming) || changed && !message.streaming { rows[index] = message }
            } else if changed || message.at >= last || pending[message.id] != nil {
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
        guard number == reading, id == at, first.id == messages[id]?.first?.id else { return nil }
        guard let page = result else {
            hasOlder.insert(id)
            return nil
        }
        var known = Set((messages[id] ?? []).map(\.row))
        messages[id] = page.messages.filter { known.insert($0.row).inserted } + (messages[id] ?? [])
        for doc in page.docs where docs[doc.id] == nil { take(doc) }
        if page.more { hasOlder.insert(id) }
        return first.row
    }

    // MARK: Händelser

    private func take(_ event: ServerEvent) {
        switch event.type {
        case "hello": Task { await refresh() }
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
        case "dator": if let machine = event.dator { put(machine) }
        default: break
        }
        // Texten som växer fram sparas när den är klar.
        if event.type != "delta", event.type != "docdelta", event.type != "dator" { keepKnown() }
    }

    private func grow(_ event: ServerEvent) {
        guard let id = event.id, let thread = event.threadId, let text = event.text,
              let index = messages[thread]?.lastIndex(where: { $0.id == id && $0.streaming }) else { return }
        messages[thread]?[index].text += text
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
        // Skyddsnät: tråden är klar men en bubbla är det inte, så något kom bort på vägen.
        if ended, thread.id == at, messages[at]?.contains(where: { $0.streaming }) == true { Task { await read() } }
        if !isDemo { LockScreen.shared.follow(thread) }
    }

    private func show(_ thread: ChatThread) {
        guard active, sheet == nil, !talking, !island, watching == nil else { return }
        banner = thread
        Haptics.landed()
        bannerTimer?.cancel()
        bannerTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5.2)) } catch { return }
            self?.banner = nil
        }
    }

    private func gone(_ id: String) {
        guard threads.removeValue(forKey: id) != nil else { return }
        messages[id] = nil
        hasOlder.remove(id)
        pending = pending.filter { $0.value.threadId != id }
        outbox.removeAll { $0.thread == id }
        parted.remove(id)
        if watching == id { watching = nil }
        if !isDemo { LockScreen.shared.remove(id) }
        drafts[id] = nil
        for doc in docs.values where doc.threadId == id { drop(doc: doc.id) }
        machines[id] = nil
        keepMine()
        if banner?.id == id { banner = nil }
        if at == id {
            sheet = nil
            talking = false
            go(ChatThread.mainID)
        }
    }

    private func put(_ message: Message) {
        if let client = message.clientId, pending[client] != nil { return adopt(client, message) }
        guard let index = messages[message.threadId]?.firstIndex(where: { $0.id == message.id || $0.row == message.row }) else {
            guard message.threadId == at || messages[message.threadId] != nil, !parted.contains(message.threadId) else { return }
            if message.threadId == at { fresh.insert(message.row) }
            messages[message.threadId, default: []].append(message)
            return
        }
        messages[message.threadId]?[index] = message
    }

    /// Servern ger meddelandet ett eget id. Det kan komma både som svar och som händelse, i valfri ordning.
    private func adopt(_ client: String, _ real: Message) {
        pending[client] = nil
        arrived(client)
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
        Task { await read() }
    }

    /// Från en notis, klockan eller låsskärmen. Tråden kan vara ny för appen.
    func jump(_ id: String) {
        sheet = nil
        watching = nil
        talking = false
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

    func rename(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let backend, let old = here, !old.main, !clean.isEmpty, clean != old.title else { return }
        threads[old.id]?.title = clean
        Task {
            if await attempt({ try await backend.patch(old.id, ["title": clean]) }) == nil,
               threads[old.id]?.title == clean { threads[old.id]?.title = old.title }
        }
    }

    func removeThread(_ id: String) async {
        guard let backend, await attempt({ try await backend.remove(id) }) != nil else { return }
        sheet = nil
        gone(id)
        say("Tråden är borttagen")
    }

    // MARK: Skriva

    func send() {
        let thread = at
        var draft = self.draft
        guard !draft.empty else { return }
        draft.text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        drafts[thread] = nil
        put(draft, doc: nil, in: thread)
        if parted.contains(thread) { Task { await catchUp() } }
        deliver()
    }

    /// Lägger det i utkorgen. Där ligger det kvar tills servern har svarat, även om appen stängs.
    @discardableResult
    private func put(_ draft: Draft, doc: String?, in thread: String, id: String? = nil, at: Double? = nil) -> Outgoing {
        let item = Outgoing(id: id ?? "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                            thread: thread, at: at ?? Clock.now, draft: draft, doc: doc)
        outbox.append(item)
        keepMine()
        pending[item.id] = item.message
        fresh.insert(item.id)
        messages[thread, default: []].append(item.message)
        sent += 1
        if !isDemo { LocalAlerts.prepare() }
        return item
    }

    /// Utan nät väntar meddelandet i utkorgen. Med `now` svarar den nil i stället, och då har inget lagts i kö.
    @discardableResult
    func post(_ text: String, doc: String? = nil, to thread: String, now: Bool = false) async -> Message? {
        guard paired else { return nil }
        let item = put(Draft(text: text), doc: doc, in: thread)
        guard now else {
            deliver()
            return item.message
        }
        return await withCheckedContinuation { waiting in
            impatient[item.id] = waiting
            deliver()
        }
    }

    /// Hur det går för en bubbla som inte har kommit fram.
    enum Journey: Equatable { case waiting, refused(String) }

    func journey(_ row: String) -> Journey? {
        guard let item = outbox.first(where: { $0.id == row }) else { return nil }
        if let problem = item.problem { return .refused(problem) }
        return offline || item.tries > 0 ? .waiting : nil
    }

    func tryAgain(_ row: String) {
        guard let index = outbox.firstIndex(where: { $0.id == row }) else { return }
        outbox[index].problem = nil
        outbox[index].tries = 0
        keepMine()
        deliver()
    }

    /// Tillbaka till skrivfältet, om det är ledigt.
    func takeBack(_ row: String) {
        guard let item = outbox.first(where: { $0.id == row }) else { return }
        guard (drafts[item.thread] ?? Draft()).empty else { return say("Skicka eller ta bort det du har börjat skriva först.") }
        discard(row)
        drafts[item.thread] = item.draft
    }

    func discard(_ row: String) {
        guard let item = outbox.first(where: { $0.id == row }) else { return }
        outbox.removeAll { $0.id == row }
        pending[row] = nil
        messages[item.thread]?.removeAll { $0.id == row }
        impatient.removeValue(forKey: row)?.resume(returning: nil)
        keepMine()
    }

    /// Skickar det som väntar, ett i taget och i ordning. Körs när nätet kommer tillbaka och när något har skrivits.
    func deliver() {
        saveTicks()
        guard delivering == nil, let backend, outbox.contains(where: { $0.problem == nil }) else { return }
        retry?.cancel()
        retry = nil
        let current = session
        delivering = Task { [weak self] in
            let reached = await self?.deliverAll(backend, current) ?? true
            guard let self, current == self.session else { return }
            self.delivering = nil
            // Något kan ha hunnit läggas till precis på slutet.
            if reached { if self.outbox.contains(where: { $0.problem == nil }) { self.deliver() } } else { self.deliverLater() }
        }
    }

    private func deliverLater() {
        let tries = outbox.first { $0.problem == nil }?.tries ?? 1
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(30, 1.5 * pow(1.8, Double(tries))))) } catch { return }
            guard let self, self.active else { return }
            self.retry = nil
            self.deliver()
        }
    }

    /// Falskt när servern inte gick att nå.
    private func deliverAll(_ backend: Backend, _ current: Int) async -> Bool {
        while let item = outbox.first(where: { $0.problem == nil }) {
            do {
                var real = try await backend.send(item.thread, item.body)
                guard current == session else { return true }
                if real.clientId == nil { real.clientId = item.id }
                arrived(item.id)
                if pending[item.id] != nil { adopt(item.id, real) }
                impatient.removeValue(forKey: item.id)?.resume(returning: real)
            } catch {
                guard current == session else { return true }
                if case ServerError.login = error {
                    lostLogin()
                    return true
                }
                // Händelsen kan ha hunnit före det tappade svaret. Då gick det fram.
                guard outbox.contains(where: { $0.id == item.id }) else { continue }
                if impatient[item.id] != nil {
                    say((error as? LocalizedError)?.errorDescription ?? "Det gick inte fram.")
                    discard(item.id)
                    continue
                }
                guard let index = outbox.firstIndex(where: { $0.id == item.id }) else { continue }
                if case ServerError.refused(let status, let why) = error, (400..<500).contains(status), status != 408, status != 429 {
                    outbox[index].problem = why
                    keepMine()
                    continue
                }
                outbox[index].tries += 1
                // Rösten kan inte stå och vänta bakom något som inte går fram.
                for row in Array(impatient.keys) { discard(row) }
                return false
            }
        }
        return true
    }

    /// Servern har det nu.
    private func arrived(_ client: String) {
        guard outbox.contains(where: { $0.id == client }) else { return }
        outbox.removeAll { $0.id == client }
        keepMine()
    }

    // MARK: Widgetar och delat

    func write() {
        guard paired else { return }
        jump(ChatThread.mainID)
        menuOpen = false
        island = false
        writing = true
    }

    func open(doc id: String) {
        guard paired else { return }
        watching = nil
        talking = false
        greeting = false
        menuOpen = false
        left = nil
        Task {
            // Appen kan ha öppnats just nu.
            for _ in 0..<60 where docs[id] == nil { try? await Task.sleep(for: .milliseconds(100)) }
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
            defer { parcel.remove() }
            let thread = threads.isEmpty || threads[parcel.thread] != nil ? parcel.thread : ChatThread.mainID
            guard !outbox.contains(where: { $0.id == parcel.id }), messages[thread]?.contains(where: { $0.row == parcel.id }) != true else { continue }
            var draft = Draft(text: parcel.text)
            for piece in parcel.pieces {
                guard let data = parcel.content(piece) else { continue }
                if piece.picture { draft.photos.append(Blob(data)) } else { draft.files.append(PickedFile(name: piece.name, blob: Blob(data))) }
            }
            if !draft.empty { put(draft, doc: nil, in: thread, id: parcel.id, at: parcel.at) }
        }
    }

    /// Trådarna som dela-knappen kan välja på. Widgetarna hämtar resten själva.
    private func tellOutside() {
        guard !isDemo, paired else { return }
        Common.write(ordered.prefix(10).map { ThreadName(id: $0.id, title: $0.title) }, ThreadName.file)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// iOS ger en halv minut när man lämnar appen. Det räcker oftast för att få iväg det sista.
    private func sendWhileLeaving() {
        guard !isDemo, !outbox.isEmpty || !ticks.isEmpty else { return }
        let errand = Errand("utkorg")
        deliver()
        Task { [weak self] in
            for _ in 0..<100 where self?.delivering != nil || self?.ticking != nil { try? await Task.sleep(for: .milliseconds(250)) }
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

    private func saveTicks() {
        guard ticking == nil, let backend, !ticks.isEmpty else { return }
        let current = session
        ticking = Task { [weak self] in
            await self?.sendTicks(backend, current)
            guard let self, current == self.session else { return }
            self.ticking = nil
            self.keepMine()
        }
    }

    private func sendTicks(_ backend: Backend, _ current: Int) async {
        var tries = 0
        while let id = ticks.first(where: { solid[$0.doc]?.editing != true })?.doc, tries < 12 {
            tries += 1
            guard let base = solid[id] ?? docs[id] else {
                ticks.removeAll { $0.doc == id }
                continue
            }
            let batch = ticks.filter { $0.doc == id }
            let text = DocText.apply(batch, to: base.text)
            do {
                var saved = base
                if text != base.text {
                    let reply = try await backend.save(doc: id, text: text, version: base.version)
                    saved.text = text
                    saved.version += 1
                    if let reply { saved = reply }
                }
                guard current == session else { return }
                ticks.removeAll { batch.contains($0) }
                if (solid[id]?.version ?? 0) > saved.version { saved = solid[id] ?? saved }
                let left = ticks.filter { $0.doc == id }
                solid[id] = left.isEmpty ? nil : saved
                saved.text = DocText.apply(left, to: saved.text)
                docs[id] = saved
            } catch ServerError.refused(let status, _) {
                guard current == session else { return }
                // Någon annan hann före, eller så skriver Duet i det. Ta det som gäller och lägg bockarna ovanpå.
                guard status == 409, let page = try? await backend.open(base.threadId, before: nil) else {
                    if status == 404 || status == 400 || status == 413 {
                        ticks.removeAll { $0.doc == id }
                        docs[id] = solid.removeValue(forKey: id)
                        say("Det gick inte att bocka av.")
                        continue
                    }
                    return
                }
                guard current == session else { return }
                guard let fresh = page.docs.first(where: { $0.id == id }) else {
                    drop(doc: id)
                    continue
                }
                solid[id] = fresh
                if fresh.editing { return }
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

    // MARK: Inställningar

    func change(_ edit: (inout Settings) -> Void) {
        guard let backend else { return }
        let old = settings
        edit(&settings)
        var body: [String: Any] = [:]
        if settings.name != old.name { body["name"] = settings.name }
        if !isDemo, settings.brief != old.brief { LocalAlerts.brief(settings.brief) }
        if settings.night != old.night { body["night"] = ["on": settings.night?.on ?? true] }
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
    private func searchHere(_ words: String) -> [SearchHit] {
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
        peeks = urls
        peeking = first
    }

    func open(_ hit: SearchHit) async {
        menuOpen = false
        banner = nil
        spot = nil
        guard threads[hit.threadId] != nil else { return }
        at = hit.threadId
        await read()
        guard at == hit.threadId else { return }
        if let doc = hit.docId {
            if docs[doc] != nil { sheet = .doc(doc) }
            return
        }
        guard let id = hit.messageId else { return }
        if messages[at]?.contains(where: { $0.id == id }) != true { await reach(id) }
        guard at == hit.threadId, let message = messages[at]?.first(where: { $0.id == id }) else { return }
        // Listan måste hinna ritas innan den kan rulla dit.
        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
        spot = message.row
        do { try await Task.sleep(for: .seconds(2.4)) } catch {}
        if spot == message.row { spot = nil }
    }

    /// Hämtar samtalet runt ett meddelande långt bak i ett svep.
    private func reach(_ message: String) async {
        guard let backend else { return }
        let id = at
        guard let page = await attempt({ try await backend.open(id, around: message) }), at == id else { return }
        let waiting = (messages[id] ?? []).filter { pending[$0.row] != nil }
        messages[id] = page.messages + waiting
        for doc in page.docs where docs[doc.id] == nil { take(doc) }
        if page.more { hasOlder.insert(id) } else { hasOlder.remove(id) }
        if page.newer == true { parted.insert(id) } else { parted.remove(id) }
    }

    /// Tillbaka från en sökträff långt bak till det som sägs nu.
    func catchUp() async {
        guard parted.contains(at) else { return }
        let id = at
        guard let backend, let page = await attempt({ try await backend.open(id, before: nil) }), at == id else { return }
        let last = page.messages.last?.at ?? 0
        let known = Set(page.messages.map(\.row))
        let newer = (messages[id] ?? []).filter { !known.contains($0.row) && ($0.at > last || pending[$0.row] != nil) }
        parted.remove(id)
        messages[id] = page.messages + newer
        if page.more { hasOlder.insert(id) } else { hasOlder.remove(id) }
    }

    func fetchClaude(_ url: URL) async {
        guard let backend else { return }
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return say("Filen gick inte att läsa.") }
        guard data.count < 2_500_000 else { return say("Filen är för stor.") }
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
