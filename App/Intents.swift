import AppIntents
import Foundation
import UIKit
import WidgetKit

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
        let news = try await server.notices(seen: WatchLink.shared.seenNews, signal: true)
        // Ringer Duet ska det höras direkt.
        if let call = news.samtal { await Phone.shared.ring(call) }
        // Kalendern hålls aktuell även när appen är stängd.
        CalendarLink.shared.sync(server)
        await ZoneLink.sync(server)
        await WatchLink.shared.deliver(news.notiser)
        // Det som redan syns i appen ska inte heller komma via Bark.
        let handled = news.notiser.map(\.id).filter { UIApplication.shared.applicationState == .active || NewsLog.shared.has($0, .phone) }
        if !handled.isEmpty { _ = try? await server.claim(handled) }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct DuetShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: IslandIntent(), phrases: ["Öppna ön i \(.applicationName)"], shortTitle: "Ön", systemImageName: "tv.and.mediabox")
        AppShortcut(intent: RightNowIntent(), phrases: ["Vad är nytt i \(.applicationName)", "Just nu i \(.applicationName)"], shortTitle: "Just nu", systemImageName: "rectangle.topthird.inset.filled")
        AppShortcut(intent: LookIntent(), phrases: ["Visa \(.applicationName) något", "Öppna kameran i \(.applicationName)"], shortTitle: "Kamera", systemImageName: "camera.viewfinder")
        AppShortcut(intent: TalkIntent(), phrases: ["Prata med \(.applicationName)", "Starta \(.applicationName)"], shortTitle: "Prata", systemImageName: "waveform")
        AppShortcut(intent: CallIntent(), phrases: ["Ring \(.applicationName)", "Ring upp \(.applicationName)"], shortTitle: "Ring", systemImageName: "phone")
        AppShortcut(intent: InterpretIntent(), phrases: ["Öppna tolken i \(.applicationName)", "Tolka med \(.applicationName)"], shortTitle: "Tolken", systemImageName: "translate")
        AppShortcut(intent: HomewardIntent(), phrases: ["Hitta hem med \(.applicationName)"], shortTitle: "Hitta hem", systemImageName: "location.north.line")
        AppShortcut(intent: CardsIntent(), phrases: ["Räck över ett kort med \(.applicationName)"], shortTitle: "Räck över", systemImageName: "rectangle.portrait.on.rectangle.portrait.angled")
        AppShortcut(intent: WriteIntent(), phrases: ["Skriv till \(.applicationName)"], shortTitle: "Skriv", systemImageName: "square.and.pencil")
        AppShortcut(intent: AskIntent(), phrases: ["Skicka till \(.applicationName)"], shortTitle: "Skicka text", systemImageName: "text.bubble")
    }
}
