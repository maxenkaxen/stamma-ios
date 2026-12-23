import AppIntents
import SwiftUI

/// Det viktigaste just nu, uträknat på servern: ett kort att svara på och ett par rader om vad som kommer sedan.
struct RightNow: Codable, Equatable {
    struct Reply: Codable, Equatable {
        let titel: String
        /// svara, last eller oppna.
        let gor: String
        var meddelande: String?
        var state: String?
        var stark: Bool?
    }
    struct Card: Codable, Equatable {
        let id: String
        /// fraga, svar, snart, jobbar, forslag eller lugnt.
        let sort: String
        let trad: String
        let namn: String
        let symbol: String
        let rubrik: String
        let text: String
        let val: [Reply]
    }
    struct Row: Codable, Equatable, Identifiable {
        let id: String
        let trad: String
        let symbol: String
        let sort: String
        let titel: String
        let under: String
    }

    let kort: Card
    let sedan: [Row]
    let fler: Int

    var working: Bool { kort.sort == "jobbar" || sedan.contains { $0.sort == "jobbar" } }

    static func trouble(_ title: String, _ text: String) -> RightNow {
        RightNow(kort: Card(id: "fel", sort: "fel", trad: ChatThread.mainID, namn: "Duet", symbol: "wifi.slash", rubrik: title, text: text, val: []),
                 sedan: [], fler: 0)
    }

    static let demo = RightNow(
        kort: Card(id: "d1", sort: "fraga", trad: "bord", namn: "Bord på fredag", symbol: "hand.raised", rubrik: "Bokar bord för fyra, fredag klockan 19:00",
                   text: "Trycker på ”Boka bord” på trattoria.example",
                   val: [Reply(titel: "Nej", gor: "svara", meddelande: "d1", state: "no"),
                         Reply(titel: "Ja, gör det", gor: "svara", meddelande: "d1", state: "yes", stark: true)]),
        sedan: [Row(id: "d2", trad: "allt", symbol: "calendar", sort: "snart", titel: "Tandläkaren", under: "kl. 14:30"),
                Row(id: "d3", trad: "rom", symbol: "bubble.left", sort: "svar", titel: "Planen för Rom är klar och landar under budget", under: "Rom i februari")],
        fler: 0)
}

@MainActor
enum Glance {
    static let demoKey = "nu-demo"
    private static var shown: RightNow?
    private static var following: Task<Void, Never>?

    static func load() async -> RightNow {
        #if DEBUG
        // Byggets test har ingen server att fråga.
        if UserDefaults.standard.bool(forKey: demoKey) { return .demo }
        #endif
        guard let server = Keychain.load() else { return .trouble("Koppla Duet först", "Öppna appen och koppla telefonen till servern.") }
        CalendarLink.shared.sync(server)
        do {
            let now = try await server.rightNow()
            shown = now
            follow(server, now.working)
            return now
        } catch ServerError.login {
            return .trouble("Koppla Duet igen", "Servern känner inte igen den här telefonen längre.")
        } catch {
            return .trouble("Jag når inte servern", "Kolla att telefonen har nät och att Tailscale är på.")
        }
    }

    /// Medan Duet jobbar följer kortet med. Varje ändring laddar om det, och är det stängt händer inget.
    private static func follow(_ server: Server, _ on: Bool) {
        following?.cancel()
        guard on else { return }
        following = Task {
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                guard let next = try? await server.rightNow(), next != shown else { continue }
                guard !Task.isCancelled else { return }
                return RightNowSnippet.reload()
            }
        }
    }
}

// MARK: Genvägen och knapparna

/// Till åtgärdsknappen: visar kortet ovanpå det man håller på med, utan att öppna appen.
struct RightNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Just nu"
    static let description = IntentDescription("Visar det viktigaste från Duet högst upp på skärmen, så att du kan svara direkt.")
    // Här kan man godkänna saker, så telefonen måste vara upplåst.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        .result(snippetIntent: RightNowSnippet())
    }
}

/// Körs om av iOS efter varje tryck, så att nästa sak kommer fram.
struct RightNowSnippet: SnippetIntent {
    static let title: LocalizedStringResource = "Just nu, kortet"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        .result(view: RightNowView(now: await Glance.load()))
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
        if (try? await server.act(message, ["state": state])) != nil { try? await server.patch(thread, ["read": true]) }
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
        try? await Keychain.load()?.patch(thread, ["read": true])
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
        if let url = URL(string: "stamma://trad/\(thread)") { LocalAlerts.open(url) }
        return .result()
    }
}

// MARK: Kortet

/// Ritas av iOS på glas högst upp på skärmen. Därför systemets textfärger, som alltid går att läsa där. Högst 340 punkter högt.
struct RightNowView: View {
    let now: RightNow

    private static let clay = Color(red: 0.855, green: 0.467, blue: 0.337)
    private var card: RightNow.Card { now.kort }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                mark
                Text(card.namn).font(.system(.subheadline, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Button(intent: TalkIntent()) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(.primary.opacity(0.08), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Prata med Duet")
            }
            words
            if !card.val.isEmpty { replies }
            if !rows.isEmpty { later }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Kortet får inte växa ur sin höjd.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .environment(\.locale, Locale(identifier: "sv_SE"))
    }

    /// Kortet går före. Är det stort får färre rader plats under.
    private var rows: ArraySlice<RightNow.Row> { now.sedan.prefix(card.val.count > 2 ? 0 : card.text.count > 160 ? 1 : 2) }

    private var mark: some View {
        ZStack {
            Circle().fill(Self.clay).frame(width: 29, height: 29)
            CurlLine(turn: card.sort == "jobbar" ? 0.42 : nil)
                .stroke(.primary, style: StrokeStyle(lineWidth: 3.6, lineCap: .round, lineJoin: .round))
                .frame(width: 44, height: 44)
        }
        .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !card.rubrik.isEmpty {
                Text(card.rubrik).font(.system(.title3, design: .serif, weight: .semibold)).lineLimit(3)
            }
            if !card.text.isEmpty {
                Text(card.text)
                    .font(card.rubrik.isEmpty ? .system(.body, design: .serif) : .system(.subheadline))
                    .foregroundStyle(card.rubrik.isEmpty ? .primary : .secondary)
                    .lineLimit(card.rubrik.isEmpty ? (rows.isEmpty ? 7 : 5) : 3)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentTransition(.opacity)
    }

    /// Två korta svar står bredvid varandra, annars under varandra.
    @ViewBuilder private var replies: some View {
        let short = card.val.count <= 2 && card.val.allSatisfy { $0.titel.count <= 15 }
        let layout = short ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 7))
        layout { ForEach(card.val, id: \.titel) { button($0) } }
    }

    @ViewBuilder private func button(_ reply: RightNow.Reply) -> some View {
        switch reply.gor {
        case "svara":
            if let message = reply.meddelande, let state = reply.state {
                Button(intent: ReplyIntent(message: message, state: state, thread: card.trad)) { label(reply) }.buttonStyle(.plain)
            }
        case "last": Button(intent: ReadIntent(thread: card.trad)) { label(reply) }.buttonStyle(.plain)
        default: Button(intent: OpenThreadIntent(thread: card.trad)) { label(reply) }.buttonStyle(.plain)
        }
    }

    private func label(_ reply: RightNow.Reply) -> some View {
        let strong = reply.stark == true
        return Text(reply.titel)
            .font(.system(.callout, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(strong ? Color(uiColor: .systemBackground) : Color.primary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(strong ? Color.primary : Color.primary.opacity(0.08), in: .capsule)
    }

    private var later: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.bottom, 4)
            ForEach(rows) { row in
                Button(intent: OpenThreadIntent(thread: row.trad)) {
                    HStack(spacing: 10) {
                        Image(systemName: row.symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                        Text(row.titel).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(row.under).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    }
                    .font(.system(.subheadline))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
