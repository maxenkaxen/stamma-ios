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
        let folder = decoder.userInfo[.blobs] as? URL
        // En fil som saknas ger tomt innehåll i stället för att hela hyllan blir oläslig.
        data = folder.flatMap { try? Data(contentsOf: $0.appendingPathComponent(name)) } ?? Data()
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
    var reply: Message?
    var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attached == 0 }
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

    var body: [String: Any] {
        var body: [String: Any] = ["text": draft.text, "clientId": id]
        if !draft.photos.isEmpty { body["images"] = draft.photos.map { "data:image/jpeg;base64," + $0.data.base64EncodedString() } }
        if !draft.files.isEmpty { body["files"] = draft.files.map { ["name": $0.name, "data": $0.blob.data.base64EncodedString()] } }
        if let reply = draft.reply?.id { body["replyTo"] = reply }
        if let doc { body["docId"] = doc }
        return body
    }

    /// Så ser det ut i samtalet tills servern har svarat.
    var message: Message {
        var data = MessageData()
        data.replyTo = draft.reply?.id
        if !draft.photos.isEmpty { data.images = draft.photos.map { "data:image/jpeg;base64," + $0.data.base64EncodedString() } }
        if !draft.files.isEmpty {
            data.files = draft.files.map { SentFile(name: $0.name, url: nil, size: $0.blob.data.count, sort: SentFile.sort(of: $0.name)) }
        }
        return Message(id: id, threadId: thread, role: "me", at: at, text: draft.text, data: data, clientId: id)
    }
}

/// En avbockning som servern inte har fått än. Raden hittas på sin text, för dokumentet kan ha ändrats under tiden.
struct Tick: Codable, Equatable {
    let doc: String
    let label: String
    /// Vilken i ordningen, när flera rader har samma text.
    let nth: Int
    let on: Bool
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
        var empty: Bool { drafts.isEmpty && outbox.isEmpty && ticks.isEmpty }
    }

    static let shared = Shelf(folder: URL.applicationSupportDirectory.appendingPathComponent("Duet", isDirectory: true))

    private let folder: URL
    private var blobs: URL { folder.appendingPathComponent("bilagor", isDirectory: true) }
    /// Skrivningarna går i tur och ordning, utanför gränssnittet.
    private let line = DispatchQueue(label: "se.stamma.hyllan", qos: .utility)

    init(folder: URL) { self.folder = folder }

    func known() -> Known? { read("samtal.json") }
    func mine() -> Mine? { read("mitt.json") }

    func save(_ known: Known) {
        line.async { [self] in write(known, "samtal.json") }
    }

    func save(_ mine: Mine) {
        line.async { [self] in
            guard !mine.empty else {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("mitt.json"))
                try? FileManager.default.removeItem(at: blobs)
                return
            }
            let wanted = (Array(mine.drafts.values) + mine.outbox.map(\.draft)).flatMap { $0.photos + $0.files.map(\.blob) }
            make(blobs)
            for blob in wanted where !blob.data.isEmpty {
                let file = blobs.appendingPathComponent(blob.name)
                if !FileManager.default.fileExists(atPath: file.path) { try? blob.data.write(to: file, options: Self.safe) }
            }
            guard write(mine, "mitt.json") else { return }
            // Först när listan är sparad får det som ingen längre behöver försvinna.
            let keep = Set(wanted.map(\.name))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: blobs.path)) ?? [] where !keep.contains(name) {
                try? FileManager.default.removeItem(at: blobs.appendingPathComponent(name))
            }
        }
    }

    /// Väntar tills allt är skrivet.
    func flush() { line.sync {} }

    func forgetKnown() {
        line.async { [self] in try? FileManager.default.removeItem(at: folder.appendingPathComponent("samtal.json")) }
    }

    func clear() {
        line.async { [self] in try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Filerna

    /// Läsbart när telefonen är upplåst en gång efter start, så att klockan och signalen också fungerar.
    private static let safe: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    private func read<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.userInfo[.blobs] = blobs
        return try? decoder.decode(T.self, from: data)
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

/// Bilder som redan har hämtats, så att de syns direkt nästa gång och utan nät. iOS får slänga dem när det blir trångt.
enum PictureShelf {
    private static let folder = URL.cachesDirectory.appendingPathComponent("bilder", isDirectory: true)
    private static func file(_ path: String) -> URL { folder.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent) }

    static func load(_ path: String) async -> Data? {
        await Task.detached(priority: .userInitiated) { try? Data(contentsOf: file(path)) }.value
    }

    static func save(_ data: Data, _ path: String) {
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file(path), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }
}
