import SwiftUI

/// Ett kort att räcka över: det man vill visa för en chaufför, en servitör eller i en reception, på deras språk.
struct HandCard: Codable, Identifiable, Equatable {
    let id: String
    let kind: String
    let lang: String
    let title: String
    let ask: String
    /// Samma sak på svenska, bara för den som håller i telefonen.
    let mean: String
    let name: String
    let text: String
    let phone: String?

    static let hotel = "hotell"

    var tongue: Tongue? { Tongue.all.first { $0.id == lang } }
    init(id: String, kind: String = "annat", lang: String, title: String, ask: String = "", mean: String = "", name: String = "",
         text: String = "", phone: String? = nil) {
        self.id = id
        self.kind = kind
        self.lang = lang
        self.title = title
        self.ask = ask
        self.mean = mean
        self.name = name
        self.text = text
        self.phone = phone
    }

    /// Ett kort som saknar något får aldrig stoppa resten av läget.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func words(_ key: CodingKeys) -> String { (try? box.decodeIfPresent(String.self, forKey: key)) ?? "" }
        self.init(id: words(.id), kind: words(.kind), lang: words(.lang), title: words(.title), ask: words(.ask), mean: words(.mean),
                  name: words(.name), text: words(.text), phone: try? box.decodeIfPresent(String.self, forKey: .phone))
    }

    var speech: String { [ask, name, text.replacingOccurrences(of: "\n", with: ", ")].filter { !$0.isEmpty }.joined(separator: ". ") }
    var map: URL? {
        guard kind == "plats" else { return nil }
        var link = URLComponents(string: "https://maps.apple.com/")
        let place = [name, text.replacingOccurrences(of: "\n", with: ", ")].filter { !$0.isEmpty }.joined(separator: ", ")
        link?.queryItems = [URLQueryItem(name: "q", value: place)]
        return place.isEmpty ? nil : link?.url
    }
    var call: URL? {
        guard let phone else { return nil }
        return URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" })
    }
}

/// Helskärmarna som hör till resan: korten och vägen hem.
enum Extra: Identifiable, Equatable {
    /// Med kortet som ska ligga överst, och bunten i samtalet som det växer fram ur.
    case cards(first: String?, from: String?)
    case home
    case arrival(Arrived, fresh: Bool)

    var id: String {
        switch self {
        case .cards: "kort"
        case .home: "hem"
        case .arrival: "framme"
        }
    }
}

/// Kortet växer fram ur bunten i samtalet när man trycker på den.
private struct CardSpace: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var cardSpace: Namespace.ID? {
        get { self[CardSpace.self] }
        set { self[CardSpace.self] = newValue }
    }
}

struct Extras: ViewModifier {
    @Bindable var store: Store
    @Namespace private var space

    func body(content: Content) -> some View {
        content
            .environment(\.cardSpace, space)
            .fullScreenCover(item: $store.extra) { extra in
                switch extra {
                case .cards(let first, let from):
                    if let from {
                        HandoverPage(store: store, first: first).navigationTransition(.zoom(sourceID: from, in: space))
                    } else {
                        HandoverPage(store: store, first: first)
                    }
                case .home:
                    HomewardView(demo: store.isDemo, onCard: hotel) { store.extra = nil }
                case .arrival(let arrived, let fresh):
                    ArrivalPage(store: store, arrived: arrived, fresh: fresh)
                }
            }
    }

    private var hotel: (() -> Void)? {
        guard store.cards.contains(where: { $0.id == HandCard.hotel }) else { return nil }
        return { store.show(.cards(first: HandCard.hotel, from: nil)) }
    }
}

/// Full ljusstyrka, och skärmen släcks inte medan någon annan läser.
struct Bright: ViewModifier {
    @State private var before: (light: CGFloat, idle: Bool)?
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) { light(phase == .active) }
            .onDisappear { light(false) }
    }

    private func light(_ on: Bool) {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        if on, before == nil, let screen {
            before = (screen.brightness, UIApplication.shared.isIdleTimerDisabled)
            screen.brightness = 1
            UIApplication.shared.isIdleTimerDisabled = true
        } else if !on, let before {
            screen?.brightness = before.light
            UIApplication.shared.isIdleTimerDisabled = before.idle
            self.before = nil
        }
    }
}

/// Kortet i helskärm. Alltid ljust, så att det går att läsa på håll. Drar man det uppåt vänds det mot den mittemot,
/// medan raden på svenska står rätt för den som håller i telefonen.
struct HandoverPage: View {
    let store: Store
    let first: String?
    @State private var at = 0
    /// 0 är mot mig, 1 är mot den andra.
    @State private var turn: Double = 0
    @State private var turned = false
    @State private var shift: CGFloat = 0
    @State private var axis: Axis?
    @State private var mouth = Mouth()
    @State private var speaking = false
    @State private var asking = false
    @AppStorage("kort-vandningar") private var turns = 0
    @Environment(\.accessibilityReduceMotion) private var calm

    private var cards: [HandCard] { store.cards }
    private var card: HandCard? { cards.indices.contains(at) ? cards[at] : nil }

    var body: some View {
        ZStack {
            Look.page.ignoresSafeArea()
            if cards.isEmpty { empty } else { table }
        }
        .safeAreaInset(edge: .top, spacing: 0) { top }
        .environment(\.colorScheme, .light)
        .statusBarHidden()
        .interactiveDismissDisabled()
        .modifier(Bright())
        .onAppear { if let index = cards.firstIndex(where: { $0.id == first }) { at = index } }
        .onChange(of: cards.count) { at = min(at, max(0, cards.count - 1)) }
        .onChange(of: at) { hush() }
        .onDisappear { hush() }
        .task(id: speaking) {
            while speaking, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                if !mouth.busy { speaking = false }
            }
        }
        .confirmationDialog("Ta bort kortet?", isPresented: $asking, titleVisibility: .visible) {
            Button("Ta bort", role: .destructive) { if let card { store.remove(card: card.id) } }
        }
    }

    // MARK: Bordet

    private var table: some View {
        VStack(spacing: 0) {
            GeometryReader { area in
                let wide: CGFloat = area.size.width
                ZStack {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                        if abs(index - at) <= 1 {
                            HandFace(card: card, speaking: speaking && index == at)
                                .frame(width: wide, height: area.size.height)
                                .rotationEffect(.degrees(180 * turn))
                                .scaleEffect(1 - 0.12 * sin(Double.pi * turn))
                                .offset(x: CGFloat(index - at) * wide + shift)
                                .accessibilityHidden(index != at)
                        }
                    }
                }
                .contentShape(.rect)
                .gesture(drag(wide))
            }
            .clipped()
            if let card { mine(card) }
        }
    }

    private func drag(_ wide: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let way: CGSize = value.translation
                if axis == nil { axis = abs(way.width) > abs(way.height) ? .horizontal : .vertical }
                if axis == .horizontal {
                    let stop: Bool = (way.width > 0 && at == 0) || (way.width < 0 && at == cards.count - 1)
                    shift = stop ? way.width * 0.25 : way.width
                } else {
                    let from: Double = turned ? 1 : 0
                    let next: Double = min(1, max(0, from - Double(way.height) / 250))
                    if (next > 0.5) != (turn > 0.5) { Haptics.step() }
                    turn = next
                }
            }
            .onEnded { value in
                if axis == .horizontal {
                    let far: CGFloat = value.predictedEndTranslation.width
                    let step: Int = far < -wide * 0.4 ? 1 : far > wide * 0.4 ? -1 : 0
                    let next: Int = min(cards.count - 1, max(0, at + step))
                    if next != at { Haptics.tap() }
                    // Byter man kort ligger det nya kvar på sin plats medan resten glider in.
                    shift += CGFloat(next - at) * wide
                    at = next
                    withAnimation(Look.glide) { shift = 0 }
                } else {
                    let throwing: Double = Double(value.predictedEndTranslation.height)
                    flip(throwing < -170 ? true : throwing > 170 ? false : turn > 0.5)
                }
                axis = nil
            }
    }

    private func flip(_ away: Bool) {
        if away, !turned { turns += 1 }
        turned = away
        withAnimation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.78)) { turn = away ? 1 : 0 }
    }

    // MARK: Min sida

    private var top: some View {
        HStack {
            RoundButton(symbol: "xmark", label: "Stäng") { store.extra = nil }
            Spacer()
            if let card { name(card) }
            Spacer()
            RoundButton(symbol: "arrow.trianglehead.2.clockwise.rotate.90", label: "Vänd mot den som sitter mittemot") { flip(!turned) }
                .opacity(cards.isEmpty ? 0 : 1)
        }
        .padding(.horizontal, 15)
        .padding(.top, 10)
    }

    private func name(_ card: HandCard) -> some View {
        Menu {
            if let tongue = card.tongue {
                Button("Fortsätt i Tolken", systemImage: "translate") {
                    UserDefaults.standard.set(tongue.id, forKey: Tongue.key)
                    store.interpret()
                }
            }
            Button("Be Duet ändra det", systemImage: "pencil") { store.edit(card: card) }
            Button("Ta bort", systemImage: "trash", role: .destructive) { asking = true }
        } label: {
            VStack(spacing: 5) {
                Text(card.title).font(Look.sans(16, .medium, relativeTo: .callout)).foregroundStyle(Look.ink).lineLimit(1)
                if cards.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(cards.indices, id: \.self) { index in
                            Circle().fill(index == at ? Look.accent : Look.edge).frame(width: 5, height: 5)
                        }
                    }
                }
            }
            .frame(minWidth: 120, minHeight: 46)
            .contentShape(.rect)
        }
        .accessibilityLabel(card.title + ", kort \(at + 1) av \(cards.count)")
        .accessibilityHint("Ändra, ta bort eller fortsätt i Tolken")
    }

    private func mine(_ card: HandCard) -> some View {
        VStack(spacing: 18) {
            Text(note(card))
                .font(Look.sans(15, relativeTo: .subheadline))
                .foregroundStyle(Look.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 34)
            HStack(spacing: 22) {
                side("phone", "Ring", card.call)
                Button {
                    Haptics.tap()
                    if speaking { hush() } else { say(card) }
                } label: {
                    Glyph(kind: speaking ? .stop : .speaker, size: 25)
                        .foregroundStyle(Look.onInk)
                        .frame(width: 68, height: 68)
                        .background(Look.ink, in: .circle)
                }
                .buttonStyle(Press())
                .accessibilityLabel(speaking ? "Tyst" : "Läs upp kortet")
                side("map", "Visa på kartan", card.map)
            }
        }
        .padding(.bottom, 14)
    }

    /// De första gångerna står det hur man vänder kortet.
    private func note(_ card: HandCard) -> String {
        let hint = turns < 2 ? "Dra uppåt för att vända det mot den mittemot." : ""
        return [card.mean, hint].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @ViewBuilder private func side(_ symbol: String, _ label: String, _ link: URL?) -> some View {
        if let link {
            RoundButton(symbol: symbol, label: label) { UIApplication.shared.open(link) }
        } else {
            Color.clear.frame(width: 46, height: 46)
        }
    }

    private func say(_ card: HandCard) {
        mouth.say(card.speech, language: card.tongue?.locale ?? card.lang)
        speaking = true
    }

    private func hush() {
        mouth.stop()
        speaking = false
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 14) {
            Figure(mode: .idle, size: 92)
            Text("Räck över").font(Look.serif(38, .medium, relativeTo: .largeTitle)).foregroundStyle(Look.ink)
            Text("Här hamnar kort att visa för andra på deras språk: hotellet till taxin, en allergi till köket, en fråga till receptionen. De finns kvar även utan nät.")
                .font(Look.sans(17))
                .foregroundStyle(Look.muted)
                .fixedSize(horizontal: false, vertical: true)
            Pill(title: "Be Duet göra kort till resan", kind: .go) { store.askForCards() }.padding(.top, 10)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Det den andra läser.
private struct HandFace: View {
    let card: HandCard
    let speaking: Bool

    /// Utan namn och adress är det frågan som är kortet.
    private var alone: Bool { card.name.isEmpty && card.text.isEmpty }
    private var lead: String { card.name.isEmpty ? card.ask : card.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !card.name.isEmpty, !card.ask.isEmpty {
                Text(card.ask)
                    .font(Look.sans(25, relativeTo: .title2))
                    .foregroundStyle(Look.ink)
                    .minimumScaleFactor(0.7)
                    .padding(.bottom, 26)
            }
            Text(lead)
                .font(Look.serif(alone ? 52 : 56, .medium, relativeTo: .largeTitle))
                .tracking(-0.6)
                .lineSpacing(-2)
                .foregroundStyle(Look.ink)
                .minimumScaleFactor(0.42)
            HandLine(live: speaking)
                .padding(.vertical, 20)
            if !card.text.isEmpty {
                Text(card.text)
                    .font(Look.sans(29, .semibold, relativeTo: .title))
                    .foregroundStyle(Look.ink)
                    .minimumScaleFactor(0.55)
            }
        }
        .environment(\.locale, Locale(identifier: card.lang))
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Duets linje mellan raderna. När kortet läses upp går öglan över den.
struct HandLine: View {
    let live: Bool
    @State private var began = Date()
    @Environment(\.accessibilityReduceMotion) private var calm
    private static let pace: Double = 1.5

    var body: some View {
        TimelineView(.animation(paused: !live || calm)) { time in
            let gone: Double = time.date.timeIntervalSince(began) / Self.pace
            CurlLine(turn: live && !calm ? max(0, gone) : nil)
                .stroke(Look.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 104, height: 34)
        .onChange(of: live) { if live { began = Date() } }
        .accessibilityHidden(true)
    }
}

/// Korten som de ligger i samtalet: en liten bunt papper som delas ut när den är ny.
struct CardPile: View {
    let store: Store
    let message: Message
    @State private var out: Bool
    @Environment(\.cardSpace) private var space
    @Environment(\.accessibilityReduceMotion) private var calm

    private static let lean: [Double] = [-1.4, 3.6, -5.2]

    init(store: Store, message: Message) {
        self.store = store
        self.message = message
        _out = State(initialValue: !store.fresh.contains(message.row))
    }

    private var cards: [HandCard] { (message.data.kort ?? []).compactMap { id in store.cards.first { $0.id == id } } }

    var body: some View {
        let cards = self.cards
        if cards.isEmpty {
            Text("Kortet är borttaget.").font(Look.sans(15, relativeTo: .subheadline)).foregroundStyle(Look.faint).padding(.vertical, 6)
        } else {
            Button {
                Haptics.tap()
                store.show(.cards(first: cards[0].id, from: message.id))
            } label: { pile(cards) }
            .buttonStyle(Press(scale: 0.97))
            .accessibilityLabel((cards.count == 1 ? "Kort: " : "\(cards.count) kort: ") + cards.map(\.title).joined(separator: ", "))
            .accessibilityHint("Visar kortet stort")
            .onAppear { out = true }
        }
    }

    private func pile(_ cards: [HandCard]) -> some View {
        let shown = Array(cards.prefix(3).enumerated())
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                ForEach(shown.reversed(), id: \.element.id) { index, card in
                    paper(card, top: index == 0)
                        .rotationEffect(.degrees(out || calm ? Self.lean[index] : -24))
                        .offset(x: out || calm ? CGFloat(index) * 9 : -160, y: out || calm ? CGFloat(index) * -5 : 70)
                        .opacity(out ? 1 : 0)
                        .animation(.spring(response: 0.5, dampingFraction: 0.72).delay(Double(shown.count - 1 - index) * 0.11), value: out)
                }
            }
            .padding(.top, CGFloat(shown.count - 1) * 7 + 5)
            Text(cards.count == 1 ? cards[0].title : cards.map(\.title).joined(separator: ", "))
                .font(Look.sans(14, relativeTo: .footnote))
                .foregroundStyle(Look.muted)
                .lineLimit(1)
                .frame(maxWidth: 250, alignment: .leading)
                .padding(.leading, 4)
        }
        .padding(.leading, 6)
        .padding(.vertical, 6)
        .contentShape(.rect)
    }

    @ViewBuilder private func paper(_ card: HandCard, top: Bool) -> some View {
        let face = VStack(alignment: .leading, spacing: 6) {
            if !card.name.isEmpty, !card.ask.isEmpty {
                Text(card.ask).font(Look.sans(12.5, relativeTo: .footnote)).foregroundStyle(Look.muted).lineLimit(1)
            }
            Text(card.name.isEmpty ? card.ask : card.name)
                .font(Look.serif(22, .medium, relativeTo: .title3))
                .foregroundStyle(Look.ink)
                .lineLimit(card.name.isEmpty ? 3 : 2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                Text(card.text.replacingOccurrences(of: "\n", with: ", "))
                    .font(Look.sans(12.5, .medium, relativeTo: .footnote))
                    .foregroundStyle(Look.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Circle().fill(Look.accent).frame(width: 11, height: 11)
            }
        }
        .padding(16)
        .frame(width: 246, height: 152, alignment: .topLeading)
        .background(Look.card, in: .rect(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Look.ink.opacity(0.08), lineWidth: 1) }
        .shadow(color: Look.shade.opacity(0.09), radius: 9, y: 5)
        if top, let space { face.matchedTransitionSource(id: message.id, in: space) } else { face }
    }
}
