import SwiftUI

/// Hela resan på en sida. Överst står det som gäller just nu, och varje rad säger hur det ligger till.
struct JourneyPage: View {
    let store: Store
    @State private var page: Page?
    /// Dit pilen i Hitta hem pekar.
    @State private var home = HomeStore.load()

    private enum Page: Hashable { case flight(String), purse, papers, ready }

    private struct Line: Identifiable {
        let title: String
        let text: String
        let symbol: String
        let open: () -> Void
        var id: String { title }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Figure(mode: .idle, size: 88)
                // Nedräkningen, dagens summa och var på resan man är följer klockan.
                TimelineView(.periodic(from: .now, by: 20)) { time in
                    content(store.tripNow.phase(at: time.date.timeIntervalSince1970 * 1000), time.date)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .background(Look.page)
        .navigationTitle("Resan")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $page) { page in
            switch page {
            case .flight(let id): FlightPage(store: store, id: id)
            case .purse: PursePage(store: store)
            case .papers: PapersPage(store: store)
            case .ready: TripPage(store: store)
            }
        }
        .onAppear { home = HomeStore.load() }
    }

    private func content(_ phase: TripNow.Phase, _ date: Date) -> some View {
        let lines = self.lines(phase)
        return VStack(spacing: 0) {
            VStack(spacing: 5) { top(phase, date) }
                .padding(.top, 8)
                .padding(.bottom, 24)
            VStack(spacing: 0) {
                ForEach(lines) { line in
                    if line.id != lines.first?.id { Rectangle().fill(Look.line).frame(height: 1).padding(.leading, 60) }
                    row(line)
                }
            }
            .background(Look.card, in: .rect(cornerRadius: 26))
        }
    }

    // MARK: Just nu

    @ViewBuilder private func top(_ phase: TripNow.Phase, _ date: Date) -> some View {
        switch phase {
        case .none:
            title("Vart ska vi?")
            words("Skicka biljetten till mig, så följer jag flyget och samlar resan här.")
            Pill(title: "Skriv till Duet", wide: false) { store.write() }.padding(.top, 12)
        case .before(let flight), .air(let flight):
            title(flight.headline(at: date.timeIntervalSince1970 * 1000))
            words(flight.fran.ort + " till " + flight.till.ort)
        case .there(let spot, _):
            title(spot.city)
            HStack(spacing: 18) {
                PlaceClock(name: "Här", zone: TimeZone(identifier: spot.zone) ?? .current)
                HomeClock()
            }
            .font(Look.sans(16.5))
            .monospacedDigit()
            .foregroundStyle(Look.muted)
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(Look.serif(30, .medium, relativeTo: .title))
            .foregroundStyle(Look.ink)
            .multilineTextAlignment(.center)
            .contentTransition(.numericText())
            .animation(Look.spring, value: text)
            .accessibilityAddTraits(.isHeader)
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(Look.sans(16.5))
            .foregroundStyle(Look.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
    }

    // MARK: Raderna

    /// Det man behöver mest ligger överst: före resan flyget, på plats det man visar och betalar med.
    private func lines(_ phase: TripNow.Phase) -> [Line] {
        let list: [Line?]
        switch phase {
        case .none: list = [ready, cards, way, purse, papers]
        case .before(let flight): list = [line(flight, route: false), ready, papers, cards, way, purse]
        // I luften är det landningen och det man visar på flygplatsen som gäller.
        case .air(let flight): list = [landing(flight), papers, cards, way, purse, ready]
        case .there(_, let next): list = [cards, way, purse, next.map { line($0, route: true) }, papers, place, ready]
        }
        return list.compactMap { $0 }
    }

    private func line(_ flight: Flight, route: Bool) -> Line {
        let when = Flight.shortDay(flight.lyfter, flight.fran) + " " + Flight.clock(flight.lyfter, flight.fran)
        let door = [flight.terminal.isEmpty ? "" : "terminal " + flight.terminal, flight.gate.isEmpty ? "" : "gate " + flight.gate].filter { !$0.isEmpty }
        let parts: [String] = route ? [flight.fran.ort + " till " + flight.till.ort, when] : [when] + door
        let text = parts.joined(separator: ", ")
        return Line(title: "Flyget", text: text.prefix(1).uppercased() + String(text.dropFirst()), symbol: "airplane") { page = .flight(flight.id) }
    }

    private func landing(_ flight: Flight) -> Line {
        let when = Flight.shortDay(flight.landar, flight.till) + " " + Flight.clock(flight.landar, flight.till)
        return Line(title: "Flyget", text: "Landar " + when + " i " + flight.till.ort, symbol: "airplane") { page = .flight(flight.id) }
    }

    private var ready: Line {
        Line(title: "Inför resan", text: "Kolla att allt fungerar där", symbol: "checklist") { page = .ready }
    }

    private var cards: Line {
        let names = store.cards.map(\.title)
        let more = names.count - 2
        let text = names.isEmpty ? "Hotellets adress, på chaufförens språk" : names.prefix(2).joined(separator: ", ") + (more > 0 ? " och \(more) till" : "")
        return Line(title: "Räck över", text: text, symbol: "rectangle.portrait.on.rectangle.portrait.angled") { store.show(.cards(first: nil, from: nil)) }
    }

    private var way: Line {
        let name = store.isDemo ? "Hotellet" : home?.name
        return Line(title: "Hitta hem", text: name.map { "Pilen pekar mot " + $0 } ?? "Spara platsen när du är på hotellet", symbol: "location.north.line") { store.show(.home) }
    }

    private var purse: Line {
        let all = store.purse
        let text = all.isEmpty ? "Skriv vad du köper, så räknar jag om till kronor"
            : Money.text(store.spentToday) + "\u{A0}kr i dag, " + Money.text(Purse(all).total) + "\u{A0}kr på resan"
        return Line(title: "Kassan", text: text, symbol: "banknote") { page = .purse }
    }

    private var papers: Line {
        let count = store.papers.count
        let text = count == 0 ? "Biljetter och bokningar som du skickar till mig" : count == 1 ? "En fil" : "\(count) filer och bilder"
        return Line(title: "Papper", text: text, symbol: "wallet.pass") { page = .papers }
    }

    private var place: Line? {
        let last = store.isDemo ? Arrived(city: "Hanoi", land: "Vietnam", zone: "Asia/Ho_Chi_Minh", at: Clock.now) : Arrival.stamps.last
        guard let last else { return nil }
        return Line(title: "På plats", text: "Taxi, nödnummer och några vanliga ord", symbol: "globe.asia.australia") { store.show(.arrival(last, fresh: false)) }
    }

    private func row(_ line: Line) -> some View {
        Button {
            Haptics.tap()
            line.open()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: line.symbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Look.accentText)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.title).font(Look.sans(17, .medium)).foregroundStyle(Look.ink)
                    Text(line.text)
                        .font(Look.sans(14.5, relativeTo: .subheadline))
                        .foregroundStyle(Look.muted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.faint)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.98))
    }
}
