import Foundation
import Security

enum ServerError: LocalizedError, Equatable {
    case login, unreachable
    case refused(Int, String)

    var errorDescription: String? {
        switch self {
        case .login: "Koppla telefonen till servern igen."
        case .unreachable: "Jag når inte servern just nu."
        case .refused(_, let text): text
        }
    }
}

/// Linjen till servern. Appen lägger till resten i Server.swift.
struct Server: Codable, Equatable {
    let base: URL
    let token: String

    /// En enda linje för allt. Servern pratar HTTP/2, så ett meddelande åker på linjen som redan är öppen för händelserna
    /// i stället för att vänta på en ny. På långt håll är det en halv sekund.
    static var line: URLSession { lock.withLock { open } }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var open = make()

    /// Efter ett nätbyte eller en stund i bakgrunden kan den gamla linjen vara död utan att det märks.
    /// Då är det snabbare att börja på en ny än att vänta på att den gamla ger upp.
    static func renew() {
        let old = lock.withLock {
            let old = open
            open = make()
            return old
        }
        old.finishTasksAndInvalidate()
    }

    private static func make() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 8
        config.urlCache = nil
        config.networkServiceType = .responsiveData
        return URLSession(configuration: config)
    }

    func request(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: base) ?? base, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    static func check(_ response: URLResponse, _ data: Data = Data()) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return }
        if status == 401 { throw ServerError.login }
        let reply = try? JSONDecoder().decode([String: String].self, from: data)
        throw ServerError.refused(status, reply?["error"] ?? "Servern svarade med fel \(status).")
    }

    /// `patience`: så många sekunder får det vara helt tyst innan linan räknas som död.
    @discardableResult
    func load(_ method: String, _ path: String, _ body: [String: Any]? = nil, patience: TimeInterval = 60) async throws -> Data {
        var asking = request(method, path, body)
        asking.timeoutInterval = patience
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Server.line.data(for: asking)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        try Self.check(response, data)
        return data
    }

    /// Kortet på åtgärdsknappen. Hellre ett snabbt besked om att nätet är borta än en lång väntan.
    /// Med `clock` står klockslag i stället för ”om 20 min”, för kort som ligger framme länge.
    func rightNow(_ patience: TimeInterval = 12, clock: Bool = false) async throws -> RightNow {
        var asking = request("GET", clock ? "/api/nu?klockslag=1" : "/api/nu")
        asking.timeoutInterval = patience
        let data: Data
        let response: URLResponse
        do { (data, response) = try await Server.line.data(for: asking) } catch { throw ServerError.unreachable }
        try Self.check(response, data)
        return try JSONDecoder().decode(RightNow.self, from: data)
    }
}

enum Keychain {
    private static let own: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "stamma",
        kSecAttrAccount as String: "server",
    ]
    /// Samma nyckel till widgetarna och dela-knappen, som inte kommer åt appens egen.
    private static var common: [String: Any]? {
        guard let group = Common.group else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "stamma-delad",
            kSecAttrAccount as String: "server",
            kSecAttrAccessGroup as String: group,
        ]
    }

    static func load() -> Server? {
        #if EXTENSION
        return common.flatMap { read($0) } ?? Common.read(Server.self, spare)
        #else
        return read(own)
        #endif
    }

    @discardableResult
    static func save(_ server: Server?) -> Bool {
        share(server)
        return write(server, own)
    }

    /// Körs vid varje start, så att en ny signering eller en ny widget alltid har nyckeln.
    static func share(_ server: Server?) {
        guard let common else { return }
        // Vissa signeringar ger en delad mapp men ingen delad nyckelring. Då ligger den i mappen, som bara Duet kommer åt.
        let kept = read(common) == server || write(server, common)
        Common.write(kept ? nil : server, spare)
    }
    private static let spare = "linje.json"

    private static func read(_ query: [String: Any]) -> Server? {
        var item: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Server.self, from: data)
    }

    @discardableResult
    private static func write(_ server: Server?, _ query: [String: Any]) -> Bool {
        guard let server else {
            let removed = SecItemDelete(query as CFDictionary)
            return removed == errSecSuccess || removed == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(server) else { return false }
        let fields: [String: Any] = [
            kSecValueData as String: data,
            // Klockan kan väcka appen medan telefonen är låst.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            let item = query.merging(fields) { $1 }
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }
}
