import AppIntents
import Foundation

// Knapparna på widgetar och reglage. De finns både i appen och i tilläggen. Det som öppnar appen körs av iOS i appen.

/// För åtgärdsknappen, Siri och Genvägar. Kräver inget betalt utvecklarkonto.
struct TalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Prata med Duet"
    static let description = IntentDescription("Öppnar Duet och börjar lyssna.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.startTalking()
        #endif
        return .result()
    }
}

/// Ett samtal i telefonen. Det fortsätter även när skärmen är låst.
struct CallIntent: AppIntent {
    static let title: LocalizedStringResource = "Ring Duet"
    static let description = IntentDescription("Ringer upp Duet som ett vanligt samtal.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.startCalling()
        #endif
        return .result()
    }
}

/// Datorn, tv:n och Duet i en egen ö. Trycker man en gång till görs nästa steg, till exempel att kasta bubblan.
struct IslandIntent: AppIntent {
    static let title: LocalizedStringResource = "Öppna ön"
    static let description = IntentDescription("Väck datorn och tv:n, eller kasta bilden mellan dem.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.startIsland()
        #endif
        return .result()
    }
}

/// Två personer, två språk och telefonen emellan.
struct InterpretIntent: AppIntent {
    static let title: LocalizedStringResource = "Öppna tolken"
    static let description = IntentDescription("Tolkar ett samtal mellan dig och någon som pratar ett annat språk.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.startInterpreting()
        #endif
        return .result()
    }
}

/// Rikta, tryck och få veta vad det är.
struct LookIntent: AppIntent {
    static let title: LocalizedStringResource = "Visa Duet något"
    static let description = IntentDescription("Öppnar kameran. Duet berättar vad det är, översätter eller räknar.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.startLooking()
        #endif
        return .result()
    }
}

/// Korten man visar för andra, på deras språk.
struct CardsIntent: AppIntent {
    static let title: LocalizedStringResource = "Räck över ett kort"
    static let description = IntentDescription("Visar dina kort stort, på språket där du är.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.start(.cards(first: nil, from: nil))
        #endif
        return .result()
    }
}

/// Åt vilket håll man bor, även utan nät.
struct HomewardIntent: AppIntent {
    static let title: LocalizedStringResource = "Hitta hem"
    static let description = IntentDescription("Pekar mot där du bor, även utan nät.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.start(.home)
        #endif
        return .result()
    }
}

/// Öppnar tråden Allt med tangentbordet framme.
struct WriteIntent: AppIntent {
    static let title: LocalizedStringResource = "Skriv till Duet"
    static let description = IntentDescription("Öppnar Duet med tangentbordet framme.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        LocalAlerts.startWriting()
        #endif
        return .result()
    }
}

struct ReplyIntent: AppIntent {
    static let title: LocalizedStringResource = "Svara Duet"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Meddelande") var message: String
    @Parameter(title: "Svar") var state: String
    @Parameter(title: "Tråd") var thread: String

    init() {}
    init(message: String, state: String, thread: String) {
        self.message = message
        self.state = state
        self.thread = thread
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let server = Keychain.load() else { return .result() }
        // Gick det inte fram ligger kortet kvar när det laddas om.
        guard (try? await server.load("POST", "/api/messages/\(message)", ["state": state])) != nil else { return .result() }
        _ = try? await server.load("PATCH", "/api/threads/\(thread)", ["read": true])
        return .result()
    }
}

struct ReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Markera som läst"
    static let isDiscoverable = false

    @Parameter(title: "Tråd") var thread: String

    init() {}
    init(thread: String) { self.thread = thread }

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try? await Keychain.load()?.load("PATCH", "/api/threads/\(thread)", ["read": true])
        return .result()
    }
}

struct OpenThreadIntent: AppIntent {
    static let title: LocalizedStringResource = "Öppna tråden"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @Parameter(title: "Tråd") var thread: String

    init() {}
    init(thread: String) { self.thread = thread }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !EXTENSION
        if let url = URL(string: "stamma://trad/\(thread)") { LocalAlerts.open(url) }
        #endif
        return .result()
    }
}
