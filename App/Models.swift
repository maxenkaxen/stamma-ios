import Foundation

struct ChatThread: Codable, Identifiable, Equatable {
    static let mainID = "allt"
    let id: String
    var title: String
    var main: Bool
    var busy: Bool
    var status: String?
    var unread: Int
    var needs: Bool
    var updatedAt: Double
    var last: String
}

struct BrowserStep: Codable, Equatable {
    let at: Double
    let text: String
}

/// Allt som olika sorters meddelanden kan bära. Okända fält hoppas över.
struct MessageData: Codable, Equatable {
    var images: [String]?
    var replyTo: String?
    var why: String?
    var prompt: String?
    var kind: String?
    var to: String?
    var subject: String?
    var options: [String]?
    var docId: String?
    var threadId: String?
    var retry: Bool?
    var steps: [BrowserStep]?
    var url: String?
    var title: String?
    var image: String?
    var waiting: String?
    var detail: String?
    var host: String?
    var button: String?
    var klocka: Bool?
}

struct Message: Codable, Identifiable, Equatable {
    enum Kind: String { case text, suggest, draft, choice, doc, thread, error, dator, approve }
    let id: String
    let threadId: String
    let role: String
    let kind: String
    let at: Double
    var text: String
    var data: MessageData
    var state: String?
    var reaction: String?
    var streaming: Bool
    var clientId: String?

    var mine: Bool { role == "me" }
    /// Samma rad före och efter att servern har svarat med sitt eget id.
    var row: String { clientId ?? id }
    var sort: Kind { Kind(rawValue: kind) ?? .text }

    init(id: String, threadId: String, role: String, kind: Kind = .text, at: Double, text: String,
         data: MessageData = MessageData(), state: String? = nil, streaming: Bool = false, clientId: String? = nil) {
        self.id = id
        self.threadId = threadId
        self.role = role
        self.kind = kind.rawValue
        self.at = at
        self.text = text
        self.data = data
        self.state = state
        self.streaming = streaming
        self.clientId = clientId
    }
}

struct Doc: Codable, Identifiable, Equatable {
    let id: String
    let threadId: String
    var title: String
    var icon: String
    var text: String
    var updatedAt: Double
    var editing: Bool
    var version: Int

    var symbol: String {
        switch icon {
        case "plan": "calendar"
        case "lista": "checklist"
        case "mejl": "envelope"
        case "siffror": "chart.bar"
        case "kod": "chevron.left.forwardslash.chevron.right"
        default: "doc.text"
        }
    }
}

struct Memory: Codable, Identifiable, Equatable {
    let id: String
    let text: String
}

struct Settings: Codable, Equatable {
    struct Brief: Codable, Equatable {
        var on = false
        var time = "07:30"
    }
    var name = ""
    var brief = Brief()
    var effort = "low"
}

struct Usage: Codable, Equatable {
    var fiveHour: Double?
    var week: Double?
}

/// Webbläsaren på servern, en per tråd.
struct Machine: Codable, Equatable {
    enum Mode: String, Codable {
        case working = "jobbar"
        case waiting = "väntar"
        case yours = "din"
        case done = "klar"
    }
    let threadId: String
    var state: Mode?
    var url: String
    var title: String
    var step: String?
    var reason: String?
    var w: Double
    var h: Double
    var at: Double

    var host: String {
        let name = URL(string: url)?.host() ?? ""
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }
}

struct Snapshot: Decodable {
    let threads: [ChatThread]
    let memory: [Memory]
    let settings: Settings
    let usage: Usage?
    let datorer: [Machine]?
}

struct ThreadPage: Decodable {
    let thread: ChatThread
    let messages: [Message]
    let docs: [Doc]
    let more: Bool
}

struct Notice: Decodable, Equatable {
    let id: String
    let threadId: String
    let at: Double
    let needs: Bool
    let title: String
    let body: String
}

struct ServerEvent: Decodable {
    let type: String
    var id: String?
    var threadId: String?
    var text: String?
    var thread: ChatThread?
    var message: Message?
    var doc: Doc?
    var memory: [Memory]?
    var settings: Settings?
    var dator: Machine?
}
