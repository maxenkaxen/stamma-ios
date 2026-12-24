import SwiftUI
import Translation

/// Allt som ska fungera på resan, kollat av telefonen själv. Det som är klart får en stämpel, som i ett pass.
struct TripPage: View {
    let store: Store
    @State private var account: ClaudeAccount?
    @State private var asked = false
    @State private var tongue = Tongue.chosen
    @State private var words: LanguageAvailability.Status?
    @State private var missing: Int?
    @State private var download: TranslationSession.Configuration?
    @State private var fetching = false
    @State private var stamped = 0
    @State private var page: Page?
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var calm

    private enum Page: Hashable {
        case renewal, account, papers, flight(String)
    }

    private enum Mark { case checking, fine, todo, note }

    private struct Check: Identifiable {
        let id: String
        let title: String
        let text: String
        let mark: Mark
        var button: String?
        var action: () -> Void = {}
    }

    private static let day = 86_400_000.0
    /// Stämplar hamnar aldrig helt rakt.
    private static let tilts: [Double] = [-8, 5, -3, 9]

    var body: some View {
        let checks = checks
        let busy = stamped < checks.count || checks.contains { $0.mark == .checking }
        ScrollView {
            VStack(spacing: 0) {
                Figure(mode: busy ? .think : .idle, size: 88).accessibilityHidden(true)
                Text(headline(checks, busy))
                    .font(Look.serif(27, .medium, relativeTo: .title))
                    .foregroundStyle(Look.ink)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .padding(.top, 8)
                    .padding(.bottom, 22)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(Array(checks.enumerated()), id: \.element.id) { index, check in
                        if index > 0 { Rectangle().fill(Look.line).frame(height: 1).padding(.leading, 66) }
                        row(check, index, shown: index < stamped)
                    }
                }
                .background(Look.card, in: .rect(cornerRadius: 26))
                Text("Allt här finns i telefonen också när nätet är borta: samtalen, dokumenten, korten, tolken och vägen hem.")
                    .font(Look.sans(13.5, relativeTo: .footnote))
                    .foregroundStyle(Look.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Look.page)
        .animation(Look.spring, value: busy)
        .navigationTitle("Inför resan")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $page) { page in
            switch page {
            case .renewal: RenewalPage(store: store)
            case .account: AccountPage(store: store)
            case .papers: PapersPage(store: store)
            case .flight(let id): FlightPage(store: store, id: id)
            }
        }
        // Körs igen när man kommer tillbaka från en av sidorna.
        .task(id: page) { if page == nil { await look() } }
        // Kommer det en biljett till medan man tittar räknas den med.
        .task(id: store.papers) {
            let left = await store.papersMissing()
            if !Task.isCancelled { missing = left }
        }
        .task { await stamp() }
        .translationTask(download) { session in
            // iOS frågar själv innan något laddas ner.
            try? await session.prepareTranslation()
            guard !Task.isCancelled else { return }
            words = await PocketTranslator.status(tongue)
        }
    }

    private func headline(_ checks: [Check], _ busy: Bool) -> String {
        if busy { return "Jag går igenom allt" }
        switch checks.filter({ $0.mark == .todo }).count {
        case 0: return "Allt är klart för resan"
        case 1: return "En sak kvar att fixa"
        case let left: return ["", "", "Två", "Tre", "Fyra", "Fem", "Sex", "Sju", "Åtta"][min(left, 8)] + " saker kvar att fixa"
        }
    }

    private func row(_ check: Check, _ index: Int, shown: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            mark(check.mark, shown)
                .frame(width: 38, height: 38)
                .rotationEffect(.degrees(check.mark == .fine ? Self.tilts[index % 4] : 0))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.title)
                    .font(Look.sans(17, .medium))
                    .foregroundStyle(Look.ink)
                    .accessibilityLabel(shown && check.mark == .fine ? check.title + ", klart" : check.title)
                Text(check.text)
                    .font(Look.sans(14.5, relativeTo: .subheadline))
                    .foregroundStyle(Look.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if let button = check.button, shown {
                    Pill(title: button, wide: false, action: check.action).padding(.top, 8).transition(.opacity)
                }
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func mark(_ mark: Mark, _ shown: Bool) -> some View {
        if !shown || mark == .checking {
            Circle().strokeBorder(Look.edge, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [3, 5]))
        } else if mark == .fine {
            Stamp(live: true)
        } else {
            Image(systemName: mark == .todo ? "exclamationmark" : "minus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(mark == .todo ? Look.amber : Look.faint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Look.panel, in: .circle)
                .transition(.scale.combined(with: .opacity))
        }
    }

    // MARK: Kollarna

    private var checks: [Check] { [flight, app, claude, papers, cards, offline, interpreter, money, notices] }

    private var flight: Check {
        let title = "Flyget"
        guard let flight = store.flight(), flight.landar > Clock.now else {
            return Check(id: "flyget", title: title, text: "Skicka biljetten till mig, så följer jag flyget på låsskärmen, även i flygläge.", mark: .todo, button: "Skriv till Duet") { store.write() }
        }
        let when = Flight.day(flight.lyfter, flight.fran) + " klockan " + Flight.clock(flight.lyfter, flight.fran)
        return Check(id: "flyget", title: title, text: flight.name + " lyfter " + when + ". Öppna mig på flygplatsen, så ligger det på låsskärmen hela vägen.", mark: .fine, button: "Visa") { page = .flight(flight.id) }
    }

    private var app: Check {
        let title = "Appen på telefonen"
        let renewal = store.renewal
        let till: Double? = store.isDemo ? renewal?.till : Signing.expires.map { $0.timeIntervalSince1970 * 1000 }
        let until = till.map { "Går att öppna till " + Clock.long($0).lowercased() + "." } ?? "Jag vet inte hur länge den går att öppna."
        guard renewal?.ready == true else {
            return Check(id: "appen", title: title, text: until + " Servern kan inte förnya den än.", mark: .todo, button: "Visa") { page = .renewal }
        }
        if let stuck = renewal?.stuck { return Check(id: "appen", title: title, text: until + " " + stuck, mark: .todo, button: "Visa") { page = .renewal } }
        let fresh = (till ?? 0) > Clock.now + 2 * Self.day
        return Check(id: "appen", title: title, text: until + " Jag förnyar den själv när telefonen är på ett wifi med Tailscale på.",
                     mark: fresh ? .fine : .todo, button: fresh ? nil : "Förnya nu") { page = .renewal }
    }

    private var claude: Check {
        let title = "Inloggningen i Claude"
        guard asked else { return Check(id: "claude", title: title, text: "Kollar hur länge den räcker", mark: .checking) }
        guard let account else {
            return Check(id: "claude", title: title, text: "Jag når inte servern just nu, så jag vet inte hur länge den räcker.", mark: .todo, button: "Kolla igen") {
                asked = false
                Task { await look() }
            }
        }
        guard account.inloggad == true, let till = account.till else {
            return Check(id: "claude", title: title, text: "Claude är utloggat, så jag kan inte svara.", mark: .todo, button: "Logga in") { page = .account }
        }
        let day = Clock.long(till).lowercased()
        if till > Clock.now + 21 * Self.day { return Check(id: "claude", title: title, text: "Räcker till " + day + ".", mark: .fine) }
        return Check(id: "claude", title: title, text: "Går ut " + day + ". Logga in igen innan du åker, så räcker den ungefär en månad.",
                     mark: .todo, button: "Logga in igen") { page = .account }
    }

    private var offline: Check {
        let title = "Svar utan nät"
        switch store.isDemo ? PhoneMind.Status.ready : PhoneMind.status {
        case .ready: return Check(id: "utan-nat", title: title, text: "Är nätet borta svarar jag från telefonen så länge, ur det som är sparat här.", mark: .fine)
        case .off: return Check(id: "utan-nat", title: title, text: "Slå på Apple Intelligence i telefonens inställningar, så kan jag svara även när nätet är borta.", mark: .todo)
        case .loading: return Check(id: "utan-nat", title: title, text: "Telefonen laddar fortfarande ner sin språkmodell. Lämna den på laddning och wifi en stund.", mark: .todo)
        case .missing: return Check(id: "utan-nat", title: title, text: "Telefonen kan inte svara själv på svenska. Jag letar i stället upp det som är sparat här.", mark: .note)
        }
    }

    private var interpreter: Check {
        let title = "Tolken utan nät"
        let name = tongue.name.prefix(1).uppercased() + tongue.name.dropFirst()
        guard let words else { return Check(id: "tolken", title: title, text: "Kollar språken", mark: .checking) }
        switch words {
        case .installed: return Check(id: "tolken", title: title, text: name + " finns i telefonen.", mark: .fine)
        case .supported:
            return Check(id: "tolken", title: title, text: "Ladda ner " + tongue.name + ", så fungerar tolken även utan nät.", mark: .todo, button: "Ladda ner") {
                let wanted = TranslationSession.Configuration(source: Locale.Language(identifier: Tongue.swedish.id), target: Locale.Language(identifier: tongue.id))
                if download == wanted { download?.invalidate() } else { download = wanted }
            }
        default: return Check(id: "tolken", title: title, text: name + " fungerar bara med nät.", mark: .note)
        }
    }

    private var papers: Check {
        let title = "Biljetter och papper"
        let all = store.papers.count
        guard all > 0 else {
            return Check(id: "papper", title: title, text: "Skicka biljetter och bokningar till mig, så går de att öppna utan nät.", mark: .note, button: "Skriv till Duet") { store.write() }
        }
        guard let missing else { return Check(id: "papper", title: title, text: "Letar igenom samtalen", mark: .checking) }
        if missing == 0 {
            return Check(id: "papper", title: title, text: all == 1 ? "Det du har skickat går att öppna utan nät." : "De \(all) senaste filerna och bilderna du har skickat går att öppna utan nät.",
                         mark: .fine, button: "Visa") { page = .papers }
        }
        return Check(id: "papper", title: title, text: missing == 1 ? "En av dem finns bara på servern." : "\(missing) av dem finns bara på servern.",
                     mark: .todo, button: fetching ? "Hämtar" : "Spara i telefonen", action: fetch)
    }

    private var cards: Check {
        let title = "Kort att räcka över"
        if store.cards.contains(where: { $0.id == HandCard.hotel }) {
            return Check(id: "kort", title: title, text: "Hotellets adress ligger i telefonen, på det språk som chauffören läser.", mark: .fine)
        }
        return Check(id: "kort", title: title, text: "Be mig göra ett kort med hotellets adress, så räcker du över telefonen i taxin.", mark: .todo, button: "Gör kort") { store.askForCards() }
    }

    private var money: Check {
        let title = "Växelkurser"
        guard let rates = store.rates else { return Check(id: "kurser", title: title, text: "Jag har inga kurser än. De hämtas av sig själva.", mark: .note) }
        let fresh = rates.at > Clock.now - 4 * Self.day
        return Check(id: "kurser", title: title, text: "Från " + Clock.long(rates.at).lowercased() + ". Skriv till exempel 450k, så räknar jag om till kronor.", mark: fresh ? .fine : .note)
    }

    private var notices: Check {
        let title = "Notiser"
        if store.isDemo || store.barkOn { return Check(id: "notiser", title: title, text: "Kommer fram även när appen är stängd.", mark: .fine) }
        return Check(id: "notiser", title: title, text: "Koppla Bark, så kommer notiserna fram även när appen är stängd.", mark: .todo, button: "Koppla Bark") {
            store.openBarkGuide { openURL($0) }
        }
    }

    // MARK: Arbetet

    private func look() async {
        tongue = Tongue.chosen
        words = store.isDemo ? .installed : await PocketTranslator.status(tongue)
        if let latest = try? await store.backend?.account(nil) { account = latest }
        guard !Task.isCancelled else { return }
        asked = true
        _ = try? await store.arrange(.look)
    }

    private func fetch() {
        guard !fetching else { return }
        fetching = true
        Task {
            await store.fetchPapers()
            missing = await store.papersMissing()
            fetching = false
        }
    }

    /// En stämpel i taget. Den som fortfarande kollas får vänta på sitt svar, men inte hur länge som helst.
    private func stamp() async {
        try? await Task.sleep(for: .milliseconds(420))
        while stamped < checks.count {
            for _ in 0..<80 {
                guard checks[stamped].mark == .checking else { break }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            if checks[stamped].mark == .fine { Haptics.tap() }
            withAnimation(Look.spring) { stamped += 1 }
            try? await Task.sleep(for: .milliseconds(calm ? 40 : 230))
        }
    }
}
