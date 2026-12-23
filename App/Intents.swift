import AppIntents
import Foundation
import UIKit

/// För åtgärdsknappen, Siri och Genvägar. Kräver inget betalt utvecklarkonto.
struct TalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Prata med Duet"
    static let description = IntentDescription("Öppnar Duet och börjar lyssna.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        LocalAlerts.startTalking()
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
        LocalAlerts.startIsland()
        return .result()
    }
}

struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "Skicka till Duet"
    static let description = IntentDescription("Skickar en text till Allt utan att öppna appen.")

    @Parameter(title: "Text") var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return .result(dialog: "Det fanns ingen text att skicka.") }
        guard let server = Keychain.load() else { return .result(dialog: "Koppla Duet till servern först.") }
        _ = try await server.send(ChatThread.mainID, ["text": String(clean.prefix(8000)), "clientId": UUID().uuidString])
        return .result(dialog: "Skickat till Duet.")
    }
}

/// Körs av en automation i Genvägar när servern skickar en tyst signal via Bark. Då vaknar Duet och visar sin egen notis.
struct NewsIntent: AppIntent {
    static let title: LocalizedStringResource = "Hämta nyheter"
    static let description = IntentDescription("Hämtar det som är nytt och visar det som notiser från Duet.")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let server = Keychain.load() else { return .result() }
        let time = Errand("signal")
        defer { time.end() }
        // Kalendern hålls aktuell även när appen är stängd.
        CalendarLink.shared.sync(server)
        await ZoneLink.sync(server)
        let news = try await server.notices(seen: WatchLink.shared.seenNews, signal: true)
        await WatchLink.shared.deliver(news)
        // Det som redan syns i appen ska inte heller komma via Bark.
        let handled = news.map(\.id).filter { UIApplication.shared.applicationState == .active || NewsLog.shared.has($0, .phone) }
        if !handled.isEmpty { _ = try? await server.claim(handled) }
        return .result()
    }
}

struct DuetShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: IslandIntent(), phrases: ["Öppna ön i \(.applicationName)"], shortTitle: "Ön", systemImageName: "tv.and.mediabox")
        AppShortcut(intent: RightNowIntent(), phrases: ["Vad är nytt i \(.applicationName)", "Just nu i \(.applicationName)"], shortTitle: "Just nu", systemImageName: "rectangle.topthird.inset.filled")
        AppShortcut(intent: TalkIntent(), phrases: ["Prata med \(.applicationName)", "Starta \(.applicationName)"], shortTitle: "Prata", systemImageName: "waveform")
        AppShortcut(intent: AskIntent(), phrases: ["Skicka till \(.applicationName)"], shortTitle: "Skicka text", systemImageName: "text.bubble")
    }
}
