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
    func file(_ path: String) async throws -> Data
    func machine(_ thread: String, _ action: String) async throws -> Machine
    func input(_ thread: String, _ body: [String: Any]) async throws -> Server.InputReply
    func picture(_ thread: String) async throws -> Data
    func frames(_ thread: String) async -> AsyncThrowingStream<Data, Error>
    func events() async throws -> AsyncThrowingStream<ServerEvent, Error>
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
        case doc(String), settings, thread
        var id: String {
            switch self {
            case .doc(let id): "doc." + id
            case .settings: "settings"
            case .thread: "thread"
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
    private(set) var at = ChatThread.mainID
    private(set) var hasOlder: Set<String> = []
    private(set) var offline = false
    var drafts: [String: Draft] = [:]
    var menuOpen = false
    var sheet: Sheet?
    /// Webbläsaren som visas i helskärm.
    var watching: String?
    var talking = false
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
    @ObservationIgnored private var unsure: (thread: String, text: String, photos: Int, id: String)?
    /// Händelser som kom före trådens första hämtning.
    @ObservationIgnored private var early: [Message] = []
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
        } else if let server = Keychain.load() {
            backend = server
        }
    }

    // MARK: Koppla

    func useDemo() {
        isDemo = true
        backend = Demo()
        follow()
    }

    func pair(_ link: PairLink) async throws {
        let server = try await Server.pair(link)
        guard Keychain.save(server) else { throw ServerError.refused(0, "Telefonen kunde inte spara kopplingen.") }
        forgetAll()
        isDemo = false
        backend = server
        follow()
    }

    func unpair() {
        following?.cancel()
        if !isDemo { Keychain.save(nil) }
        forgetAll()
        isDemo = false
        backend = nil
        LockScreen.shared.clear()
    }

    private func forgetAll() {
        threads = [:]
        messages = [:]
        docs = [:]
        machines = [:]
        memory = []
        settings = Settings()
        usage = nil
        at = ChatThread.mainID
        drafts = [:]
        sheet = nil
        watching = nil
        talking = false
        menuOpen = false
        pending = [:]
        early = []
    }

    // MARK: Kontakt

    func wake() {
        active = true
        follow()
        seen()
        LockScreen.shared.clearAnswered()
    }

    func sleep() {
        active = false
        following?.cancel()
        following = nil
        offlineTimer?.cancel()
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
        do { return try await work() } catch is CancellationError { return nil } catch ServerError.login {
            lostLogin()
            return nil
        } catch {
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
        guard let backend, let state = await attempt({ try await backend.state() }) else { return }
        threads = Dictionary(state.threads.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        memory = state.memory
        settings = state.settings
        usage = state.usage
        machines = Dictionary((state.datorer ?? []).map { ($0.threadId, $0) }, uniquingKeysWith: { $1 })
        if threads[at] == nil { at = ChatThread.mainID }
        messages = messages.filter { $0.key == at }
        await read()
    }

    /// Bara den senast begärda hämtningen får rita. Ett äldre svar kan komma fram sist.
    private func read() async {
        guard let backend else { return }
        reading += 1
        let number = reading
        let id = at
        guard let page = await attempt({ try await backend.open(id, before: nil) }), number == reading, id == at else { return }
        load(page)
        seen()
    }

    private func load(_ page: ThreadPage) {
        let id = page.thread.id
        var known = Set(page.messages.map(\.id))
        known.formUnion(page.messages.compactMap(\.clientId))
        let last = page.messages.last?.at ?? 0
        // Behåll det som hann hända medan hämtningen var på väg.
        let recent = (messages[id] ?? []) + early
        var later: [Message] = []
        for message in recent where message.threadId == id && !known.contains(message.id) && message.at > last {
            if pending[message.id] == nil, !later.contains(where: { $0.id == message.id }) { later.append(message) }
        }
        let own = pending.values.filter { $0.threadId == id && !known.contains($0.id) }.sorted { $0.at < $1.at }
        early = []
        threads[id] = page.thread
        messages[id] = page.messages + later + own
        if page.more { hasOlder.insert(id) } else { hasOlder.remove(id) }
        for doc in page.docs { docs[doc.id] = doc }
    }

    /// Svarar med id:t på raden som låg överst, så att vyn kan stå kvar.
    func older() async -> String? {
        let id = at
        guard let backend, hasOlder.contains(id), let first = messages[id]?.first else { return nil }
        hasOlder.remove(id)
        guard let page = await attempt({ try await backend.open(id, before: first.at) }) else {
            hasOlder.insert(id)
            return nil
        }
        let known = Set((messages[id] ?? []).map(\.id))
        messages[id] = page.messages.filter { !known.contains($0.id) } + (messages[id] ?? [])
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
        case "doc": if let doc = event.doc { docs[doc.id] = doc }
        case "docdelta": if let id = event.id, let text = event.text { docs[id]?.text += text }
        case "memory": if let memory = event.memory { self.memory = memory }
        case "settings": if let settings = event.settings { self.settings = settings }
        case "dator": if let machine = event.dator { put(machine) }
        default: break
        }
    }

    private func grow(_ event: ServerEvent) {
        guard let id = event.id, let thread = event.threadId, let text = event.text,
              let index = messages[thread]?.lastIndex(where: { $0.id == id }) else { return }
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
        if !isDemo { LockScreen.shared.follow(thread) }
    }

    private func show(_ thread: ChatThread) {
        guard active, sheet == nil, !talking, watching == nil else { return }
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
        drafts[id] = nil
        docs = docs.filter { $0.value.threadId != id }
        machines[id] = nil
        if banner?.id == id { banner = nil }
        if at == id { go(ChatThread.mainID) }
    }

    private func put(_ message: Message) {
        if let client = message.clientId, pending[client] != nil { return adopt(client, message) }
        guard let index = messages[message.threadId]?.firstIndex(where: { $0.id == message.id }) else {
            guard messages[message.threadId] != nil else {
                if message.threadId == at { early.append(message) }
                return
            }
            fresh.insert(message.row)
            messages[message.threadId]?.append(message)
            return
        }
        messages[message.threadId]?[index] = message
    }

    /// Servern ger meddelandet ett eget id. Det kan komma både som svar och som händelse, i valfri ordning.
    private func adopt(_ client: String, _ real: Message) {
        pending[client] = nil
        guard var list = messages[real.threadId], let index = list.firstIndex(where: { $0.id == client }) else { return put(real) }
        if list.contains(where: { $0.id == real.id }) { list.remove(at: index) } else { list[index] = real }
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

    func go(_ id: String) {
        menuOpen = false
        banner = nil
        guard threads[id] != nil || id == ChatThread.mainID else { return }
        at = id
        Task { await read() }
    }

    /// Från en notis, klockan eller låsskärmen. Tråden kan vara ny för appen.
    func jump(_ id: String) {
        sheet = nil
        watching = nil
        talking = false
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
        threads[thread.id] = thread
        go(thread.id)
        return true
    }

    func branch(_ message: Message) async {
        guard let backend else { return }
        let prompt = (message.mine ? "" : "Fortsätt på det här: ") + message.text
        let title = DocText.plain(message.text, limit: 34)
        guard let thread = await attempt({ try await backend.create(title: title, prompt: prompt) }) else { return }
        threads[thread.id] = thread
        go(thread.id)
    }

    func rename(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let backend, let old = here, !old.main, !clean.isEmpty, clean != old.title else { return }
        threads[old.id]?.title = clean
        Task {
            if await attempt({ try await backend.patch(old.id, ["title": clean]) }) == nil { threads[old.id]?.title = old.title }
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
        drafts[thread] = nil
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if await post(text, photos: draft.photos, reply: draft.reply?.id, to: thread) == nil, drafts[thread]?.empty ?? true {
                drafts[thread] = draft
            }
        }
    }

    @discardableResult
    func post(_ text: String, photos: [Data] = [], reply: String? = nil, doc: String? = nil, to thread: String) async -> Message? {
        guard let backend else { return nil }
        var client = "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        if let unsure, unsure.thread == thread, unsure.text == text, unsure.photos == photos.count { client = unsure.id }
        unsure = nil
        var data = MessageData()
        data.replyTo = reply
        let images = photos.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
        if !images.isEmpty { data.images = images }
        let mine = Message(id: client, threadId: thread, role: "me", at: Clock.now, text: text, data: data, clientId: client)
        pending[client] = mine
        fresh.insert(client)
        messages[thread]?.append(mine)
        sent += 1
        if !isDemo { LocalAlerts.prepare() }

        var body: [String: Any] = ["text": text, "clientId": client]
        if !images.isEmpty { body["images"] = images }
        if let reply { body["replyTo"] = reply }
        if let doc { body["docId"] = doc }
        do {
            let real = try await backend.send(thread, body)
            if pending[client] != nil { adopt(client, real) }
            return real
        } catch {
            // Händelsen kan ha hunnit före det tappade svaret. Då gick det fram.
            guard pending.removeValue(forKey: client) != nil else { return mine }
            messages[thread]?.removeAll { $0.id == client }
            unsure = (thread, text, photos.count, client)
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
        var next = message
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
            guard let reply = await attempt({ try await backend.act(message.id, body) }) else { return put(message) }
            put(reply.message)
            if let thread = reply.thread { threads[thread.id] = thread }
        }
    }

    // MARK: Dokument

    /// Avbockningar sparas i tur och ordning, och bara ovanpå den version man faktiskt såg.
    func toggle(_ id: String, line: Int, seen: String) {
        guard let backend, let doc = docs[id] else { return }
        if doc.editing { return say("Vänta tills Stämma har skrivit klart.") }
        guard doc.text == seen, let text = DocText.toggle(doc.text, line: line) else { return }
        docs[id]?.text = text
        docs[id]?.version = doc.version + 1
        let before = saving
        saving = Task {
            await before?.value
            if await attempt({ try await backend.save(doc: id, text: text, version: doc.version) }) == nil,
               let page = try? await backend.open(doc.threadId, before: nil) {
                for fresh in page.docs { docs[fresh.id] = fresh }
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

    // MARK: Webbläsaren

    @discardableResult
    func machine(_ thread: String, _ action: String) async -> Bool {
        guard let backend, let machine = await attempt({ try await backend.machine(thread, action) }) else { return false }
        put(machine)
        return true
    }
}
