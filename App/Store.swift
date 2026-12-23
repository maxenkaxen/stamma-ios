import Foundation
import Observation
import SwiftUI

/// Det appen behöver av en server. `Server` pratar med den riktiga, `Demo` hittar på allt i telefonen.
@MainActor
protocol Backend {
    func state() async throws -> Snapshot
    func open(_ thread: String, before: Double?) async throws -> ThreadPage
    func create(title: String?, prompt: String?) async throws -> ChatThread
    func patch(_ thread: String, _ body: [String: Any]) async throws
    func remove(_ thread: String) async throws
    func stop(_ thread: String) async throws
    func send(_ thread: String, _ body: [String: Any]) async throws -> Message
    func act(_ message: String, _ body: [String: Any]) async throws -> (message: Message, thread: ChatThread?)
    func save(doc: String, text: String, version: Int) async throws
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

/// Det man håller på att skriva i en tråd.
struct Draft: Equatable {
    var text = ""
    var photos: [Data] = []
    var reply: Message?
    var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photos.isEmpty }
}

@MainActor @Observable
final class Store {
    enum Sheet: Identifiable, Equatable {
        case doc(String), settings, thread, routines
        var id: String {
            switch self {
            case .doc(let id): "doc." + id
            case .settings: "settings"
            case .thread: "thread"
            case .routines: "routines"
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
    var drafts: [String: Draft] = [:]
    var menuOpen = false
    var sheet: Sheet?
    /// Webbläsaren som visas i helskärm.
    var watching: String?
    var talking = false
    /// Duets egen ö med datorn och tv:n, från åtgärdsknappen.
    var island = false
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
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Mina bubblor som servern inte har svarat på än, efter clientId.
    @ObservationIgnored private var pending: [String: Message] = [:]
    /// Gick inte fram, men kan ha hunnit: samma id vid nästa försök ger ingen dubblett.
    @ObservationIgnored private var unsure: [String: (text: String, photos: [Data], reply: String?, doc: String?, id: String)] = [:]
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
        if demo {
            useDemo()
            if ProcessInfo.processInfo.arguments.contains("entre") { greet() }
        } else if let server = Keychain.load() {
            backend = server
            greet()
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
        follow()
        KeepAwake.shared.front()
    }

    func unpair() {
        if !isDemo {
            Keychain.save(nil)
            KeepAwake.shared.rest()
            NewsLog.shared.clear()
            WatchLink.shared.unpair()
            LockScreen.shared.clear()
            CalendarLink.shared.stop()
            LocalAlerts.bark(false)
            LocalAlerts.brief(Settings.Brief())
            sharesCalendar = false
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
        saving?.cancel()
        saving = nil
        toast = nil
        banner = nil
        offline = false
        hasOlder = []
        fresh = []
        RemotePicture.clearCache()
        unsure = [:]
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
        if let left, Date().timeIntervalSince(left) > 20 * 60 { greet() }
        left = nil
        follow()
        seen()
        if !isDemo { LockScreen.shared.clearAnswered() }
    }

    func sleep() {
        active = false
        greeting = false
        island = false
        left = Date()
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
        } else if offlineTimer == nil {
            offlineTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.offline = true
            }
        }
    }

    private func lostLogin() {
        unpair()
        say("Telefonen behöver kopplas igen.")
    }

    /// Kör något och visar felet om det inte gick. Svarar nil då.
    @discardableResult
    private func attempt<T>(_ work: () async throws -> T) async -> T? {
        let current = session
        do {
            let result = try await work()
            return current == session ? result : nil
        } catch is CancellationError { return nil } catch ServerError.login {
            if current == session { lostLogin() }
            return nil
        } catch {
            guard current == session else { return nil }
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
        guard let state = await attempt({ try await backend.state() }), number == refreshing else { return }
        threads = merged(state.threads, by: \.id, before: oldThreads, now: threads)
        machines = merged(state.datorer ?? [], by: \.threadId, before: oldMachines, now: machines)
        if oldMemory == memory { memory = state.memory }
        if oldSettings == settings { settings = state.settings }
        usage = state.usage
        claude = state.claude
        barkOn = state.bark == true
        if !isDemo { LocalAlerts.bark(barkOn) }
        put(state.rutiner ?? [], again: true)
        if !isDemo {
            LockScreen.shared.sync(threads)
            LocalAlerts.signing()
            LocalAlerts.brief(settings.brief)
            CalendarLink.shared.sync(backend)
        }
        if threads[at] == nil { at = ChatThread.mainID }
        let sending = Set(pending.values.map(\.threadId))
        messages = messages.filter { $0.key == at || sending.contains($0.key) }
        hasOlder = hasOlder.intersection([at])
        await read()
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
        guard let page = await attempt({ try await backend.open(id, before: nil) }),
              number == reading, id == at, page.thread.id == id else { return }
        if oldThread == threads[id] { put(page.thread) }
        for doc in page.docs where oldDocs[doc.id] == docs[doc.id] && doc.version >= (docs[doc.id]?.version ?? 0) {
            docs[doc.id] = doc
        }
        load(page, before: before)
        seen()
    }

    private func load(_ page: ThreadPage, before: [String: Message]) {
        let id = page.thread.id
        let current = messages[id] ?? []
        var rows: [Message] = []
        var indices: [String: Int] = [:]
        for message in page.messages {
            if let client = message.clientId { pending[client] = nil }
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
        for doc in page.docs where docs[doc.id] == nil { docs[doc.id] = doc }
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
        case "doc": if let doc = event.doc, doc.version >= (docs[doc.id]?.version ?? 0) { docs[doc.id] = doc }
        case "docdelta": if let id = event.id, let text = event.text, docs[id]?.editing == true { docs[id]?.text += text }
        case "memory": if let memory = event.memory { self.memory = memory }
        case "settings": if let settings = event.settings { self.settings = settings }
        case "rutiner": if let list = event.rutiner { put(list) }
        case "claude": claude = event.claude
        case "dator": if let machine = event.dator { put(machine) }
        default: break
        }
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
        unsure[id] = nil
        if watching == id { watching = nil }
        if !isDemo { LockScreen.shared.remove(id) }
        drafts[id] = nil
        docs = docs.filter { $0.value.threadId != id }
        machines[id] = nil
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
            guard message.threadId == at || messages[message.threadId] != nil else { return }
            fresh.insert(message.row)
            messages[message.threadId, default: []].append(message)
            return
        }
        messages[message.threadId]?[index] = message
    }

    /// Servern ger meddelandet ett eget id. Det kan komma både som svar och som händelse, i valfri ordning.
    private func adopt(_ client: String, _ real: Message) {
        pending[client] = nil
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
        let draft = self.draft
        guard !draft.empty else { return }
        let current = session
        drafts[thread] = nil
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            guard current == session else { return }
            if await post(text, photos: draft.photos, reply: draft.reply?.id, to: thread) == nil,
               current == session, threads[thread] != nil, drafts[thread] == nil || drafts[thread] == Draft() {
                drafts[thread] = draft
            }
        }
    }

    @discardableResult
    func post(_ text: String, photos: [Data] = [], reply: String? = nil, doc: String? = nil, to thread: String) async -> Message? {
        guard let backend else { return nil }
        let current = session
        var client = "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        if let previous = unsure.removeValue(forKey: thread), previous.text == text, previous.photos == photos,
           previous.reply == reply, previous.doc == doc {
            if let sent = messages[thread]?.first(where: { $0.row == previous.id }) { return sent }
            client = previous.id
        }
        var data = MessageData()
        data.replyTo = reply
        let images = photos.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
        if !images.isEmpty { data.images = images }
        let mine = Message(id: client, threadId: thread, role: "me", at: Clock.now, text: text, data: data, clientId: client)
        pending[client] = mine
        fresh.insert(client)
        messages[thread, default: []].append(mine)
        sent += 1
        if !isDemo { LocalAlerts.prepare() }

        var body: [String: Any] = ["text": text, "clientId": client]
        if !images.isEmpty { body["images"] = images }
        if let reply { body["replyTo"] = reply }
        if let doc { body["docId"] = doc }
        do {
            var real = try await backend.send(thread, body)
            guard current == session else { return nil }
            if real.clientId == nil { real.clientId = client }
            if pending[client] != nil { adopt(client, real) }
            return real
        } catch {
            guard current == session else { return nil }
            // Händelsen kan ha hunnit före det tappade svaret. Då gick det fram.
            guard pending.removeValue(forKey: client) != nil else { return messages[thread]?.first { $0.row == client } }
            messages[thread]?.removeAll { $0.id == client }
            unsure[thread] = (text, photos, reply, doc, client)
            if case ServerError.login = error { lostLogin() } else { say((error as? LocalizedError)?.errorDescription ?? "Det gick inte fram.") }
            return nil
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

    /// Avbockningar sparas i tur och ordning, och bara ovanpå den version man faktiskt såg.
    func toggle(_ id: String, line: Int, seen: String) {
        guard let backend, let doc = docs[id] else { return }
        if doc.editing { return say("Vänta tills Duet har skrivit klart.") }
        guard doc.text == seen, let text = DocText.toggle(doc.text, line: line) else { return }
        docs[id]?.text = text
        docs[id]?.version = doc.version + 1
        let before = saving
        let current = session
        saving = Task {
            await before?.value
            guard current == session, !Task.isCancelled else { return }
            if await attempt({ try await backend.save(doc: id, text: text, version: doc.version) }) == nil,
               current == session, let page = try? await backend.open(doc.threadId, before: nil),
               current == session, let fresh = page.docs.first(where: { $0.id == id }), docs[id]?.text == text {
                docs[id] = fresh
            }
        }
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
        return await attempt { try await backend.search(words) }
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
        for _ in 0..<40 {
            guard at == hit.threadId else { return }
            if let message = messages[at]?.first(where: { $0.id == id }) {
                spot = message.row
                do { try await Task.sleep(for: .seconds(2.4)) } catch {}
                if spot == message.row { spot = nil }
                return
            }
            let before = messages[at]?.count ?? 0
            _ = await older()
            guard (messages[hit.threadId]?.count ?? 0) > before else { return }
        }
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
