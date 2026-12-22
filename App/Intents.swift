import AppIntents
import Foundation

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

struct DuetShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkIntent(), phrases: ["Prata med \(.applicationName)", "Starta \(.applicationName)"], shortTitle: "Prata", systemImageName: "waveform")
        AppShortcut(intent: AskIntent(), phrases: ["Skicka till \(.applicationName)"], shortTitle: "Skicka text", systemImageName: "text.bubble")
    }
}
