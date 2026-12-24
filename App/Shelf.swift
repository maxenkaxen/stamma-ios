import CryptoKit
import Foundation

/// En bild eller fil som väntar i telefonen. Innehållet ligger i en egen fil med namn efter innehållet,
/// så att samma bild aldrig sparas två gånger.
struct Blob: Codable, Equatable {
    let data: Data
    let name: String

    init(_ data: Data) {
        self.data = data
        name = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func == (a: Blob, b: Blob) -> Bool { a.name == b.name }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(name)
    }

    init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        self.name = name
        guard name.count == 32, name.allSatisfy(\.isHexDigit), let folder = decoder.userInfo[.blobs] as? URL,
              let bytes = try? Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe),
              Blob(bytes).name == name else {
            data = Data()
            return
        }
        data = bytes
    }
}

extension CodingUserInfoKey {
    static let blobs = CodingUserInfoKey(rawValue: "blobs")!
}

struct PickedFile: Codable, Equatable, Identifiable {
    var id: String { name + blob.name }
    let name: String
    let blob: Blob
}

/// Det man håller på att skriva i en tråd.
struct Draft: Codable, Equatable {
    var text = ""
    var photos: [Blob] = []
    var files: [PickedFile] = []
    var reply: Message? { didSet { if reply?.id != oldValue?.id { strike = nil } } }
    /// Från kameran. Då svarar Duet direkt med det viktigaste.
    var camera: Bool?
    /// Orden i `reply` som jag har dragit ett streck över.
    var strike: String?
    var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attached == 0 && strike == nil }
    var attached: Int { photos.count + files.count }
    /// Utan bilagor vars innehåll har försvunnit ur telefonen.
    var whole: Draft {
        var draft = self
        draft.photos.removeAll { $0.data.isEmpty }
        draft.files.removeAll { $0.blob.data.isEmpty }
        return draft
    }
}

/// Ett meddelande på väg till servern. Samma id varje gång, så att servern känner igen det om svaret tappades.
struct Outgoing: Codable, Equatable, Identifiable {
    let id: String
    let thread: String
    let at: Double
    var draft: Draft
    var doc: String?
    var tries = 0
    /// Servern sa nej. Då väntar det på en i stället för på nätet.
    var problem: String?
    var removed: Bool?
    /// Det telefonen själv svarade medan nätet var borta.
    var telefon: String?
    var shownIn: String { removed == true ? ChatThread.mainID : thread }

    /// Allt utom bilagorna.
    var about: [String: Any] {
        var body: [String: Any] = ["text": draft.text, "clientId": id]
        if let reply = draft.reply?.id { body["replyTo"] = reply }
        if let doc { body["docId"] = doc }
        if draft.camera == true { body["kamera"] = true }
        if let strike = draft.strike { body["stryk"] = strike }
        if let telefon { body["telefon"] = telefon }
        return body
    }

    var body: [String: Any] {
        var body = about
        if !draft.photos.isEmpty { body["images"] = draft.photos.map { "data:image/jpeg;base64," + $0.data.base64EncodedString() } }
        if !draft.files.isEmpty { body["files"] = draft.files.map { ["name": $0.name, "data": $0.blob.data.base64EncodedString()] } }
        return body
    }

    /// Så ser det ut i samtalet tills servern har svarat.
    var message: Message {
        var data = MessageData()
        data.replyTo = draft.reply?.id
        data.stryk = draft.strike
        data.telefon = telefon
        if !draft.photos.isEmpty { data.images = draft.photos.map(OwnPictures.path) }
        if !draft.files.isEmpty {
            data.files = draft.files.map { SentFile(name: $0.name, url: nil, size: $0.blob.data.count, sort: SentFile.sort(of: $0.name)) }
        }
        return Message(id: id, threadId: shownIn, role: "me", at: at, text: draft.text, data: data, clientId: id)
    }
}

/// Bilder på väg till servern. I meddelandet ligger bara namnet, så att samtalet går fort att jämföra och rita.
enum OwnPictures {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [String: Data] = [:]
    static let mark = "lokal:"

    static func path(_ blob: Blob) -> String {
        lock.withLock { kept[blob.name] = blob.data }
        return mark + blob.name
    }
    static func data(_ path: String) -> Data? {
        guard path.hasPrefix(mark) else { return nil }
        return lock.withLock { kept[String(path.dropFirst(mark.count))] }
    }
    static func forget(_ path: String) { lock.withLock { kept[String(path.dropFirst(mark.count))] = nil } }
    static func clear() { lock.withLock { kept = [:] } }
}

/// Hyllan i telefonen: det som gör att Duet öppnas direkt, även utan nät, och att inget man har skrivit försvinner.
final class Shelf: @unchecked Sendable {
    /// Det senaste från servern. Går alltid att hämta igen.
    struct Known: Codable, Equatable {
        var threads: [ChatThread] = []
        var messages: [String: [Message]] = [:]
        var older: Set<String> = []
        var docs: [Doc] = []
        var memory: [Memory] = []
        var settings = Settings()
        var routines: [Routine] = []
        var claude: ClaudeMemory?
        var pocket: [String] = []
        // Saknas i det som en äldre version av appen har sparat.
        var cards: [HandCard]?
        var rates: Rates?
        var flights: [Flight]?
        var papers: [SavedFile]?
        var spends: [Spend]?
        /// `updatedAt` för varje tråd när den hämtades.
        var fetched: [String: Double] = [:]
    }

    /// Det som bara finns här tills servern har fått det.
    struct Mine: Codable, Equatable {
        /// Vilken server det hör till.
        var home = ""
        var drafts: [String: Draft] = [:]
        var outbox: [Outgoing] = []
        var ticks: [Tick] = []
        var unpaid: [PurseChange] = []
        var empty: Bool { drafts.isEmpty && outbox.isEmpty && ticks.isEmpty && unpaid.isEmpty }
    }

    static let shared = Shelf(folder: URL.applicationSupportDirectory.appendingPathComponent("Duet", isDirectory: true))

    private let folder: URL
    private var blobs: URL { folder.appendingPathComponent("bilagor", isDirectory: true) }
    /// Skrivningarna går i tur och ordning, utanför gränssnittet.
    private let line = DispatchQueue(label: "se.stamma.hyllan", qos: .userInitiated)
    /// Samtalen är stora att skriva. Det jag själv skickar får inte vänta på dem.
    private let slow = DispatchQueue(label: "se.stamma.samtalen", qos: .utility)
    private var writable = true
    private var saved = true

    init(folder: URL) { self.folder = folder }

    func known() -> Known? { slow.sync { try? read("samtal.json") } }
    func mine() -> Mine? {
        line.sync {
            writable = true
            do { return try read("mitt.json") }
            catch CocoaError.fileReadNoSuchFile { return nil }
            catch is DecodingError {
                // Låt en okänd version och dess bilagor ligga kvar för räddning.
                do {
                    let files = FileManager.default
                    let archive = folder.appendingPathComponent("oläst-" + UUID().uuidString, isDirectory: true)
                    try files.createDirectory(at: archive, withIntermediateDirectories: false)
                    if files.fileExists(atPath: blobs.path) {
                        try files.moveItem(at: blobs, to: archive.appendingPathComponent("bilagor"))
                    }
                    try files.moveItem(at: folder.appendingPathComponent("mitt.json"), to: archive.appendingPathComponent("mitt.json"))
                } catch { writable = false }
                return nil
            } catch {
                writable = false
                return nil
            }
        }
    }

    func save(_ known: Known) {
        slow.async { [self] in write(known, "samtal.json") }
    }

    func save(_ mine: Mine, failed: (@Sendable () -> Void)? = nil) {
        line.async { [self] in
            saved = writable && commit(mine)
            if !saved { failed?() }
        }
    }

    private func commit(_ mine: Mine) -> Bool {
        let files = FileManager.default
        let wanted = (Array(mine.drafts.values) + mine.outbox.map(\.draft)).flatMap { $0.photos + $0.files.map(\.blob) }
        make(folder)
        if !wanted.isEmpty { make(blobs) }
        for blob in wanted where !blob.data.isEmpty {
            let file = blobs.appendingPathComponent(blob.name)
            if !files.fileExists(atPath: file.path) {
                do { try blob.data.write(to: file, options: Self.safe) } catch { return false }
            }
        }
        if mine.empty {
            do { try files.removeItem(at: folder.appendingPathComponent("mitt.json")) }
            catch CocoaError.fileNoSuchFile {} catch { return false }
        } else if !write(mine, "mitt.json") { return false }
        // Först när listan är sparad får det som ingen längre behöver försvinna.
        let keep = Set(wanted.map(\.name))
        for name in (try? files.contentsOfDirectory(atPath: blobs.path)) ?? [] where !keep.contains(name) {
            try? files.removeItem(at: blobs.appendingPathComponent(name))
        }
        return true
    }

    func written() async -> Bool {
        await withCheckedContinuation { done in line.async { [self] in done.resume(returning: saved) } }
    }

    /// Väntar tills allt är skrivet.
    func flush() {
        slow.sync {}
        line.sync {}
    }

    func forgetKnown() {
        slow.async { [self] in try? FileManager.default.removeItem(at: folder.appendingPathComponent("samtal.json")) }
    }

    func clear() {
        slow.async { [self] in line.sync { try? FileManager.default.removeItem(at: folder) } }
    }

    // MARK: Filerna

    /// Läsbart när telefonen är upplåst en gång efter start, så att klockan och signalen också fungerar.
    private static let safe: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    private func read<T: Decodable>(_ name: String) throws -> T {
        let data = try Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe)
        let decoder = JSONDecoder()
        decoder.userInfo[.blobs] = blobs
        return try decoder.decode(T.self, from: data)
    }

    @discardableResult
    private func write(_ value: some Encodable, _ name: String) -> Bool {
        make(folder)
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: folder.appendingPathComponent(name), options: Self.safe)) != nil
    }

    private func make(_ url: URL) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Samtalen ska inte följa med i telefonens säkerhetskopia.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var place = url
        try? place.setResourceValues(values)
    }
}

// Äldre hyllor saknar fält som tillkommit efteråt.
extension Shelf.Known {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        threads = try box.decode([ChatThread].self, forKey: .threads)
        messages = try box.decodeIfPresent([String: [Message]].self, forKey: .messages) ?? [:]
        older = try box.decodeIfPresent(Set<String>.self, forKey: .older) ?? []
        docs = try box.decodeIfPresent([Doc].self, forKey: .docs) ?? []
        memory = try box.decodeIfPresent([Memory].self, forKey: .memory) ?? []
        settings = try box.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        routines = try box.decodeIfPresent([Routine].self, forKey: .routines) ?? []
        claude = try box.decodeIfPresent(ClaudeMemory.self, forKey: .claude)
        pocket = try box.decodeIfPresent([String].self, forKey: .pocket) ?? []
        cards = try box.decodeIfPresent([HandCard].self, forKey: .cards)
        rates = try box.decodeIfPresent(Rates.self, forKey: .rates)
        flights = try? box.decodeIfPresent([Flight].self, forKey: .flights)
        papers = try? box.decodeIfPresent([SavedFile].self, forKey: .papers)
        spends = try? box.decodeIfPresent([Spend].self, forKey: .spends)
        fetched = try box.decodeIfPresent([String: Double].self, forKey: .fetched) ?? [:]
    }
}

extension Shelf.Mine {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        home = try box.decode(String.self, forKey: .home)
        drafts = try box.decodeIfPresent([String: Draft].self, forKey: .drafts) ?? [:]
        outbox = try box.decodeIfPresent([Outgoing].self, forKey: .outbox) ?? []
        ticks = try box.decodeIfPresent([Tick].self, forKey: .ticks) ?? []
        unpaid = try box.decodeIfPresent([PurseChange].self, forKey: .unpaid) ?? []
    }
}

extension Draft {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        text = try box.decodeIfPresent(String.self, forKey: .text) ?? ""
        photos = try box.decodeIfPresent([Blob].self, forKey: .photos) ?? []
        files = try box.decodeIfPresent([PickedFile].self, forKey: .files) ?? []
        reply = try box.decodeIfPresent(Message.self, forKey: .reply)
        camera = try box.decodeIfPresent(Bool.self, forKey: .camera)
        strike = try box.decodeIfPresent(String.self, forKey: .strike)
    }
}

extension Outgoing {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        thread = try box.decode(String.self, forKey: .thread)
        at = try box.decode(Double.self, forKey: .at)
        draft = try box.decode(Draft.self, forKey: .draft)
        doc = try box.decodeIfPresent(String.self, forKey: .doc)
        tries = min(30, max(0, try box.decodeIfPresent(Int.self, forKey: .tries) ?? 0))
        problem = try box.decodeIfPresent(String.self, forKey: .problem)
        removed = try box.decodeIfPresent(Bool.self, forKey: .removed)
        telefon = try box.decodeIfPresent(String.self, forKey: .telefon)
    }
}

/// Bilder som redan har hämtats, så att de syns direkt nästa gång och utan nät. iOS får slänga dem när det blir trångt.
enum PictureShelf {
    private static let folder = URL.cachesDirectory.appendingPathComponent("bilder", isDirectory: true)
    private static let line = DispatchQueue(label: "se.stamma.bilder", qos: .userInitiated)
    static func file(_ path: String) -> URL {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if path == "/api/files/" + name, !["", ".", ".."].contains(name) { return folder.appendingPathComponent(name) }
        return folder.appendingPathComponent(Blob(Data(path.utf8)).name)
    }

    static func load(_ path: String) async -> Data? {
        await withCheckedContinuation { done in
            line.async {
                let found = [file(path), kept(path)].lazy.compactMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.first
                done.resume(returning: found)
            }
        }
    }

    static func save(_ data: Data, _ path: String) {
        line.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file(path), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func clear() {
        line.async {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: papers)
        }
    }

    // MARK: Papperen

    /// Biljetter och annat jag har skickat. Cachen får iOS tömma när det är ont om plats, men inte den här mappen.
    private static let papers = URL.applicationSupportDirectory.appendingPathComponent("Papper", isDirectory: true)
    private static func kept(_ path: String) -> URL { papers.appendingPathComponent(file(path).lastPathComponent) }

    /// Lägger det som redan är hämtat i säkerhet och svarar med det som inte finns i telefonen.
    static func secure(_ paths: [String]) async -> [String] {
        await withCheckedContinuation { done in
            line.async {
                let files = FileManager.default
                if !files.fileExists(atPath: papers.path) {
                    try? files.createDirectory(at: papers, withIntermediateDirectories: true)
                    // De ska inte följa med i telefonens säkerhetskopia.
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    var place = papers
                    try? place.setResourceValues(values)
                }
                done.resume(returning: paths.filter { path in
                    let goal = kept(path)
                    if files.fileExists(atPath: goal.path) { return false }
                    return (try? files.copyItem(at: file(path), to: goal)) == nil
                })
            }
        }
    }

    /// Det som inte längre hör till något samtal tas bort.
    static func tidy(_ paths: [String]) {
        let wanted = Set(paths.map { kept($0).lastPathComponent })
        line.async {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: papers.path)) ?? [] where !wanted.contains(name) {
                try? FileManager.default.removeItem(at: papers.appendingPathComponent(name))
            }
        }
    }
}
