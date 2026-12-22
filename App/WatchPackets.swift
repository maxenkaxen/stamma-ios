import Foundation

// Allt som går mellan klockan och telefonen, utan Bluetooth, så att det går att testa.

/// Ljudet från klockan: IMA ADPCM, 16 kHz mono, 4 bitar per prov (8 kB/s), lågt halvbyte först.
struct WatchAudio {
    private(set) var predictor = 0
    private(set) var index = 0

    private static let steps: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]
    private static let moves: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]

    mutating func reset() {
        predictor = 0
        index = 0
    }

    private mutating func sample(_ nibble: Int) -> Int16 {
        let step = Self.steps[index]
        var diff = step >> 3
        if nibble & 1 != 0 { diff += step >> 2 }
        if nibble & 2 != 0 { diff += step >> 1 }
        if nibble & 4 != 0 { diff += step }
        if nibble & 8 != 0 { diff = -diff }
        predictor = min(32767, max(-32768, predictor + diff))
        index = min(88, max(0, index + Self.moves[nibble]))
        return Int16(predictor)
    }

    mutating func decode(_ bytes: some Sequence<UInt8>) -> [Int16] {
        var out: [Int16] = []
        for byte in bytes {
            out.append(sample(Int(byte & 0x0F)))
            out.append(sample(Int(byte >> 4)))
        }
        return out
    }
}

/// Ett paket från klockan. Första byten säger vad det är.
enum WatchPacket: Equatable {
    case start
    /// `seq` räknar 0–255 och visar om något paket tappats.
    case audio(seq: UInt8, adpcm: Data)
    case end
    case first, next, reset, ping, threads, stop
    case decide(String, Bool)
    case openNotice(Int)
    /// 0 betyder att notisen visades, annars klockans felkod.
    case noticeShown(Int)
    case choose(Int)

    init?(_ data: Data) {
        guard data.count <= 512, let op = data.first else { return nil }
        let bytes = [UInt8](data)
        let rest = Array(bytes.dropFirst())
        let text = String(bytes: rest, encoding: .ascii) ?? ""
        switch op {
        case 0x02 where rest.count > 1: self = .audio(seq: rest[0], adpcm: Data(rest.dropFirst()))
        case 0x11, 0x12:
            guard rest.count == 16, text.count == 16, text.allSatisfy(\.isHexDigit) else { return nil }
            self = .decide(text, op == 0x11)
        case 0x16:
            guard (1...18).contains(rest.count), text.allSatisfy({ $0.isASCII && $0.isNumber }), let id = Int(text) else { return nil }
            self = .openNotice(id)
        case 0x17:
            guard (1...11).contains(rest.count), let code = Int(text) else { return nil }
            self = .noticeShown(code)
        case 0x19:
            guard rest.count == 1, let row = Int(text), (0...5).contains(row) else { return nil }
            self = .choose(row)
        default:
            guard rest.isEmpty else { return nil }
            switch op {
            case 0x01: self = .start
            case 0x03: self = .end
            case 0x10: self = .first
            case 0x13: self = .reset
            case 0x14: self = .next
            case 0x15: self = .ping
            case 0x18: self = .threads
            case 0x1A: self = .stop
            default: return nil
            }
        }
    }
}

enum WatchText {
    private static func prefix(_ text: String, bytes limit: Int) -> String {
        var bytes = Array(text.utf8.prefix(limit))
        while String(bytes: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Gemener betyder att mer text följer. Klockan sätter ihop byten innan den läser UTF-8.
    static func frames(_ kind: Character, _ text: String, limit: Int) -> [Data] {
        guard limit >= 2, let end = kind.asciiValue else { return [] }
        let bytes: [UInt8] = prefix(text, bytes: 511).utf8.map { byte in
            byte == 127 || (byte < 32 && byte != 9 && byte != 10 && byte != 13) ? 32 : byte
        }
        var packets: [Data] = []
        var offset = 0
        repeat {
            let count = min(limit - 1, bytes.count - offset)
            let next = offset + count
            var packet = Data([next == bytes.count ? end : end | 0x20])
            packet.append(contentsOf: bytes[offset..<next])
            packets.append(packet)
            offset = next
        } while offset < bytes.count
        return packets
    }

    /// Klockan delar texten vid `|`, så titeln får inte innehålla något.
    static func notice(_ id: Int, title: String, body: String) -> String {
        let head = title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "/").prefix(60)
        return "\(id)|\(prefix(String(head), bytes: 95))|" + body.replacingOccurrences(of: "\n", with: " ")
    }

    /// En rad per tråd: siffran, ett tecken för läget och titeln. `*` jobbar, `?` behöver dig, `+` har nytt.
    static func threads(_ threads: [ChatThread]) -> String {
        threads.prefix(6).enumerated().map { index, thread in
            let state = thread.needs ? "?" : thread.busy ? "*" : thread.unread > 0 ? "+" : "."
            let title = thread.title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            // Alla sex rader måste få plats i klockans 511 byte.
            let short = prefix(String(title.prefix(30)), bytes: 82)
            return "\(index)" + state + (short.isEmpty ? "Tråd" : short)
        }.joined(separator: "\n")
    }
}

/// Ett förslag på klockan. Ett svar gäller exakt det kort som visades, i två minuter.
struct WatchProposal {
    let tag: String
    let message: Message
    let created: Date
    let packet: String

    init?(_ message: Message, index: Int, total: Int, now: Date) {
        guard message.sort == .approve, message.state == nil else { return nil }
        var parts = [message.text]
        if let host = message.data.host, !host.isEmpty { parts.append("På " + host) }
        if let button = message.data.button, !button.isEmpty { parts.append("Knappen: " + button) }
        if let detail = message.data.detail, !detail.isEmpty, detail != message.data.button { parts.append(detail) }
        let text = parts.filter { !$0.isEmpty }.joined(separator: "\n")
        // Osynliga tecken kan få texten att läsas som något annat än den är.
        guard !text.isEmpty, !text.unicodeScalars.contains(where: Self.hidden) else { return nil }
        let nonce = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
        let body = nonce + "\(index + 1)/\(total) " + text
        // Ett avklippt förslag får aldrig gå att godkänna.
        guard body.utf8.count <= 511 else { return nil }
        tag = nonce
        self.message = message
        created = now
        packet = body
    }

    private static func hidden(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 32 { return ![9, 10, 13].contains(scalar.value) }
        if scalar.value == 127 { return true }
        return (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }

    func accepts(_ value: String, current: Message?, now: Date) -> Bool {
        tag == value && current == message && (0.0..<120.0).contains(now.timeIntervalSince(created))
    }
}

/// En rad ur svarsströmmen till klockan.
struct WatchLine: Decodable, Equatable {
    var status: String?
    var text: String?
    var klar: Bool?
    var needs: String?
    /// Svarets id, så att det inte kommer som notis också.
    var id: String?
}
