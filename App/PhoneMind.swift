import Foundation
import FoundationModels

/// Duet utan nät. Språkmodellen i telefonen är liten, så den svarar ur det som redan ligger här i stället för att gissa.
/// Det riktiga svaret kommer när nätet är tillbaka.
enum PhoneMind {
    enum Status: Equatable { case ready, off, loading, missing }

    static var status: Status {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available: return model.supportsLocale(Locale(identifier: "sv_SE")) ? .ready : .missing
        case .unavailable(.appleIntelligenceNotEnabled): return .off
        case .unavailable(.modelNotReady): return .loading
        default: return .missing
        }
    }

    /// Ett "tack" kan vänta på nätet.
    static func worth(_ text: String) -> Bool { text.contains("?") || Recall.terms(text).count > 1 || Stock.urgent(text) }

    /// `write` får hela svaret så långt det har kommit. Nil när telefonen inte har något vettigt att säga.
    @MainActor
    static func answer(_ question: String, _ stock: Stock, write: @escaping @MainActor (String) -> Void) async -> String? {
        // En inklistrad roman behöver inte jämföras ord för ord med allt som är sparat.
        let question = String(question.prefix(600))
        if let numbers = stock.alarm(for: question) {
            write(numbers)
            return numbers
        }
        var stock = stock
        let notes = await Task.detached(priority: .userInitiated) { [stock] in stock.notes(for: question) }.value
        guard !Task.isCancelled else { return nil }
        guard status == .ready else { return Recall.quote(notes) }
        for room in [4_600, 1_900] {
            do {
                if let text = try await ask(question, stock, Recall.fit(notes, room), write) { return text }
            } catch {
                // Oftast fick inte allt plats. Då räcker det viktigaste.
            }
            if Task.isCancelled { return nil }
            stock.talk = []
        }
        return Recall.quote(notes)
    }

    @MainActor
    private static func ask(_ question: String, _ stock: Stock, _ notes: [Recall.Note], _ write: @MainActor (String) -> Void) async throws -> String? {
        // Anteckningarna är personens egna. Med den vanliga spärren stoppas även helt vanliga frågor.
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        let session = LanguageModelSession(model: model, instructions: rules(stock.name))
        let options = GenerationOptions(temperature: 0.4, maximumResponseTokens: 260)
        var text = ""
        for try await part in session.streamResponse(to: prompt(question, stock, notes), options: options) {
            try Task.checkCancellation()
            text = clean(part.content)
            if !text.isEmpty { write(text) }
        }
        return text.isEmpty ? nil : text
    }

    /// Den första raden är Apples egen formel för vilket språk svaret ska ha.
    private static func rules(_ name: String) -> String {
        """
        The person's locale is sv_SE. You MUST respond in Swedish.
        Du är Duet, en kunnig vän som bor i telefonen. \(name.isEmpty ? "" : "Den du pratar med heter \(name). ")Nätet är borta, så du har bara anteckningarna i frågan att gå på.
        Svara med en eller två korta meningar, rakt på sak, utan hälsning och utan rubriker.
        Skriv adresser, tider, siffror och namn exakt som de står i anteckningarna.
        Står svaret inte där säger du att du inte har det i telefonen och att du kollar när nätet är tillbaka.
        Är det en allmän fråga som du säkert kan svarar du ändå. Börja då med "Jag tror".
        Du kan inte söka, boka, skicka, spara eller påminna nu. Ber någon om det säger du att du gör det när nätet är tillbaka.
        Gäller det sjukdom, allergi eller fara ber du personen fråga någon på plats eller ringa nödnumret.
        """
    }

    private static func prompt(_ question: String, _ stock: Stock, _ notes: [Recall.Note]) -> String {
        var parts = ["Nu är det \(Clock.long(stock.now)) kl. \(Clock.time(stock.now))\(home(stock.now))."]
        parts.append(notes.isEmpty ? "Anteckningar: inga som hör till frågan." : "Anteckningar:\n" + notes.map { "- " + $0.text }.joined(separator: "\n"))
        if !stock.talk.isEmpty { parts.append("Samtalet nyss:\n" + stock.talk.joined(separator: "\n")) }
        parts.append("Fråga: " + question)
        return parts.joined(separator: "\n\n")
    }

    /// På resa är det bra att veta vad klockan är hemma.
    static func home(_ now: Double, here: TimeZone = .current) -> String {
        guard let sweden = TimeZone(identifier: "Europe/Stockholm"), sweden.secondsFromGMT(for: Clock.date(now)) != here.secondsFromGMT(for: Clock.date(now)) else { return "" }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = sweden
        format.dateFormat = "HH:mm"
        return " här, och kl. \(format.string(from: Clock.date(now))) i Sverige"
    }

    static func clean(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for lead in ["Duet:", "Svar:"] where text.hasPrefix(lead) {
            text = String(text.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(text.prefix(700))
    }
}

/// Allt som telefonen vet utan nät.
struct Stock: Sendable {
    var name = ""
    var docs: [Doc] = []
    var messages: [Message] = []
    var memory: [Memory] = []
    var cards: [HandCard] = []
    var flights: [Flight] = []
    var spends: [Spend] = []
    var routines: [Routine] = []
    var slots: [CalendarLink.Slot] = []
    var rates: Rates?
    /// Tidszonen och valutan där telefonen är.
    var here = TimeZone.current.identifier
    var local = QuickSum.currency(in: TimeZone.current.identifier)
    /// De senaste raderna i tråden, äldst först.
    var talk: [String] = []
    var now = Clock.now

    private static let soon: Set<String> = ["idag", "imorgon", "ikvall", "dag", "kvall", "morgon", "harnast", "nasta", "schema", "kalender", "kalendern", "planer"]

    /// Det som hör ihop med frågan, det bästa först.
    func notes(for question: String) -> [Recall.Note] {
        let found = Recall.pick(question, from: all(for: question), now: now)
        var first = sums(in: question).map { Recall.Note("Omräknat: " + $0, sure: true) }
        first += wording(in: question).map { Recall.Note($0, sure: true) }
        if !Self.soon.isDisjoint(with: Recall.terms(question)) {
            first += slots.filter { $0.end > now && $0.start < now + 48 * 3_600_000 }.prefix(6).map { Recall.Note(Self.line($0), sure: true) }
        }
        return first + found.filter { note in !first.contains { $0.text == note.text } }
    }

    // MARK: Länderna

    private static func named(_ question: String) -> [Land] {
        let words = Set(Recall.plain(question))
        return (Land.all + [Land.sweden]).filter { words.contains(Recall.plain($0.name).joined()) }
    }

    /// Nämner man ett land är det det som gäller. Annars där man är, och dit flygen går.
    private func lands(for question: String) -> [Land] {
        let named = Self.named(question)
        if !named.isEmpty { return named }
        let zones = [here] + flights.filter { $0.landar > now - 40 * 86_400_000 }.map(\.till.zon)
        return Land.all.filter { land in zones.contains { land.zones.contains($0) } }
    }

    /// Frågar man efter ett nödnummer?
    static func urgent(_ question: String) -> Bool {
        let words = Set(Recall.plain(question))
        if !words.isDisjoint(with: ["nodnummer", "nodnumret", "nodnumren", "nodsamtal", "larmnummer", "larmnumret", "ambulans", "ambulansen"]) { return true }
        return !words.isDisjoint(with: ["polis", "polisen", "brandkar", "brandkaren", "112"])
            && !words.isDisjoint(with: ["ring", "ringa", "ringer", "nummer", "numret", "telefon", "telefonnummer", "tag", "galler", "funkar", "fungerar"])
    }

    /// Nödnumren kommer rakt från listan. Språkmodellen i telefonen är för liten för att få välja land eller skriva siffrorna.
    func alarm(for question: String) -> String? {
        guard Self.urgent(question) else { return nil }
        var right = Self.named(question)
        if right.isEmpty, let near = (Land.all + [Land.sweden]).first(where: { $0.zones.contains(here) }) {
            // Är det oklart var man är får båda länderna stå där med namn, det man flög till först.
            let last = flights.filter { $0.landar <= now && $0.landar > now - 40 * 86_400_000 }.max { $0.landar < $1.landar }
            right = [last.flatMap { Land.of($0.till.zon) }, near].compactMap { $0 }
            if right.first?.name == right.last?.name { right = [near] }
        }
        // Så ringer alla iPhone nödnumret i landet man är i, utan att man behöver kunna det.
        let press = "hålla in sidoknappen och en volymknapp och dra i reglaget för nödsamtal, så ringer telefonen rätt nummer där du är."
        guard !right.isEmpty else { return "Jag har inte numret för landet du är i, men du kan " + press + " I hela EU är det 112." }
        return right.map(\.alarm).joined(separator: " ") + " Du kan också " + press
    }

    /// "Hur säger man tack?" Orden är så vanliga att sökningen annars hoppar över dem.
    private func wording(in question: String) -> [String] {
        let words = Set(Recall.plain(question))
        guard !words.isDisjoint(with: ["sager", "saga", "heter", "oversatt"]) else { return [] }
        return lands(for: question).flatMap { land in
            land.phrases.filter { words.isSuperset(of: Recall.plain($0.mean)) }.map { land.words($0) }
        }
    }

    /// Belopp i frågan räknas om på riktigt. Språkmodellen är dålig på siffror.
    func sums(in question: String) -> [String] {
        let words = question.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:()")) }
        var out: [String] = []
        var start = 0
        while start < words.count, out.count < 3 {
            var used = 1
            // Det längsta som går att läsa som ett belopp: "1,2 miljoner dong" hellre än "1,2".
            for length in stride(from: min(4, words.count - start), through: 1, by: -1) {
                let part = words[start..<start + length].joined(separator: " ")
                guard let sum = QuickSum.read(part, rates: rates, local: local), sum.full.contains("≈") else { continue }
                out.append(sum.full)
                used = length
                break
            }
            start += used
        }
        return out
    }

    private func all(for question: String) -> [Recall.Note] {
        var list: [Recall.Note] = []
        for card in cards {
            let parts = [card.title, card.name, card.text.replacingOccurrences(of: "\n", with: ", "), card.phone.map { "Telefon " + $0 } ?? "", card.mean]
            list.append(.init("Kort: " + parts.filter { !$0.isEmpty }.joined(separator: ". "), weight: 1.5))
        }
        for flight in flights { list.append(.init(Self.line(flight), weight: 1.5)) }
        if !spends.isEmpty { list.append(.init(Self.line(Purse(spends)), weight: 1.4)) }
        list += lands(for: question).flatMap(\.notes)
        for slot in slots { list.append(.init(Self.line(slot), weight: 1.3)) }
        for doc in docs {
            for piece in Recall.pieces(doc.text) { list.append(.init(doc.title + ", " + piece, at: doc.updatedAt, weight: 1.15)) }
        }
        for item in memory { list.append(.init("Om " + (name.isEmpty ? "personen" : name) + ": " + item.text, weight: 1.1)) }
        for one in routines where one.on { list.append(.init((one.isTask ? "Rutin: " : "Påminnelse: ") + one.title + ", " + one.when, weight: 1.1)) }
        return list + said
    }

    /// Det som har sagts. Frågan står med vid svaret, annars vet man inte vad "07:05 från terminal 5" gäller.
    private var said: [Recall.Note] {
        var list: [Recall.Note] = []
        for thread in Dictionary(grouping: messages, by: \.threadId).values {
            var asked: Message?
            for message in thread.sorted(by: { $0.at < $1.at }) {
                var who = message.mine ? (name.isEmpty ? "Personen" : name) : "Duet"
                who += ", " + Clock.long(message.at)
                if message.mine { asked = message } else if let asked, !asked.text.isEmpty, message.at - asked.at < 20 * 60_000 {
                    who += ", på frågan \"" + DocText.plain(asked.text, limit: 90) + "\""
                }
                // En fråga jag själv har ställt liknar alltid frågan mest, men svaret står någon annanstans.
                let weight: Double = message.mine ? (message.text.contains("?") ? 0.35 : 0.9) : 1
                for piece in Recall.pieces(Recall.words(of: message)) { list.append(.init(who + ": " + piece, at: message.at, weight: weight)) }
            }
        }
        return list
    }

    /// Tiderna är alltid de som gäller på flygplatsen.
    static func line(_ flight: Flight) -> String {
        var parts = ["Flyg " + (flight.nr.isEmpty ? "" : flight.nr + " ") + "från \(flight.fran.ort) till \(flight.till.ort)",
                     "lyfter \(Flight.day(flight.lyfter, flight.fran)) kl. \(Flight.clock(flight.lyfter, flight.fran))",
                     "landar \(Flight.day(flight.landar, flight.till)) kl. \(Flight.clock(flight.landar, flight.till))"]
        if !flight.terminal.isEmpty { parts.append("terminal " + flight.terminal) }
        if !flight.gate.isEmpty { parts.append("gate " + flight.gate) }
        if !flight.plats.isEmpty { parts.append("plats " + flight.plats) }
        if !flight.text.isEmpty { parts.append(flight.text) }
        return parts.joined(separator: ", ")
    }

    /// Summorna är redan uträknade, för språkmodellen är dålig på siffror.
    static func line(_ purse: Purse) -> String {
        let days = purse.days.prefix(5).map { day in
            let bought = day.spends.prefix(6).map { $0.name + " " + $0.crowns }.joined(separator: ", ")
            return Clock.long(day.at) + ": " + Money.text(day.total) + " kr (" + bought + ")"
        }
        return "Reskassan, utgifter och pengar som är betalda: " + days.joined(separator: ". ") + ". Hela resan har kostat " + Money.text(purse.total) + " kr"
    }

    static func line(_ slot: CalendarLink.Slot) -> String {
        var when = Clock.long(slot.start)
        if slot.allDay { when += ", hela dagen" } else {
            when += " kl. " + Clock.time(slot.start) + " till "
            if Clock.long(slot.end) != Clock.long(slot.start) { when += Clock.long(slot.end) + " kl. " }
            when += Clock.time(slot.end)
        }
        return "Kalendern: " + [slot.title, when, slot.place.replacingOccurrences(of: "\n", with: ", ")].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Letar i det sparade efter det som hör ihop med en fråga.
enum Recall {
    struct Note: Sendable, Equatable {
        let text: String
        var at: Double
        var weight: Double
        /// Minst hälften av orden i frågan finns med.
        var sure: Bool

        init(_ text: String, at: Double = 0, weight: Double = 1, sure: Bool = false) {
            self.text = text
            self.at = at
            self.weight = weight
            self.sure = sure
        }
    }

    /// Ord som finns överallt. Skrivna utan prickar och ringar, och även så som man skriver när det går fort.
    private static let dull: Set<String> = Set("""
        och att det de som en ett pa ar av for med till den har inte om men jag ja sig fran vi sa kan man nar under efter eller nu sin dar vid mot \
        ska skulle kommer ut finns vara alla an da sedan sen over bara in blir upp aven vad va fa vill ha hur mer min mina mitt dig du din ditt dina \
        mig vilken vilket vilka vem var vart sag saga beratta hej duet tack snalla kolla heter ligger lite nagon nagot nat nej ok okej ju val typ asa \
        assa asso gora gor go hitta visa ge skriv komma ihag behover maste borde nog ens sant sadant hela gar tid tiden the is what where when
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Ord som betyder ungefär samma sak när man är ute och reser.
    private static let kin: [Set<String>] = [
        ["hotell", "hotellet", "boende", "boendet", "bor", "bo", "airbnb", "incheckning", "checka"],
        ["flyg", "flyget", "planet", "avgang", "avgar", "gate", "terminal", "boarding", "lyfter", "landar", "flygplats", "flygplatsen", "bagage"],
        ["reskassan", "kassan", "utgifter", "pengar", "spenderat", "betalat", "kostat", "gjort", "kopt"],
        ["taxi", "taxin", "transfer", "skjuts", "bussen", "taget"],
        ["adress", "adressen", "gata", "gatan", "hitta"],
        ["telefon", "telefonnummer", "nummer", "numret", "ringa", "ringer"],
        ["pris", "priset", "kostar", "kostade", "kostnad", "budget", "betala", "betalat"],
        ["lakare", "sjukhus", "apotek", "forsakring", "forsakringen", "larmcentral"],
        ["passet", "visum", "visumet"],
        ["nodnummer", "nodnumret", "larmnummer", "ambulans", "ambulansen", "polis", "polisen", "brand", "brandkaren", "112"],
        ["ambassad", "ambassaden", "konsulat", "konsulatet"],
        ["mat", "ata", "restaurang", "middag", "lunch", "frukost"],
    ]

    /// Orden som säger något, utan prickar och accenter, så att "Hàng Bông" hittas även som "hang bong".
    static func terms(_ text: String) -> [String] {
        var seen: Set<String> = []
        return plain(text).filter { word in
            guard word.count > 1 || word.first?.isNumber == true else { return false }
            return !dull.contains(word) && seen.insert(word).inserted
        }
    }

    fileprivate static func plain(_ text: String) -> [String] {
        let flat = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().replacingOccurrences(of: "đ", with: "d")
        return flat.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Frågar man när något är vill man ha ett klockslag.
    private static let timely: Set<String> = ["nar", "tid", "tiden", "klockan", "dags"]

    /// Hur lika två ord är: 1 är samma ord, 0 är inget gemensamt. "flyget" och "flyg" är nästan samma.
    static func likeness(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let one = Array(a.utf8), two = Array(b.utf8)
        let short = min(one.count, two.count), long = max(one.count, two.count)
        guard short >= 4 else { return 0 }
        var same = 0
        while same < short, one[same] == two[same] { same += 1 }
        if same == short { return long - short <= 4 ? 0.85 : 0.6 }
        if same >= 6 { return 0.7 }
        // "packa" och "packlista", "flyga" och "flygbiljett".
        if same >= 4, same >= short - 1 { return 0.5 }
        if same >= 4, same * 3 >= long * 2 { return 0.5 }
        // "hotelladress" och "adress".
        if short >= 5, a.hasSuffix(b) || b.hasSuffix(a) { return 0.6 }
        return 0
    }

    static func pick(_ question: String, from notes: [Note], now: Double, most: Int = 24) -> [Note] {
        let asked = terms(question)
        guard !asked.isEmpty, !notes.isEmpty else { return [] }
        let wantsTime = !timely.isDisjoint(with: plain(question))
        let family: [Set<String>] = asked.map { word in
            kin.filter { group in group.contains { likeness($0, word) >= 0.85 } }.reduce(into: Set<String>()) { $0.formUnion($1) }
        }
        let lines: [[String]] = notes.map { terms($0.text) }
        // Varje ord jämförs en gång, även om det står i tusen anteckningar.
        var likes: [String: [Double]] = [:]
        for word in Set(lines.joined()) {
            var row = [Double](repeating: 0, count: asked.count)
            for i in asked.indices {
                row[i] = likeness(asked[i], word)
                if row[i] < 0.55, family[i].contains(where: { likeness($0, word) >= 0.85 }) { row[i] = 0.55 }
            }
            if row.contains(where: { $0 > 0 }) { likes[word] = row }
        }
        let hits: [[Double]] = lines.map { words in
            var best = [Double](repeating: 0, count: asked.count)
            for word in words {
                guard let row = likes[word] else { continue }
                for i in best.indices where row[i] > best[i] { best[i] = row[i] }
            }
            return best
        }
        let rare: [Double] = asked.indices.map { i in
            var found = 0.0
            for row in hits where row[i] >= 0.5 { found += 1 }
            return log(1 + Double(notes.count) / (1 + found))
        }
        var scored: [(score: Double, note: Note)] = []
        for (note, row) in zip(notes, hits) {
            var score = 0.0
            var covered = 0.0
            for i in row.indices {
                score += row[i] * rare[i]
                if row[i] >= 0.5 { covered += 1 }
            }
            guard score > 0 else { continue }
            let share: Double = covered / Double(asked.count)
            let days: Double = note.at > 0 ? max(0, now - note.at) / 86_400_000 : 30
            score *= note.weight * (0.55 + 0.45 * share)
            score *= 1 + 0.2 * exp(-days / 10)
            if wantsTime, note.text.range(of: "[0-9]{1,2}[:.][0-9]{2}", options: .regularExpression) != nil { score *= 1.5 }
            var kept = note
            kept.sure = share >= 0.5
            scored.append((score, kept))
        }
        scored.sort { $0.score > $1.score }
        guard let top = scored.first?.score else { return [] }
        return scored.prefix(most).filter { $0.score >= top * 0.3 }.map(\.note)
    }

    /// Så många anteckningar som får plats, de bästa först.
    static func fit(_ notes: [Note], _ room: Int) -> [Note] {
        var left = room
        return notes.filter { note in
            guard note.text.count + 3 <= left else { return false }
            left -= note.text.count + 3
            return true
        }
    }

    /// Utan språkmodell visas det bästa stycket som det är.
    static func quote(_ notes: [Note]) -> String? {
        guard let best = notes.first, best.sure else { return nil }
        return "Det här har jag sparat:\n" + best.text
    }

    // MARK: Bitarna

    /// Ett dokument i bitar som är lagom stora för modellen. Rubriken följer med, annars vet man inte vad raden gäller.
    static func pieces(_ text: String, limit: Int = 360) -> [String] {
        var out: [String] = []
        var head = ""
        var part = ""
        func flush() {
            if !part.isEmpty { out.append(head.isEmpty ? part : head + ": " + part) }
            part = ""
        }
        for raw in text.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(":::") || trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") {
                flush()
                head = tidy(trimmed)
                continue
            }
            for line in cut(tidy(trimmed), limit) {
                if !part.isEmpty, part.count + line.count > limit { flush() }
                part += (part.isEmpty ? "" : "; ") + line
            }
        }
        flush()
        return out
    }

    private static func tidy(_ line: String) -> String {
        var line = line
        while line.hasPrefix("#") { line.removeFirst() }
        for (mark, word) in [("- [x] ", "klart: "), ("- [ ] ", "kvar: "), ("- ", ""), ("* ", "")] where line.hasPrefix(mark) {
            line = word + line.dropFirst(mark.count)
            break
        }
        return line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: " | ", with: ", ").trimmingCharacters(in: .whitespaces)
    }

    private static func cut(_ line: String, _ limit: Int) -> [String] {
        var out: [String] = []
        var rest = Substring(line)
        while rest.count > limit {
            let head = rest.prefix(limit)
            var end = head.range(of: ". ", options: .backwards)?.upperBound ?? head.lastIndex(of: " ") ?? head.endIndex
            if end <= rest.startIndex { end = head.endIndex }
            out.append(rest[..<end].trimmingCharacters(in: .whitespaces))
            rest = rest[end...]
        }
        let last = rest.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { out.append(last) }
        return out
    }

    /// Allt läsbart i en rad i samtalet, även det som står på kort och sidor.
    static func words(of message: Message) -> String {
        let data = message.data
        var parts = [message.text]
        if message.sort == .kalender { parts.append(CalendarLink.when(data)) }
        parts += [data.plats, data.lead, data.mer, data.why, data.detail].compactMap { $0 }
        parts += (data.points ?? []).map { $0.title + ": " + $0.text }
        parts += (data.struket ?? []).map { "Fel: " + $0.text + ($0.ratt.map { ". Rätt: " + $0 } ?? "") }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
