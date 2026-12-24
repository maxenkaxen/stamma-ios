import Foundation
import UIKit

/// Påhittat innehåll utan server: för att titta runt, för UI-testerna och för skärmbilderna.
@MainActor
final class Demo: Backend {
    private var threads: [String: ChatThread] = [:]
    private var messages: [String: [Message]] = [:]
    private var docs: [String: Doc] = [:]
    private var machine: Machine?
    private var memory = [Memory(id: "m1", text: "Flyger helst på morgonen"), Memory(id: "m2", text: "Äter inte skaldjur")]
    private var settings = Settings(name: "Kim", brief: Settings.Brief(on: true, time: "07:30"), effort: "low", night: .init(on: true))
    private var claude: ClaudeMemory?
    private var fickan = ["rom.plan"]
    private var cards = DemoScenes.cards
    private var flights = DemoScenes.flights
    private var spends = DemoScenes.spends
    private var routines = [
        Routine(id: "r1", title: "Veckans matpriser", text: "Jämför priset på det vi brukar köpa i tre butiker och visa var det är billigast.",
                kind: "uppdrag", time: "10:00", days: [7], date: nil, on: true, threadId: "allt"),
        Routine(id: "r4", title: "Väckning", text: "Väck mig", kind: "påminnelse", time: "07:00", days: [1, 2, 3, 4, 5], date: nil, on: true, threadId: "allt", ring: true),
        Routine(id: "r2", title: "Ring farmor", text: "Ring farmor och fråga om lördagen", kind: "påminnelse", time: "15:00", days: nil, date: "2027-01-09", on: true, threadId: "tal"),
        Routine(id: "r3", title: "Träning", text: "Packa träningsväskan", kind: "påminnelse", time: "07:15", days: [1, 3, 5], date: nil, on: false, threadId: "allt"),
    ]
    private var listener: AsyncThrowingStream<ServerEvent, Error>.Continuation?
    /// Nätet är borta, på låtsas.
    private var down = false
    private var lease = Renewal(finns: true, inloggad: true, parkopplad: true, till: Clock.now + 2.6 * 86_400_000)
    private var viewers: [UUID: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var count = 0
    private var sentPictures: [String: Data] = [:]
    private var page = DemoPage()
    private var house = HomeState(dator: .init(ip: "192.0.2.10", mac: "02:00:00:00:00:01", vaken: true), tv: .init(ip: "192.0.2.11", mac: "02:00:00:00:00:02"), visar: .dator, finns: true)

    private var notes = [
        Watched(id: "w1", text: "Fråga hur intervjun på biblioteket gick", at: Clock.now + 26 * 3_600_000, trad: "Allt"),
        Watched(id: "w2", text: "Kolla om Vera har svarat om cykeln", at: Clock.now + 50 * 3_600_000, trad: "Cykeln"),
        Watched(id: "w3", text: "Titta på vädret i Rom inför packningen", at: Clock.now + 200 * 3_600_000, trad: "Rom i februari"),
    ]

    init() {
        let now = Clock.now
        let minute = 60_000.0
        thread("allt", "Allt", at: now - 4 * minute, main: true)
        thread("bord", "Bord på fredag", at: now - 2 * minute, unread: 1)
        thread("rom", "Rom i februari", at: now - 9 * minute, unread: 1)
        thread("cykel", "Sälja cykeln", at: now - 38 * minute)
        thread("tal", "Talet till farmor", at: now - 26 * 60 * minute)
        docs["rom.plan"] = Doc(id: "rom.plan", threadId: "rom", title: "Rom i februari", icon: "plan", text: DemoText.rome,
                               updatedAt: now - 9 * minute, editing: false, version: 1)
        docs["tal.tal"] = Doc(id: "tal.tal", threadId: "tal", title: "Tal till farmor 80 år", icon: "text", text: DemoText.speech,
                              updatedAt: now - 26 * 60 * minute, editing: false, version: 1)

        var morning = MessageData()
        morning.hello = "God morgon, Kim"
        morning.points = [
            .init(title: "Fredag", text: "Det finns ett bord för fyra klockan 19. Säg ja, så bokar jag.", threadId: "bord"),
            .init(title: "Cykeln", text: "Vera bjuder 3 800 kr. Svaret är skrivet och väntar på dig.", threadId: "cykel"),
            .init(title: "Rom", text: "Planen är klar och landar 1 200 kr under budget.", docId: "rom.plan"),
        ]
        add("allt", .brief, "God morgon, Kim. Tre saker i dag: bordet på fredag, cykeln och Rom.", morning, at: now - 4 * minute)
        var idea = MessageData()
        idea.why = "Ni blir sex personer på torsdag. Jag kan göra en meny och en inköpslista."
        idea.prompt = "Planera julmaten för sex personer på torsdag"
        add("allt", .suggest, "Planera julmaten", idea, at: now - 4 * minute + 2)

        add("bord", .text, "Hitta ett bord för fyra på fredag, gärna italienskt", at: now - 6 * minute, mine: true)
        add("bord", .text, "Jag kollar vad som är ledigt i närheten av er.", at: now - 6 * minute + 1)
        var browser = MessageData()
        browser.steps = ["Öppnar trattoria.example", "Väljer fredag", "Fyller i fyra personer", "Väljer 19:00"].enumerated().map {
            BrowserStep(at: now - 5 * minute + Double($0.offset) * 4000, text: $0.element)
        }
        browser.url = "https://trattoria.example/boka"
        browser.title = "Boka bord"
        add("bord", .dator, "Bord på fredag", browser, at: now - 5 * minute)
        var ask = MessageData()
        ask.detail = "Boka bord"
        ask.host = "trattoria.example"
        ask.button = "Boka bord"
        ask.title = "Boka bord"
        add("bord", .approve, "Bokar bord för fyra, fredag klockan 19:00", ask, at: now - 2 * minute)
        machine = Machine(threadId: "bord", state: .working, url: "https://trattoria.example/boka", title: "Boka bord",
                          step: "Väntar på ditt ja", reason: nil, w: 390, h: 720, at: now)
        threads["bord"]?.busy = true
        threads["bord"]?.status = "Väntar på ditt ja"

        add("rom", .text, "Planera fyra dagar i Rom i februari. Max 12 600 kr, och inget stressigt", at: now - 14 * minute, mine: true)
        var ticket = MessageData()
        ticket.files = [SentFile(name: "Flygbiljett Rom.pdf", url: "/api/files/biljett.pdf", size: 184_000, sort: "pdf", sidor: 2)]
        add("rom", .text, "Biljetten är redan köpt", ticket, at: now - 13.5 * minute, mine: true)
        add("rom", .text, "Härligt! Jag kollar flyg, boende och vad som är värt att boka i förväg.", at: now - 13 * minute, reaction: "👍")
        var plan = MessageData()
        plan.docId = "rom.plan"
        add("rom", .doc, "Rom i februari", plan, at: now - 9 * minute)
        var pick = MessageData()
        pick.options = ["Lugnare lördag", "Utflykt till Tivoli"]
        add("rom", .choice, "Vill du ha en lugnare lördag, eller en utflykt till Tivoli?", pick, at: now - 9 * minute + 1)

        var weekly = MessageData()
        weekly.kind = "uppdrag"
        weekly.routineId = "r1"
        add("tal", .rutin, "Veckans matpriser", weekly, at: now - 1580 * minute)
        var party = MessageData()
        party.date = "2027-01-16"
        party.time = "18:00"
        party.slut = "23:00"
        party.plats = "Festlokalen"
        add("tal", .kalender, "Farmors kalas", party, at: now - 1579 * minute)

        add("cykel", .text, "Hjälp mig sälja cykeln. Jag vill ha minst 4 000", at: now - 300 * minute, mine: true)
        var call = MessageData()
        call.samtal = "s1"
        add("cykel", .text, "Hej! Har någon hört av sig om cykeln?", call, at: now - 200 * minute, mine: true)
        add("cykel", .text, "Hej! Två har frågat, och Vera verkar mest intresserad. Jag svarar henne och skriver när jag vet mer.", call, at: now - 197 * minute)
        add("cykel", .text, "Vera bjuder 3 800 kr och kan hämta idag. Det är 200 kr under din gräns, så jag föreslår att du möter på mitten.", at: now - 38 * minute)
        var mail = MessageData()
        mail.kind = "mejl"
        mail.to = "Vera"
        mail.subject = "Cykeln"
        add("cykel", .draft, "Hej Vera!\n\nKul att du gillar den. Kan vi säga 4 000 kr så är den din? Då får du med låset, och du kan hämta den efter klockan 17 idag.\n\nHälsningar\nKim", mail, at: now - 38 * minute + 1)

        var talk = MessageData()
        talk.docId = "tal.tal"
        add("tal", .doc, "Tal till farmor 80 år", talk, at: now - 1560 * minute)
        add("tal", .text, "Det tar ungefär en minut att läsa. Vill du ha det roligare eller mer rörande?", at: now - 1560 * minute + 1)
        for id in Array(threads.keys) { summarize(id) }
    }

    // MARK: Bygga

    private func thread(_ id: String, _ title: String, at: Double, main: Bool = false, unread: Int = 0) {
        threads[id] = ChatThread(id: id, title: title, main: main, busy: false, status: nil, unread: unread, needs: false, updatedAt: at, last: "")
        messages[id] = []
    }

    @discardableResult
    private func add(_ thread: String, _ kind: Message.Kind, _ text: String, _ data: MessageData = MessageData(), at: Double? = nil,
                     mine: Bool = false, streaming: Bool = false, reaction: String? = nil, client: String? = nil) -> Message {
        count += 1
        var message = Message(id: "x\(count)", threadId: thread, role: mine ? "me" : "ai", kind: kind, at: at ?? Clock.now, text: text,
                              data: data, streaming: streaming, clientId: client)
        message.reaction = reaction
        messages[thread]?.append(message)
        return message
    }

    private func summarize(_ id: String) {
        guard var thread = threads[id], let list = messages[id] else { return }
        let asks: Set<Message.Kind> = [.draft, .choice, .approve]
        let waiting = list.last { asks.contains($0.sort) && $0.state == nil }
        thread.needs = waiting != nil
        thread.wants = switch waiting?.sort {
        case .approve: "Godkänn bokningen"
        case .draft: "Utkast till " + (waiting?.data.to ?? "Vera")
        default: waiting?.text
        }
        if let last = list.last(where: { !$0.text.isEmpty }) { thread.last = String(DocText.plain(last.text, limit: 90)) }
        threads[id] = thread
        listener?.yield(ServerEvent(type: "thread", thread: thread))
    }

    private func change(_ message: Message) {
        guard let index = messages[message.threadId]?.firstIndex(where: { $0.id == message.id }) else { return }
        messages[message.threadId]?[index] = message
        listener?.yield(ServerEvent(type: "message", message: message))
    }

    // MARK: Uppspelning

    private func run(_ id: String, _ work: @escaping @MainActor () async throws -> Void) {
        running[id]?.cancel()
        status(id, "Tänker")
        running[id] = Task {
            do {
                try await Task.sleep(for: .seconds(1.2))
                try await work()
            } catch {}
            guard !Task.isCancelled else { return }
            finish(id)
        }
    }

    private func finish(_ id: String) {
        running[id] = nil
        threads[id]?.busy = false
        threads[id]?.status = nil
        for message in messages[id] ?? [] where message.streaming {
            var done = message
            done.streaming = false
            change(done)
        }
        for doc in docs.values where doc.threadId == id && doc.editing { close(doc) }
        summarize(id)
    }

    private func status(_ id: String, _ text: String) {
        threads[id]?.busy = true
        threads[id]?.status = text
        summarize(id)
    }

    /// En rad i taget, som när Claude läser menyn uppifrån.
    private func menu(_ id: String, _ bild: String?) async throws {
        var data = MessageData()
        data.bild = bild
        data.order = .init(text: "Cho tôi xin {}. Cảm ơn!", valuta: "₫")
        try await reply(id, DemoScenes.menuText)
        guard var message = messages[id]?.last else { return }
        for spot in DemoScenes.menu {
            data.spots = (data.spots ?? []) + [spot]
            message.data = data
            change(message)
            try await Task.sleep(for: .milliseconds(60))
        }
        message.data.mer = DemoScenes.menuMore
        change(message)
    }

    /// Kvällssidan och punkten, till skärmbilderna.
    func evening() {
        let message = add("allt", .kvall, "**Löv, is och en meny**", DemoScenes.evening(Clock.now))
        listener?.yield(ServerEvent(type: "message", message: message))
    }

    func handover() {
        // Tråden öppnas efteråt, så att allt redan ligger där.
        add("rom", .text, "Gör kort till resan. Vi bor på Hoa Sen, och jag tål inte jordnötter.", mine: true)
        var data = MessageData()
        data.kort = cards.map(\.id)
        add("rom", .kort, cards.map(\.title).joined(separator: ", "), data)
    }

    /// Duet skriver upp något i kassan.
    func noted() {
        let spend = Spend(id: "s0", belopp: 65_000, valuta: "VND", sek: 26.26, text: "Phở vid stationen", sort: "mat", at: Clock.now)
        spends.append(spend)
        listener?.yield(ServerEvent(type: "kassa", kassa: Loose(spends)))
        var data = MessageData()
        data.kassa = [spend.id]
        let rows = [add("rom", .text, "Betalade 65k för phở vid stationen", mine: true), add("rom", .kassa, spend.text, data, at: Clock.now + 1),
                    add("rom", .text, "Skrivet. Det är billigare än kaffet hemma.", at: Clock.now + 2)]
        for row in rows { listener?.yield(ServerEvent(type: "message", message: row)) }
    }

    /// Biljetten och flygningarna som Duet läste ur den.
    func ticketed(live: Bool) {
        var ticket = MessageData()
        ticket.files = [SentFile(name: "Biljett Hanoi.pdf", url: "/api/files/biljett-hanoi.pdf", size: 212_000, sort: "pdf", sidor: 1)]
        let sent = add("rom", .text, "Här är biljetten till Hanoi", ticket, mine: true)
        var data = MessageData()
        data.flyg = flights.map(\.id)
        let row = add("rom", .flyg, flights.map(\.name).joined(separator: ", "), data, at: Clock.now + 1)
        let said = add("rom", .text, "Sparat. Jag följer båda flygen, och på låsskärmen ser du hur långt det är kvar även utan nät.", at: Clock.now + 2)
        guard live else { return }
        for message in [sent, row, said] { listener?.yield(ServerEvent(type: "message", message: message)) }
    }

    func purse(_ change: PurseChange) async throws -> [Spend] {
        try await Task.sleep(for: .milliseconds(200))
        guard !down else { throw ServerError.unreachable }
        spends.removeAll { $0.id == change.id }
        if let spend = change.spend { spends.append(spend) }
        spends.sort { $0.at < $1.at }
        return spends
    }

    func remove(flight id: String) async throws {
        flights.removeAll { $0.id == id }
        listener?.yield(ServerEvent(type: "flyg", flyg: Loose(flights)))
    }

    func remove(card id: String) async throws {
        cards.removeAll { $0.id == id }
        listener?.yield(ServerEvent(type: "kort", kort: cards))
    }

    func short() {
        add("tal", .text, "När är kalaset?", mine: true)
        var data = MessageData()
        data.mer = "Festlokalen är bokad från klockan 16, så ni hinner duka. Talet tar en minut, håll det före tårtan. Farmors syster kommer med tåget 17:40."
        let message = add("tal", .text, "Kalaset är på torsdag klockan 18, och jag påminner dig dagen innan.", data)
        listener?.yield(ServerEvent(type: "message", message: message))
    }

    private func reply(_ id: String, _ text: String, _ data: MessageData = MessageData()) async throws {
        var message = add(id, .text, "", data, streaming: true)
        listener?.yield(ServerEvent(type: "message", message: message))
        for part in Self.parts(text, 14) {
            message.text += part
            if let index = messages[id]?.firstIndex(where: { $0.id == message.id }) { messages[id]?[index] = message }
            listener?.yield(ServerEvent(type: "delta", id: message.id, threadId: id, text: part))
            try await Task.sleep(for: .milliseconds(38))
        }
        message.streaming = false
        change(message)
        summarize(id)
        try await Task.sleep(for: .milliseconds(240))
    }

    /// Ett kort svar där allt kommer på en gång, som när det går fort på riktigt.
    private func burst(_ id: String, _ parts: [String]) {
        var message = add(id, .text, "", streaming: true)
        listener?.yield(ServerEvent(type: "message", message: message))
        for part in parts {
            message.text += part
            listener?.yield(ServerEvent(type: "delta", id: message.id, threadId: id, text: part))
        }
        message.streaming = false
        change(message)
    }

    private func write(_ thread: String, _ name: String, _ title: String, _ icon: String, _ text: String) async throws {
        let id = thread + "." + name
        var doc = Doc(id: id, threadId: thread, title: title, icon: icon, text: "", updatedAt: Clock.now, editing: true, version: 1)
        docs[id] = doc
        listener?.yield(ServerEvent(type: "doc", doc: doc))
        var data = MessageData()
        data.docId = id
        let card = add(thread, .doc, title, data)
        listener?.yield(ServerEvent(type: "message", message: card))
        for part in Self.parts(text, 11) {
            doc.text += part
            docs[id] = doc
            listener?.yield(ServerEvent(type: "docdelta", id: id, threadId: thread, text: part))
            try await Task.sleep(for: .milliseconds(30))
        }
        close(doc)
    }

    private func edit(_ id: String, _ changes: [(String, String)]) async throws {
        guard var doc = docs[id] else { return }
        doc.editing = true
        docs[id] = doc
        listener?.yield(ServerEvent(type: "doc", doc: doc))
        for (old, new) in changes {
            try await Task.sleep(for: .milliseconds(750))
            if let range = doc.text.range(of: old) { doc.text.replaceSubrange(range, with: new) }
            doc.version += 1
            docs[id] = doc
            listener?.yield(ServerEvent(type: "doc", doc: doc))
        }
        try await Task.sleep(for: .milliseconds(400))
        close(doc)
    }

    private func close(_ doc: Doc) {
        var done = doc
        done.editing = false
        done.updatedAt = Clock.now
        done.version += 1
        docs[doc.id] = done
        listener?.yield(ServerEvent(type: "doc", doc: done))
    }

    private static func parts(_ text: String, _ size: Int) -> [String] {
        var out: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            out.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return out
    }

    private func answer(_ id: String, _ text: String, doc: String?) {
        let words = text.lowercased()
        run(id) { [self] in
            if id == "rom", words.contains("lugn") || words.contains("tivoli") || words.contains("billig") || doc != nil {
                status(id, "Ändrar i planen")
                if words.contains("tivoli") {
                    try await edit("rom.plan", [("## Kostnad per dag", DemoText.tivoli)])
                    try await reply(id, "Tivoli är inlagt på lördagen. Tåget går 09:10, så du hinner fram innan det blir fullt.")
                } else if words.contains("billig") {
                    try await edit("rom.plan", [("Middag i Monti", "Pizza hos Ai Marmi | Rejäl, snabb och 110 kr"), ("Lör | 3 800 kr", "Lör | 2 400 kr"),
                                                ("11 400 kr | 1 200 kr under budget", "10 000 kr | 2 600 kr under budget")])
                    try await reply(id, "Klart, du är nere på **10 000 kr**.")
                } else {
                    try await edit("rom.plan", [("08:30 | Vatikanmuseerna", "10:00 | Vatikanmuseerna"), ("## Kostnad per dag", DemoText.calm)])
                    try await reply(id, "Då får lördagen vara ledig: lång frukost och en promenad i Villa Borghese.")
                }
            } else if words == "yo" {
                burst(id, ["Yo! Hur är läget, har ", "du något på gång ikväll?"])
            } else if words.contains("jul") || words.contains("meny") {
                try await reply(id, "Gärna! Sex personer på torsdag. Jag utgår från klassikerna och hoppar över skaldjuren.")
                status(id, "Skriver menyn")
                try await write(id, "jul", "Julmat för sex", "lista", DemoText.christmas)
                var data = MessageData()
                data.options = ["Nej, alla äter", "Ja, en", "Ja, flera"]
                let ask = add(id, .choice, "Är det någon som inte äter kött?", data)
                listener?.yield(ServerEvent(type: "message", message: ask))
            } else {
                try await reply(id, "Det här är påhittat innehåll, så jag kan inte svara på riktigt här. Koppla telefonen till din server så gör jag det.")
            }
        }
    }

    // MARK: Backend

    func state() async throws -> Snapshot {
        Snapshot(threads: Array(threads.values), memory: memory, settings: settings, usage: Usage(fiveHour: 0.34, week: 0.52),
                 datorer: machine.map { [$0] }, rutiner: routines, claude: claude,
                 fickan: fickan, fickdokument: fickan.compactMap { docs[$0] }, figur: DemoScenes.wear, kort: cards, kurser: DemoScenes.rates, fornyelse: lease, flyg: Loose(flights), kassa: Loose(spends))
    }

    func open(_ thread: String, before: Double?) async throws -> ThreadPage {
        guard let found = threads[thread] else { throw ServerError.refused(404, "Tråden finns inte.") }
        return ThreadPage(thread: found, messages: messages[thread] ?? [], docs: docs.values.filter { $0.threadId == thread }, more: false)
    }

    func open(_ thread: String, around message: String) async throws -> ThreadPage { try await open(thread, before: nil) }

    func create(title: String?, prompt: String?) async throws -> ChatThread {
        count += 1
        let id = "t\(count)"
        thread(id, title ?? "Ny tråd", at: Clock.now)
        if let prompt {
            add(id, .text, prompt, mine: true)
            summarize(id)
            answer(id, prompt, doc: nil)
        }
        return threads[id]!
    }

    func patch(_ thread: String, _ body: [String: Any]) async throws {
        if let title = body["title"] as? String { threads[thread]?.title = title }
        if body["read"] != nil { threads[thread]?.unread = 0 }
        if body.keys.contains("effort") { threads[thread]?.effort = body["effort"] as? String }
        summarize(thread)
    }

    func remove(_ thread: String) async throws {
        running.removeValue(forKey: thread)?.cancel()
        threads[thread] = nil
        messages[thread] = nil
        listener?.yield(ServerEvent(type: "thread-gone", id: thread))
    }

    func stop(_ thread: String) async throws {
        running[thread]?.cancel()
        finish(thread)
    }

    func send(_ thread: String, _ body: [String: Any]) async throws -> Message {
        if down { throw ServerError.unreachable }
        let text = body["text"] as? String ?? ""
        var data = MessageData()
        data.images = (body["images"] as? [String])?.map { image in
            count += 1
            let path = "/api/files/visad\(count).jpeg"
            sentPictures[path] = image.firstIndex(of: ",").flatMap { Data(base64Encoded: String(image[image.index(after: $0)...])) }
            return path
        }
        data.kamera = body["kamera"] as? Bool
        data.telefon = body["telefon"] as? String
        data.stryk = body["stryk"] as? String
        data.files = (body["files"] as? [[String: Any]])?.map {
            let name = $0["name"] as? String ?? "Fil"
            return SentFile(name: name, url: "/api/files/demo.pdf", size: (($0["data"] as? String)?.count ?? 0) * 3 / 4, sort: SentFile.sort(of: name))
        }
        data.replyTo = body["replyTo"] as? String
        let message = add(thread, .text, text, data, mine: true, client: body["clientId"] as? String)
        if threads[thread]?.title == "Ny tråd" { threads[thread]?.title = String(text.prefix(32)) }
        threads[thread]?.updatedAt = message.at
        listener?.yield(ServerEvent(type: "message", message: message))
        if let wrong = data.stryk {
            if var old = messages[thread]?.first(where: { $0.id == data.replyTo }) {
                old.data.struket = (old.data.struket ?? []) + [.init(text: wrong, ratt: text)]
                change(old)
            }
            run(thread) { [self] in
                try await reply(thread, text.isEmpty ? "Struket. Då räknar jag inte med det." : "Då är det \(text). Jag har flyttat påminnelsen också.")
            }
            return message
        }
        if body["kamera"] as? Bool == true, DemoScenes.points {
            let bild = data.images?.first ?? messages[thread]?.first { $0.id == data.replyTo }?.data.images?.first
            run(thread) { [self] in
                if text.isEmpty { try await menu(thread, bild) } else {
                    try await reply(thread, "Soppan med kyckling och det grillade fläsket är milda. Jag har skrivit att det inte ska vara starkt.", DemoScenes.mild(bild))
                }
            }
            return message
        }
        if body["kamera"] as? Bool == true {
            run(thread) { [self] in
                try await reply(thread, "**Ett blad i närbild.** Det vita nätet är bladets vattenledningar. Går en gren av, hittar vattnet en annan väg, precis som i ett vägnät. Färgen är påhittad, blad är nästan aldrig så här blå.")
            }
            return message
        }
        answer(thread, body["uppdrag"] as? String ?? text, doc: body["docId"] as? String)
        return message
    }

    func act(_ id: String, _ body: [String: Any]) async throws -> (message: Message, thread: ChatThread?) {
        guard var message = messages.values.joined().first(where: { $0.id == id }) else { throw ServerError.refused(404, "Meddelandet finns inte.") }
        if let text = body["text"] as? String { message.text = text }
        if body.keys.contains("reaction") { message.reaction = body["reaction"] as? String }
        if let state = body["state"] as? String {
            message.state = state
            let thread = message.threadId
            switch message.sort {
            case .suggest where state == "started": _ = try await send(thread, ["text": "Ja, fixa det", "uppdrag": message.data.prompt ?? message.text])
            case .choice: _ = try await send(thread, ["text": state])
            case .rutin: try await remove(routine: message.data.routineId ?? "")
            case .approve: decided(thread, yes: state == "yes")
            default: break
            }
        }
        change(message)
        summarize(message.threadId)
        return (message, nil)
    }

    private func decided(_ thread: String, yes: Bool) {
        run(thread) { [self] in
            if yes {
                page.done = true
                draw()
                machine?.step = "Läser bekräftelsen"
                tell()
                try await Task.sleep(for: .seconds(1))
                try await reply(thread, "Bordet är bokat: **fredag 19:00**, fyra personer.")
            } else {
                try await reply(thread, "Okej, jag bokade inget.")
            }
            machine?.state = .done
            machine?.step = nil
            tell()
            if var card = messages[thread]?.last(where: { $0.sort == .dator }) {
                card.state = "done"
                change(card)
            }
        }
    }

    func save(doc: String, text: String, version: Int) async throws -> Doc? {
        docs[doc]?.text = text
        docs[doc]?.version = version + 1
        return docs[doc]
    }
    func pocket(_ docs: [String]) async throws { fickan = docs }
    func forget(_ id: String) async throws { memory.removeAll { $0.id == id } }
    func change(_ body: [String: Any]) async throws {
        if let name = body["name"] as? String { settings.name = name }
        if let effort = body["effort"] as? String { settings.effort = effort }
        if let night = body["night"] as? [String: Any], let on = night["on"] as? Bool { settings.night = .init(on: on) }
        if let brief = body["brief"] as? [String: Any], let on = brief["on"] as? Bool, let time = brief["time"] as? String {
            settings.brief = Settings.Brief(on: on, time: time)
        }
    }
    func change(routine id: String, _ body: [String: Any]) async throws {
        guard let index = routines.firstIndex(where: { $0.id == id }) else { throw ServerError.refused(404, "Rutinen finns inte längre.") }
        if let on = body["on"] as? Bool { routines[index].on = on }
        if let time = body["time"] as? String { routines[index].time = time }
        if let days = body["days"] as? [Int] { routines[index].days = days }
        if let date = body["date"] as? String { routines[index].date = date }
        listener?.yield(ServerEvent(type: "rutiner", rutiner: routines))
    }
    func remove(routine id: String) async throws {
        routines.removeAll { $0.id == id }
        listener?.yield(ServerEvent(type: "rutiner", rutiner: routines))
    }
    func search(_ words: String) async throws -> [SearchHit] {
        let wanted = words.lowercased()
        var hits: [SearchHit] = []
        for message in messages.values.joined() where message.text.lowercased().contains(wanted) {
            hits.append(SearchHit(id: message.id, threadId: message.threadId, thread: threads[message.threadId]?.title ?? "", messageId: message.id,
                                  at: message.at, text: DocText.plain(message.text, limit: 130), kind: message.mine ? "jag" : "svar"))
        }
        for doc in docs.values where (doc.title + doc.text).lowercased().contains(wanted) {
            hits.append(SearchHit(id: doc.id, threadId: doc.threadId, thread: threads[doc.threadId]?.title ?? "", docId: doc.id,
                                  at: doc.updatedAt, text: doc.title, kind: "dokument"))
        }
        return hits.sorted { $0.at > $1.at }
    }
    func forgetLogins() async throws {}
    func barkGuide() async throws -> URL? { nil }
    func calendar(_ events: [[String: Any]]?) async throws {}
    func claudeMemory(_ name: String?, _ data: Data?) async throws -> ClaudeMemory? {
        claude = name.map { ClaudeMemory(at: Clock.now, files: [$0]) }
        return claude
    }
    func file(_ path: String) async throws -> Data {
        if let own = sentPictures[path] ?? DemoScenes.picture(path) { return own }
        return path.hasSuffix(".pdf") ? DemoPage.ticket() : page.jpeg()
    }

    // MARK: Webbläsaren

    private func tell() { if let machine { listener?.yield(ServerEvent(type: "dator", dator: machine)) } }
    private func draw() {
        let data = page.jpeg()
        for viewer in viewers.values { viewer.yield(data) }
    }

    func machine(_ thread: String, _ action: String) async throws -> Machine {
        guard var now = machine, now.threadId == thread else { throw ServerError.refused(404, "Webbläsaren är stängd.") }
        switch action {
        case "take": now.state = .yours
        case "return": now.state = .working
        default: now.state = nil
        }
        machine = now.state == nil ? nil : now
        listener?.yield(ServerEvent(type: "dator", dator: now))
        return now
    }

    func input(_ thread: String, _ body: [String: Any]) async throws -> Server.InputReply {
        switch body["type"] as? String {
        case "tap":
            page.touch = CGPoint(x: body["x"] as? Double ?? 0, y: body["y"] as? Double ?? 0)
            page.focused = (body["y"] as? Double ?? 0) > 0.55
        case "text": page.name += body["text"] as? String ?? ""
        case "key" where body["key"] as? String == "Backspace": page.name = String(page.name.dropLast())
        case "scroll": page.scroll = min(240, max(0, page.scroll + (body["dy"] as? Double ?? 0)))
        default: break
        }
        draw()
        return Server.InputReply(typing: page.focused, secret: false)
    }

    func picture(_ thread: String) async throws -> Data { page.jpeg() }

    func rightNow() async throws -> RightNow { .demo }
    func home() async throws -> HomeState { house }
    func home(do command: String) async throws -> HomeState {
        try await Task.sleep(for: .milliseconds(command == "tv-pa" ? 1900 : 700))
        switch command {
        case "tv-pa": house.tv.vaken = true
        case "till-tv": house.visar = .tv
        default: house.visar = .dator
        }
        return house
    }
    func homePicture() async throws -> Data { DemoPage.desktop() }
    func watched() async throws -> [Watched] { notes }
    func account(_ body: [String: Any]?) async throws -> ClaudeAccount {
        if let body, body["kod"] == nil { return ClaudeAccount(url: "https://exempel.example/") }
        return ClaudeAccount(inloggad: true, till: Clock.now + (body == nil ? 5 : 30) * 24 * 3_600_000)
    }
    func forget(watched id: String) async throws { notes.removeAll { $0.id == id } }
    func renewal(_ ask: Renewal.Ask) async throws -> Renewal.Reply {
        switch ask {
        case .look: break
        case .signOut: lease.inloggad = false
        case .signIn: return .step(.init(steg: "kod", sort: "enhet", nummer: [.init(id: 1, slut: "00")]))
        case .code:
            lease.inloggad = true
            return .done
        case .sms: return .step(.init(steg: "kod", sort: "sms"))
        case .renew:
            lease.arbetar = true
            Task {
                for step in ["telefonen", "apple", "signerar", "skickar"] {
                    lease.steg = step
                    listener?.yield(ServerEvent(type: "fornyelse", fornyelse: lease))
                    try? await Task.sleep(for: .milliseconds(900))
                }
                lease.arbetar = false
                lease.steg = nil
                lease.till = Clock.now + 7 * 86_400_000
                listener?.yield(ServerEvent(type: "fornyelse", fornyelse: lease))
            }
        }
        return .state(lease)
    }

    /// Nätet försvinner mitt i samtalet, och kommer tillbaka.
    func lose() {
        down = true
        listener?.finish(throwing: ServerError.unreachable)
        listener = nil
    }
    func find() { down = false }
    func translate(_ talk: String, to language: String, _ text: String) async throws -> String {
        try await Task.sleep(for: .milliseconds(1100))
        if language == "sv" { return "Två iskaffe med mjölk blir 50 000 dong." }
        if text.hasPrefix("Vad kostar det") { return "Cái này bao nhiêu tiền ạ?" }
        if text.hasPrefix("Hej, vad kostar") { return "Chào bạn, 2 ly cà phê sữa đá bao nhiêu tiền ạ?" }
        return "Chào bạn! Bạn nhấn nút bên phía bạn rồi nói nhé, điện thoại sẽ dịch giúp chúng ta."
    }

    func frames(_ thread: String) async -> AsyncThrowingStream<Data, Error> {
        let id = UUID()
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingNewest(2))
        viewers[id] = continuation
        continuation.onTermination = { _ in Task { @MainActor [weak self] in self?.viewers[id] = nil } }
        continuation.yield(page.jpeg())
        return stream
    }

    func events() async throws -> AsyncThrowingStream<ServerEvent, Error> {
        if down { throw ServerError.unreachable }
        let (stream, continuation) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        listener = continuation
        continuation.yield(ServerEvent(type: "hello"))
        return stream
    }
}

/// En påhittad bokningssida, ritad i telefonen.
struct DemoPage {
    var scroll = 0.0
    var name = "Kim"
    var focused = false
    var touch: CGPoint?
    var done = false

    /// En påhittad flygbiljett på två sidor.
    @MainActor static func ticket() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for (city, time) in [("Arlanda till Rom", "07:05"), ("Rom till Arlanda", "19:40")] {
                context.beginPage()
                let page = DemoPage()
                page.write("Flygbiljett", 50, 60, 26, .semibold)
                page.write(city, 50, 120, 44, .bold)
                page.write(time, 50, 190, 76, .semibold)
                page.write("Kim Exempel, plats 12A", 50, 300, 24, .regular)
            }
        }
    }

    /// En påhittad datorskärm.
    @MainActor static func desktop() -> Data {
        let size = CGSize(width: 960, height: 540)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            let colors = [UIColor(red: 0.1, green: 0.2, blue: 0.45, alpha: 1).cgColor, UIColor(red: 0.9, green: 0.5, blue: 0.42, alpha: 1).cgColor]
            if let sky = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 300, y: 540), options: [])
            }
            let page = DemoPage()
            page.box(CGRect(x: 90, y: 60, width: 500, height: 390), .white)
            page.box(CGRect(x: 90, y: 60, width: 500, height: 44), UIColor(white: 0.9, alpha: 1))
            page.write("Resan till Rom", 120, 130, 40, .bold)
            for i in 0..<6 { page.box(CGRect(x: 120, y: 200 + CGFloat(i) * 38, width: i % 3 == 2 ? 260 : 430, height: 16), UIColor(white: 0.84, alpha: 1)) }
            page.box(CGRect(x: 540, y: 190, width: 340, height: 270), UIColor(red: 0.13, green: 0.32, blue: 0.24, alpha: 1))
            page.write("18:40", 600, 270, 76, .semibold, .white)
            page.box(CGRect(x: 300, y: 488, width: 360, height: 40), UIColor(white: 1, alpha: 0.65))
        }
    }

    @MainActor func jpeg() -> Data {
        let size = CGSize(width: 390, height: 720)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor(red: 0.99, green: 0.98, blue: 0.95, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.translateBy(x: 0, y: -scroll)
            draw()
        }
    }

    private func write(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: UIFont.Weight = .regular, _ color: UIColor = .black) {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
    }

    private func box(_ frame: CGRect, _ fill: UIColor, _ edge: UIColor? = nil) {
        let path = UIBezierPath(roundedRect: frame, cornerRadius: 10)
        fill.setFill()
        path.fill()
        if let edge {
            edge.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    private func draw() {
        let green = UIColor(red: 0.13, green: 0.32, blue: 0.24, alpha: 1)
        let grey = UIColor(white: 0.45, alpha: 1)
        let edge = UIColor(white: 0.82, alpha: 1)
        box(CGRect(x: -10, y: -10, width: 410, height: 92), green)
        write("Trattoria Exempel", 24, 38, 22, .semibold, .white)
        if done {
            write("Tack, vi ses på fredag!", 24, 128, 26, .bold)
            write("Fredag 19:00, fyra personer", 24, 172, 17, .regular, grey)
            write("Bekräftelse nummer 1234", 24, 200, 17, .regular, grey)
            return
        }
        write("Boka bord", 24, 112, 30, .bold)
        write("Dag", 24, 168, 14, .medium, grey)
        for (i, day) in ["Ons", "Tor", "Fre", "Lör"].enumerated() {
            let picked = i == 2
            box(CGRect(x: 24 + CGFloat(i) * 87, y: 190, width: 78, height: 44), picked ? green : .white, picked ? green : edge)
            write(day, 48 + CGFloat(i) * 87, 202, 16, .medium, picked ? .white : .black)
        }
        write("Tid", 24, 256, 14, .medium, grey)
        for (i, time) in ["18:00", "19:00", "21:00"].enumerated() {
            let picked = i == 1
            box(CGRect(x: 24 + CGFloat(i) * 116, y: 278, width: 106, height: 44), picked ? green : .white, picked ? green : edge)
            write(time, 56 + CGFloat(i) * 116, 290, 16, .medium, picked ? .white : .black)
        }
        write("Antal", 24, 344, 14, .medium, grey)
        box(CGRect(x: 24, y: 366, width: 342, height: 48), .white, edge)
        write("4 personer", 40, 380, 17)
        write("Namn", 24, 436, 14, .medium, grey)
        box(CGRect(x: 24, y: 458, width: 342, height: 48), .white, focused ? green : edge)
        write(name + (focused ? "|" : ""), 40, 472, 17)
        box(CGRect(x: 24, y: 540, width: 342, height: 54), green)
        write("Boka bord", 152, 556, 18, .semibold, .white)
        write("Du kan avboka fram till klockan 15 samma dag.", 24, 614, 13, .regular, grey)
    }
}

enum DemoText {
    static let rome = """
    Fyra lugna dagar med Trastevere som bas. Två fasta tider, resten går att flytta.

    :::siffror
    Totalt | 11 400 kr | 1 200 kr under budget
    Nätter | 3 | Hotell nära Ponte Sisto
    :::

    ## Torsdag
    :::tid
    11:20 | Landar på Fiumicino | Tåget till Trastevere tar 27 minuter
    14:00 | Lunch hos Da Enzo | Kom före två, de tar inte bokningar
    17:30 | Gianicolo | Bästa utsikten när solen går ner
    :::

    ## Fredag
    :::tid
    08:30 | Vatikanmuseerna | Boka den tidiga tiden, 340 kr
    13:00 | Marknaden i Testaccio | Supplì och pasta på stående fot
    20:00 | Middag i Monti
    :::

    ## Kostnad per dag
    :::staplar
    Tors | 2 100 kr
    Fre | 3 400 kr
    Lör | 3 800 kr
    Sön | 2 100 kr
    :::

    ## Innan du åker
    - [x] Hitta flyg
    - [ ] Boka Vatikanmuseerna
    - [ ] Säg till hotellet att du kommer tidigt
    """
    static let tivoli = """
    ## Lördag
    :::tid
    09:10 | Tåg till Tivoli | 50 minuter från Tiburtina
    10:30 | Villa d’Este | Fontänerna är igång även på vintern
    :::

    ## Kostnad per dag
    """
    static let calm = """
    ## Lördag
    :::tid
    10:30 | Lång frukost i Trastevere
    13:00 | Villa Borghese | Bara promenad, inget att boka
    :::

    ## Kostnad per dag
    """
    static let speech = """
    Kära farmor,

    Det första jag minns av ditt kök är ljudet. Radion på låg volym, kaffet som puttrade och du som nynnade utan att märka det.

    Du lärde mig att **man alltid har tid för en kopp till**. Det har jag burit med mig sedan dess.

    Grattis på åttioårsdagen. Vi skålar för dig.
    """
    static let christmas = """
    En julbordsmeny som går att förbereda på onsdagen.

    :::siffror
    Kostnad | 1 480 kr | 247 kr per person
    Tid i köket | 3,5 h | varav 2 på onsdagen
    :::

    ## Handla
    - [ ] Julskinka, 3 kg
    - [ ] Prinskorv, 1 kg
    - [ ] Köttfärs, 800 g
    - [ ] Rödkål och brunkål

    ## Onsdag
    :::tid
    15:00 | Koka skinkan | Klar vid 72 grader
    17:00 | Rulla köttbullar
    :::
    """
}
