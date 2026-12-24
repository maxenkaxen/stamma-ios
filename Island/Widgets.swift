import SwiftUI
import WidgetKit

struct BoardEntry: TimelineEntry {
    let date: Date
    let board: Board
}

/// Hämtar tavlan från servern. Utan nät visas den förra, så länge den inte är för gammal för att stämma.
struct BoardProvider: TimelineProvider {
    func placeholder(in context: Context) -> BoardEntry { BoardEntry(date: Date(), board: .demo) }

    func getSnapshot(in context: Context, completion: @escaping (BoardEntry) -> Void) {
        if context.isPreview { return completion(placeholder(in: context)) }
        Task { completion(await fetch()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BoardEntry>) -> Void) {
        Task {
            let entry = await fetch()
            // Appen laddar om widgetarna när något händer. Det här är för det som ändras medan den är stängd.
            let pause: TimeInterval = entry.board.age > 60 ? 10 * 60 : entry.board.now.working ? 5 * 60 : 25 * 60
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(pause))))
        }
    }

    func fetch() async -> BoardEntry {
        guard let server = Keychain.load() else {
            return BoardEntry(date: Date(), board: Board(now: .trouble("Öppna Duet en gång", "Sedan syns det viktigaste här."), list: nil, at: Date().timeIntervalSince1970))
        }
        await server.deliverTicks()
        var board: Board
        do {
            board = try await server.board()
            Common.write(board, Board.file)
        } catch ServerError.login {
            board = Board(now: .trouble("Koppla Duet igen", "Servern känner inte igen telefonen."), list: nil, at: Date().timeIntervalSince1970)
        } catch {
            board = Common.read(Board.self, Board.file) ?? Board(now: .trouble("Ingen kontakt", "Jag försöker igen om en stund."), list: nil, at: 0)
            if board.age > 12 * 3600 { board.now = .trouble("Ingen kontakt", "Jag försöker igen om en stund.") }
        }
        if let list = board.list { board.list?.text = DocText.apply(WaitingTicks.load().filter { $0.doc == list.id }, to: list.text) }
        return BoardEntry(date: Date(), board: board)
    }
}

struct NowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "se.stamma.nu", provider: BoardProvider()) { entry in NowWidgetView(board: entry.board) }
            .configurationDisplayName("Just nu")
            .description("Det viktigaste från Duet, med svar direkt på hemskärmen.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct NowWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let board: Board
    private var card: RightNow.Card { board.now.kort }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Mark(size: 48, working: board.now.working, ink: .white)
                }
            case .accessoryInline:
                Label(card.rubrik.isEmpty ? card.text : card.rubrik, systemImage: card.symbol).privacySensitive()
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Label(lock.0, systemImage: lock.2).font(.headline).lineLimit(1).widgetAccentable()
                    Text(lock.1).font(.subheadline).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .privacySensitive()
            case .systemMedium: NowFace(board: board, wide: true)
            default: NowFace(board: board)
            }
        }
        .containerBackground(Look.page, for: .widget)
        .widgetURL(URL(string: "stamma://trad/\(card.trad)"))
    }

    /// Rubrik, text och symbol på låsskärmen. När inget väntar står det som kommer härnäst där.
    private var lock: (String, String, String) {
        if card.sort == "lugnt", let next = board.now.sedan.first { return (next.titel, next.under, next.symbol) }
        if card.rubrik.isEmpty { return (card.namn, card.text, card.symbol) }
        return (card.rubrik, card.text.isEmpty ? card.namn : card.text, card.symbol)
    }
}

struct ListWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "se.stamma.lista", provider: BoardProvider()) { entry in ListWidgetView(list: entry.board.list) }
            .configurationDisplayName("Listan")
            .description("Den översta listan du har fäst i Duet. Bocka av direkt.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct ListWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let list: ListCard?

    var body: some View {
        ListFace(list: list, most: family == .systemLarge ? 10 : 3)
            .containerBackground(Look.page, for: .widget)
            .widgetURL(URL(string: list.map { "stamma://dokument/\($0.id)" } ?? "stamma://trad/allt"))
    }
}

// MARK: Horisonten

struct HorizonEntry: TimelineEntry {
    let date: Date
    let board: Board
    let horizon: Horizon
}

struct HorizonProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HorizonEntry { HorizonEntry(date: Date(), board: .demo, horizon: .shifting) }

    func snapshot(for choice: HorizonChoice, in context: Context) async -> HorizonEntry {
        if context.isPreview { return placeholder(in: context) }
        return HorizonEntry(date: Date(), board: await BoardProvider().fetch().board, horizon: choice.horizon)
    }

    func timeline(for choice: HorizonChoice, in context: Context) async -> Timeline<HorizonEntry> {
        let board = await BoardProvider().fetch().board
        let now = Date()
        var entries = [HorizonEntry(date: now, board: board, horizon: choice.horizon)]
        // Datumet och materialet byts vid midnatt även om iOS dröjer med att fråga igen.
        if let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end {
            entries.append(HorizonEntry(date: midnight, board: board, horizon: choice.horizon))
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(board.age > 60 ? 10 * 60 : 25 * 60)))
    }
}

struct HorizonWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "se.stamma.horisont", intent: HorizonChoice.self, provider: HorizonProvider()) { HorizonWidgetView(entry: $0) }
            .configurationDisplayName("Horisont")
            .description("Dagen och det som väntar, över en horisont som byts varje dag.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
            .containerBackgroundRemovable(false)
    }
}

private struct HorizonWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HorizonEntry
    private var size: HorizonSize { family == .systemLarge ? .large : family == .systemMedium ? .medium : .small }

    var body: some View {
        HorizonText(board: entry.board, date: entry.date, size: size)
            .containerBackground(for: .widget) { HorizonPicture(material: entry.horizon.material(on: entry.date), size: size) }
            .widgetURL(URL(string: "stamma://trad/\(entry.board.now.kort.trad)"))
    }
}

struct StillEntry: TimelineEntry { let date: Date }

struct StillProvider: TimelineProvider {
    func placeholder(in context: Context) -> StillEntry { StillEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (StillEntry) -> Void) { completion(StillEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<StillEntry>) -> Void) {
        completion(Timeline(entries: [StillEntry(date: Date())], policy: .never))
    }
}

/// Bara ikonen, stor och alltid ljus. Ett tryck öppnar Duet.
struct IconWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "se.stamma.ikon", provider: StillProvider()) { _ in
            DuetIcon()
                .containerBackground(for: .widget) { DuetIcon.paper }
                .widgetURL(URL(string: "stamma://trad/allt"))
        }
        .configurationDisplayName("Duet")
        .description("Ikonen, stor och ljus. Tryck för att öppna Duet.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

// MARK: Reglage till Kontrollcenter, låsskärmen och åtgärdsknappen

struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.prata") {
            ControlWidgetButton(action: TalkIntent()) { Label("Prata med Duet", systemImage: "waveform") }
        }
        .displayName("Prata med Duet")
        .description("Öppnar Duet och börjar lyssna.")
    }
}

struct LookControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.kamera") {
            ControlWidgetButton(action: LookIntent()) { Label("Duets kamera", systemImage: "camera.viewfinder") }
        }
        .displayName("Duets kamera")
        .description("Ta en bild, så berättar Duet vad det är.")
    }
}

struct InterpretControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.tolken") {
            ControlWidgetButton(action: InterpretIntent()) { Label("Tolken", systemImage: "translate") }
        }
        .displayName("Tolken")
        .description("Tolkar mellan dig och den du pratar med.")
    }
}

struct CardsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.kort") {
            ControlWidgetButton(action: CardsIntent()) { Label("Räck över", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") }
        }
        .displayName("Räck över")
        .description("Korten du visar för andra, på deras språk.")
    }
}

struct HomewardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.hem") {
            ControlWidgetButton(action: HomewardIntent()) { Label("Hitta hem", systemImage: "location.north.line") }
        }
        .displayName("Hitta hem")
        .description("Pekar mot där du bor, även utan nät.")
    }
}

struct WriteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.skriv") {
            ControlWidgetButton(action: WriteIntent()) { Label("Skriv till Duet", systemImage: "square.and.pencil") }
        }
        .displayName("Skriv till Duet")
        .description("Öppnar Duet med tangentbordet framme.")
    }
}

struct IslandControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "se.stamma.on") {
            ControlWidgetButton(action: IslandIntent()) { Label("Öppna ön", systemImage: "tv.and.mediabox") }
        }
        .displayName("Öppna ön")
        .description("Väck datorn och tv:n, eller kasta bilden mellan dem.")
    }
}
