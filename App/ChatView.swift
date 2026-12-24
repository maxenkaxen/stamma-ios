import Combine
import QuickLook
import SwiftUI

/// Samtalet med menyn bakom. Man drar undan samtalet för att se trådarna.
struct RootView: View {
    @Bindable var store: Store
    @GestureState(resetTransaction: Transaction(animation: Look.glide)) private var pull: CGFloat = 0
    /// Sidan följer med fingret, så knappen under det skulle annars räkna svepet som ett tryck.
    @GestureState private var pulling = false
    @State private var held: HeldBubble?

    var body: some View {
        GeometryReader { area in
            let reach = max(1, min(area.size.width * 0.84, 344))
            let offset = min(reach, max(0, (store.menuOpen ? reach : 0) + pull))
            ZStack(alignment: .topLeading) {
                Look.menu.ignoresSafeArea()
                MenuView(store: store)
                    .frame(width: reach)
                    .offset(x: -26 * (1 - offset / reach))
                    .opacity(offset > 0 ? 1 : 0)
                    .allowsHitTesting(store.menuOpen)
                    .accessibilityHidden(!store.menuOpen)
                ChatPage(store: store, held: $held)
                    .disabled(pulling)
                    .modifier(PushedPage(offset: offset, open: store.menuOpen, edges: area.safeAreaInsets) { close() })
            }
            .simultaneousGesture(drag)
            .animation(Look.glide, value: store.menuOpen)
        }
        .onAppear { if !store.isDemo { Pace.opened() } }
        .overlay { if let held { HoldMenu(store: store, held: held) { self.held = nil } } }
        .onChange(of: store.at) { held = nil }
        .overlay(alignment: .top) { bannerView }
        .overlay { if store.island, let backend = store.backend { HomeIsland(store: store, backend: backend) } }
        .animation(Look.spring, value: store.banner?.id)
        .sheet(item: $store.sheet, onDismiss: { store.closed() }) { sheet in SheetView(store: store, sheet: sheet) }
        .fullScreenCover(isPresented: watching) {
            if let id = store.watching { MachineView(store: store, thread: id) }
        }
        .fullScreenCover(isPresented: $store.talking) { TalkView(store: store) }
        .modifier(Showing(store: store))
        .modifier(Interpreting(store: store))
        .modifier(Looking(store: store))
        .modifier(Calling(store: store))
    }

    @ViewBuilder private var bannerView: some View {
        if let thread = store.banner {
            Banner(thread: thread) { store.go(thread.id) } close: { store.banner = nil }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var watching: Binding<Bool> {
        Binding(get: { store.watching != nil }, set: { if !$0 { store.watching = nil } })
    }

    private func close() { store.menuOpen = false }

    /// Från vänsterkanten när menyn är stängd, var som helst när den är öppen.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($pull) { value, distance, _ in
                guard store.menuOpen || value.startLocation.x < 34 else { return }
                guard distance != 0 || abs(value.translation.width) > abs(value.translation.height) else { return }
                if store.here?.main == true || store.menuOpen { distance = value.translation.width }
            }
            .updating($pulling) { value, on, _ in
                guard store.menuOpen || value.startLocation.x < 34 else { return }
                if abs(value.translation.width) > abs(value.translation.height) { on = true }
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let far = value.predictedEndTranslation.width
                let fromEdge = value.startLocation.x < 34
                let open = store.menuOpen
                withAnimation(Look.glide) {
                    if open {
                        if far < -70 { store.menuOpen = false }
                    } else if fromEdge, far > 90 {
                        if store.here?.main == true { store.menuOpen = true } else { store.go(ChatThread.mainID) }
                    }
                }
            }
    }
}

/// Filer, bilder och stor text som ligger över samtalet.
private struct Showing: ViewModifier {
    @Bindable var store: Store

    func body(content: Content) -> some View {
        content
            .quickLookPreview($store.peeking, in: store.peeks)
            .onChange(of: store.peeking) { if store.peeking == nil { store.closePeek() } }
            .fullScreenCover(isPresented: Binding(get: { store.big != nil }, set: { if !$0 { store.big = nil } })) {
                BigText(lines: store.big ?? []) { store.big = nil }
            }
    }
}

private struct PushedPage: ViewModifier {
    let offset: CGFloat
    let open: Bool
    let edges: EdgeInsets
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!open)
            .accessibilityHidden(open)
            .clipShape(WholeScreen(edges: edges, radius: offset > 0 ? 38 : 0))
            .shadow(color: Look.shade.opacity(offset > 0 ? 0.14 : 0), radius: 26, y: 12)
            .overlay {
                if open {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture(perform: close)
                        .accessibilityLabel("Stäng menyn")
                        .accessibilityAddTraits(.isButton)
                }
            }
            .offset(x: offset)
    }
}

/// Sidan med rundade hörn ända ut i skärmens kanter, fast innehållet håller sig innanför dem.
private struct WholeScreen: Shape {
    let edges: EdgeInsets
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let full = CGRect(x: rect.minX - edges.leading, y: rect.minY - edges.top,
                          width: rect.width + edges.leading + edges.trailing, height: rect.height + edges.top + edges.bottom)
        return Path(roundedRect: full, cornerRadius: max(0, radius))
    }
}

struct ChatPage: View {
    @Bindable var store: Store
    @Binding var held: HeldBubble?
    @State private var motion = FigureMotion()
    @State private var veil = true

    /// Något annat ligger över eller tar plats, så då är hälsningen över.
    private var covered: Bool {
        store.menuOpen || store.talking || store.interpreting || store.looking || store.sheet != nil || store.watching != nil || !store.draft.empty
            || store.draft.reply != nil || held != nil
    }

    var body: some View {
        ChatList(store: store, held: $held)
            .id(store.at)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.35)) { $0.opacity(store.greeting && veil ? 0 : 1) }
            .overlay {
                // Ett tryck hoppar över hälsningen. Ytan finns bara så länge den pågår.
                if store.greeting { Color.clear.contentShape(.rect).onTapGesture { store.greeting = false } }
            }
            .safeAreaBar(edge: .top, spacing: 0) { TopBar(store: store, motion: motion) }
            .safeAreaBar(edge: .bottom, spacing: 0) { Composer(store: store) }
            .background(Look.page.ignoresSafeArea())
            .overlay(alignment: .top) { offline }
            .overlay(alignment: .bottom) { toast }
            .overlay { if store.greeting { Greeting(store: store, mode: store.face, motion: motion, veil: $veil) } }
            .onChange(of: store.greeting) {
                if !store.greeting {
                    motion.stopGreeting()
                    veil = true
                }
            }
            .onChange(of: store.greeting && covered, initial: true) { if store.greeting && covered { store.greeting = false } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in store.greeting = false }
            .animation(Look.spring, value: store.toast)
            .animation(Look.spring, value: store.offline)
            .animation(.easeOut(duration: 0.22), value: store.at)
    }

    @ViewBuilder private var offline: some View {
        if store.offline {
            Text("Ingen kontakt. Det du skriver skickas sen.")
                .font(Look.sans(13.5, relativeTo: .footnote))
                .foregroundStyle(Look.muted)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 92)
                .transition(.opacity)
        }
    }

    @ViewBuilder private var toast: some View {
        if let text = store.toast {
            HStack(spacing: 14) {
                Text(text).multilineTextAlignment(.center).padding(.vertical, 11)
                if let undo = store.undo {
                    Button("Ångra") {
                        Haptics.tap()
                        undo()
                    }
                    .fontWeight(.semibold)
                    .frame(minHeight: 44)
                }
            }
                .font(Look.sans(14.5, relativeTo: .subheadline))
                .foregroundStyle(Look.onInk)
                .padding(.horizontal, 18)
                .background(Look.ink, in: .rect(cornerRadius: 22))
                .padding(.horizontal, 30)
                .padding(.bottom, 84)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

// MARK: Listan

private struct ChatList: View {
    @Bindable var store: Store
    @Binding var held: HeldBubble?
    @State private var place = ScrollPosition(edge: .bottom)
    @State private var far = false
    /// Först ritas bara det som syns, så att tråden öppnas direkt. Resten kommer strax efter.
    @State private var whole = false
    private static let first = 22
    /// Man har börjat bläddra själv. Då flyttas inget åt en.
    @State private var touched = false

    @ViewBuilder var body: some View {
        if Trial.off("lasare") { list(nil) } else { ScrollViewReader { list($0) } }
    }

    private func list(_ reader: ScrollViewProxy?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if whole, store.hasOlder.contains(store.at) { olderButton }
                rows
                if store.parted.contains(store.at) { newerButton }
                if waiting { Quill().padding(.top, 14).transition(.opacity) }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 15)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        // Medan man läser en sida får den växa neråt utan att texten flyttar sig.
        .modifier(TrialSize(anchor: morning == nil ? .bottom : .top))
        .scrollPosition($place)
        .modifier(TrialPhase { touched = true })
        .scrollDismissesKeyboard(.interactively)
        // Samtidigt med annat, så att länkar, kort och knappar fungerar som vanligt.
        .modifier(TrialTap { store.tappedAway += 1 })
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { area in
            area.contentSize.height - area.visibleRect.maxY > 320
        } action: { _, now in
            far = now
        }
        .task {
            // Inte mitt i hälsningen, för då skulle figuren hacka.
            try? await Task.sleep(for: .milliseconds(store.greeting ? 1500 : 400))
            whole = true
        }
        .onChange(of: store.spot) { if let row = store.spot { find(row) } }
        // Dagens morgonsida läser man uppifrån.
        .onChange(of: morning, initial: true) {
            touched = false
            read(reader)
        }
        .onChange(of: whole) { read(reader) }
        .onChange(of: store.sent) { withAnimation(Look.glide) { place.scrollTo(edge: .bottom) } }
        .overlay { if store.list?.isEmpty == true { empty.allowsHitTesting(false) } }
        .overlay(alignment: .bottomTrailing) { down }
        .animation(Look.spring, value: far)
    }

    @ViewBuilder private var rows: some View {
        let list = store.list ?? []
        let start = whole ? 0 : max(0, list.count - Self.first)
        ForEach(Array(list.enumerated())[start...], id: \.element.row) { index, message in
            let before = index > 0 ? list[index - 1] : nil
            // Bara raden som ändras ritas om, även när ett svar växer fram ord för ord.
            MessageRow(store: store, message: message, before: before, held: $held).equatable()
        }
    }

    /// Bilderna får sin höjd först när de har kommit. Tills dess hålls sidan kvar vid rubriken.
    private func read(_ reader: ScrollViewProxy?) {
        guard let page = morning, !touched else { return }
        place.scrollTo(id: page, anchor: .top)
        Task {
            // `place` hoppar över en plats den redan tror sig ha. Det gör inte läsaren.
            for wait in [30, 60, 200, 400, 700] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard morning == page, !touched else { return }
                reader?.scrollTo(page, anchor: .top)
            }
        }
    }

    private func find(_ row: String) {
        guard !whole else { return withAnimation(Look.glide) { place.scrollTo(id: row, anchor: .center) } }
        whole = true
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation(Look.glide) { place.scrollTo(id: row, anchor: .center) }
        }
    }

    /// Raden med dagens morgonsida, så länge inget har hänt efter den.
    private var morning: String? {
        guard let list = store.list, let index = list.lastIndex(where: { $0.sort == .brief || $0.sort == .kvall }) else { return nil }
        let page = list[index]
        guard Calendar.current.isDateInToday(Clock.date(page.at)), list[(index + 1)...].allSatisfy({ $0.sort == .suggest }) else { return nil }
        return page.row
    }

    /// Prickarna och fjädern, tills första ordet kommer.
    private var waiting: Bool {
        guard store.here?.busy == true, let last = store.list?.last else { return false }
        return last.mine || (last.streaming && last.text.isEmpty) || last.state == "retried" || (last.sort == .approve && last.state != nil)
    }

    private var olderButton: some View {
        Button("Visa äldre") {
            Task { if let row = await store.older() { place.scrollTo(id: row, anchor: .top) } }
        }
        .font(Look.sans(14, .medium, relativeTo: .subheadline))
        .foregroundStyle(Look.muted)
        .frame(maxWidth: .infinity, minHeight: 44)
    }

    /// Efter en sökträff långt bak: resten av samtalet är inte hämtat.
    private var newerButton: some View {
        Button("Till det senaste") {
            Task {
                await store.catchUp()
                place.scrollTo(edge: .bottom)
            }
        }
        .font(Look.sans(14, .medium, relativeTo: .subheadline))
        .foregroundStyle(Look.muted)
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.top, 10)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text(store.here?.main == true ? "Hej!" : "Ny tråd")
                .font(Look.serif(27, .medium, relativeTo: .title))
                .foregroundStyle(Look.ink)
            Text("Skriv vad du vill få gjort. Jag döper tråden åt dig när jag vet vad den handlar om.")
                .font(Look.sans(16, relativeTo: .body))
                .foregroundStyle(Look.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 280)
    }

    @ViewBuilder private var down: some View {
        if far {
            RoundButton(symbol: "arrow.down", label: "Till senaste", size: 42) {
                withAnimation(Look.glide) { place.scrollTo(edge: .bottom) }
            }
            .padding(.trailing, 14)
            .padding(.bottom, 10)
            .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
    }
}

// MARK: Toppen

private struct TopBar: View {
    @Bindable var store: Store
    let motion: FigureMotion

    var body: some View {
        let main = store.here?.main ?? true
        ZStack(alignment: .top) {
            // I Allt sveper man fram menyn, där även inställningarna finns.
            if !main {
                RoundButton(symbol: "chevron.left", label: "Tillbaka till Allt") { store.go(ChatThread.mainID) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 9)
            }
            if Phone.shared.live, !Phone.shared.big { CallButton().frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 9) }
            if main { MainFace(store: store, motion: motion) } else { ThreadName(store: store).padding(.horizontal, 52).padding(.top, 7) }
        }
        .padding(.horizontal, 15)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}

extension Store {
    /// Vad figuren gör i toppen just nu.
    var face: Figure.Mode {
        if here?.busy == true { return .think }
        return settings.night?.on == true && Calendar.current.component(.hour, from: Date()) < 6 ? .sleep : .idle
    }
}

private struct MainFace: View {
    let store: Store
    let motion: FigureMotion

    var body: some View {
        let busy = store.here?.busy == true
        let asleep = store.face == .sleep
        VStack(spacing: -7) {
            Button {
                Haptics.tap()
                store.talking = true
            } label: {
                // Under hälsningen, och när ön är framme, är den stora figuren den enda.
                ZStack { if !store.greeting, !store.island { Figure(mode: store.face, size: Greeting.small, shared: motion, wear: store.figur) } }
                    .frame(width: 64, height: 64)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Prata med Duet")
            .accessibilityIdentifier("figur")
            .accessibilityValue(news)
            .accessibilityAction(named: "Öppna menyn") { store.menuOpen = true }
            .accessibilityAction(named: "Inställningar") { store.sheet = .settings }
            // Puttar man på hatten glider den ner över solen.
            .overlay(alignment: .top) {
                if store.figur != nil, !store.greeting {
                    Color.clear.frame(width: 44, height: 24).contentShape(.rect)
                        .onTapGesture {
                            Haptics.tap()
                            motion.poke()
                        }
                        .accessibilityHidden(true)
                }
            }
            if busy {
                Text(store.here?.status ?? "Tänker")
                    .font(Look.sans(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(Look.muted)
                    .lineLimit(1)
                    .modifier(Shine())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
            } else if asleep {
                Text("Sover")
                    .font(Look.sans(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(Look.faint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
            }
        }
        .frame(maxWidth: 230)
        .animation(Look.spring, value: busy)
    }

    private var news: String {
        if store.elsewhere == 0 { return "" }
        return store.elsewhere == 1 ? "1 tråd med nytt" : "\(store.elsewhere) trådar med nytt"
    }
}

private struct ThreadName: View {
    let store: Store

    var body: some View {
        let thread = store.here
        Button { store.sheet = .thread } label: {
            HStack(spacing: 8) {
                Figure(mode: thread?.busy == true ? .think : .idle, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(thread?.title ?? "")
                        .font(Look.sans(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Look.ink)
                    if let sub {
                        Text(sub.text)
                            .font(Look.sans(12.5, relativeTo: .caption))
                            .foregroundStyle(sub.color)
                    }
                }
                .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.faint)
            }
            .padding(.leading, 5)
            .padding(.trailing, 15)
            .frame(minHeight: 50)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(maxWidth: 240)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Visar mer om tråden")
    }

    private var sub: (text: String, color: Color)? {
        guard let thread = store.here else { return nil }
        if thread.needs { return (thread.ask, Look.amber) }
        if thread.busy { return (thread.status ?? "Tänker", Look.blue) }
        return nil
    }
}

/// Glider ner när en annan tråd är klar eller behöver dig.
private struct Banner: View {
    let thread: ChatThread
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Figure(mode: .idle, size: 38)
                    .frame(width: 42, height: 42)
                    .background(Look.card, in: .rect(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 1) {
                    Text(thread.title)
                        .font(Look.sans(15, .semibold, relativeTo: .subheadline))
                    Text(thread.needs ? thread.ask : thread.last)
                        .font(Look.sans(15, relativeTo: .subheadline))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .foregroundStyle(Look.ink)
                Spacer(minLength: 0)
            }
            .padding(12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 25))
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .simultaneousGesture(DragGesture(minimumDistance: 8).onEnded { if $0.translation.height < -10 { close() } })
    }
}

/// Tillfälligt: vad i listan som tar trycket.
enum Trial {
    static let list: Set<String> = {
        let words = ProcessInfo.processInfo.arguments
        guard let at = words.firstIndex(of: "-utan"), at + 1 < words.count else { return [] }
        return Set(words[at + 1].split(separator: ",").map(String.init))
    }()
    static func off(_ name: String) -> Bool { list.contains(name) }
}

struct TrialSize: ViewModifier {
    let anchor: UnitPoint
    func body(content: Content) -> some View {
        if Trial.off("storlek") { content } else { content.defaultScrollAnchor(anchor, for: .sizeChanges) }
    }
}

struct TrialPhase: ViewModifier {
    let done: () -> Void
    func body(content: Content) -> some View {
        if Trial.off("fas") { content } else { content.onScrollPhaseChange { _, now in if now == .interacting { done() } } }
    }
}

struct TrialTap: ViewModifier {
    let done: () -> Void
    func body(content: Content) -> some View {
        if Trial.off("vanligt") { content.gesture(TapAway(done: done)) } else { content.simultaneousGesture(TapGesture().onEnded { done() }) }
    }
}

struct TrialFinger: ViewModifier {
    let name: String
    let finger: FingerDrag
    func body(content: Content) -> some View {
        if Trial.off(name) { content } else { content.gesture(finger) }
    }
}

/// Ett tryck var som helst i listan. Det tar inget från knapparna, korten och länkarna under fingret.
struct TapAway: UIGestureRecognizerRepresentable {
    let done: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator
        return tap
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { done() }
    }
}
