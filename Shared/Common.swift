import Foundation

/// Mappen som appen delar med widgetarna och dela-knappen. Signeringen kan byta namn på gruppen,
/// så namnet läses ur profilen och iOS får avgöra vilken som går att öppna.
enum Common {
    private static let base = "group.se.stamma.app"

    static func names(_ app: [String], _ parts: [[String]]) -> [String] {
        var names: [String] = []
        let everywhere = app.filter { name in parts.allSatisfy { $0.contains(name) } }
        for name in everywhere + app + parts.joined() + [base] where name == base || name.hasPrefix(base + ".") {
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    private static func groups(in bundle: URL) -> [String] {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision")),
              let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let rights = plist["Entitlements"] as? [String: Any] else { return [] }
        return rights["com.apple.security.application-groups"] as? [String] ?? []
    }

    private static let found: (name: String, folder: URL)? = {
        let here = Bundle.main.bundleURL
        let app = here.pathExtension == "appex" ? here.deletingLastPathComponent().deletingLastPathComponent() : here
        let parts = (try? FileManager.default.contentsOfDirectory(at: app.appendingPathComponent("PlugIns"), includingPropertiesForKeys: nil)) ?? []
        for name in names(groups(in: app), parts.filter { $0.pathExtension == "appex" }.map(groups)) {
            if let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name) { return (name, folder) }
        }
        return nil
    }()

    static var group: String? { found?.name }

    /// Nil när signeringen saknar en delad mapp.
    static var folder: URL? {
        guard let folder = found?.folder.appendingPathComponent("Duet", isDirectory: true) else { return nil }
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = folder
            try? target.setResourceValues(values)
        }
        return folder
    }

    static let safe: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let file = folder?.appendingPathComponent(name), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Nil tar bort filen.
    @discardableResult
    static func write<T: Encodable>(_ value: T?, _ name: String) -> Bool {
        guard let file = folder?.appendingPathComponent(name) else { return false }
        guard let value else {
            try? FileManager.default.removeItem(at: file)
            return true
        }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: file, options: safe)) != nil
    }

    static func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
}

/// Tråden som dela-knappen kan skicka till.
struct ThreadName: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    static let file = "tradar.json"
}

/// Något man har delat till Duet från en annan app. Det ligger i den delade mappen tills servern har svarat,
/// och har samma id hela vägen så att det aldrig kommer fram två gånger.
struct Parcel: Codable, Equatable, Identifiable {
    struct Piece: Codable, Equatable {
        let name: String
        let file: String
        let picture: Bool
    }
    let id: String
    let thread: String
    let at: Double
    let text: String
    let pieces: [Piece]

    private static var shelf: URL? { Common.folder?.appendingPathComponent("inkorg", isDirectory: true) }
    private static func home(_ id: String) -> URL? { shelf?.appendingPathComponent(id, isDirectory: true) }

    /// Innehållet först och listan sist, så att ett halvt paket aldrig räknas.
    static func pack(id: String, thread: String, text: String, pieces: [(name: String, picture: Bool, data: Data)]) -> Parcel? {
        let list = pieces.enumerated().map { Piece(name: $1.name, file: "\($0)", picture: $1.picture) }
        let parcel = Parcel(id: id, thread: thread, at: Date().timeIntervalSince1970 * 1000, text: text, pieces: list)
        guard let home = home(id) else { return nil }
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            for (piece, content) in zip(list, pieces) { try content.data.write(to: home.appendingPathComponent(piece.file), options: Common.safe) }
            try JSONEncoder().encode(parcel).write(to: home.appendingPathComponent("paket.json"), options: Common.safe)
            return parcel
        } catch {
            try? FileManager.default.removeItem(at: home)
            return nil
        }
    }

    static func waiting() -> [Parcel] {
        guard let shelf, let homes = try? FileManager.default.contentsOfDirectory(at: shelf, includingPropertiesForKeys: nil) else { return [] }
        return homes.compactMap { home in
            (try? Data(contentsOf: home.appendingPathComponent("paket.json"))).flatMap { try? JSONDecoder().decode(Parcel.self, from: $0) }
        }.sorted { $0.at < $1.at }
    }

    func content(_ piece: Piece) -> Data? { Self.home(id).flatMap { try? Data(contentsOf: $0.appendingPathComponent(piece.file)) } }
    func remove() { if let home = Self.home(id) { try? FileManager.default.removeItem(at: home) } }

    static func body(id: String, text: String, pieces: [(name: String, picture: Bool, data: Data)]) -> [String: Any] {
        var body: [String: Any] = ["text": text, "clientId": id]
        let pictures = pieces.filter(\.picture).map { "data:image/jpeg;base64," + $0.data.base64EncodedString() }
        let files = pieces.filter { !$0.picture }.map { ["name": $0.name, "data": $0.data.base64EncodedString()] }
        if !pictures.isEmpty { body["images"] = pictures }
        if !files.isEmpty { body["files"] = files }
        return body
    }
}
