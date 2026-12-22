import SwiftUI

/// Samtalet med menyn bakom. Man drar undan samtalet för att se trådarna.
struct RootView: View {
    @Bindable var store: Store
    @GestureState(resetTransaction: Transaction(animation: Look.glide)) private var pull: CGFloat = 0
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
                    .modifier(PushedPage(offset: offset, open: store.menuOpen, edges: area.safeAreaInsets) { close() })
            }
            .simultaneousGesture(drag)
            .animation(Look.glide, value: store.menuOpen)
        }
        .overlay { if let held { HoldMenu(store: store, held: held) { self.held = nil } } }
        .onChange(of: store.at) { held = nil }
        .overlay(alignment: .top) { bannerView }
        .animation(Look.spring, value: store.banner?.id)
        .sheet(item: $store.sheet) { sheet in SheetView(store: store, sheet: sheet) }
        .fullScreenCover(isPresented: watching) {
            if let id = store.watching { MachineView(store: store, thread: id) }
        }
        .fullScreenCover(isPresented: $store.talking) { TalkView(store: store) }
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

    var body: some View {
        ChatList(store: store, held: $held)
            .id(store.at)
            .transition(.opacity)
            .safeAreaBar(edge: .top, spacing: 0) { TopBar(store: store) }
            .safeAreaBar(edge: .bottom, spacing: 0) { Composer(store: store) }
            .background(Look.page.ignoresSafeArea())
            .overlay(alignment: .top) { offline }
            .overlay(alignment: .bottom) { toast }
            .animation(Look.spring, value: store.toast)
            .animation(Look.spring, value: store.offline)
            .animation(.easeOut(duration: 0.22), value: store.at)
    }

    @ViewBuilder private var offline: some View {
        if store.offline {
            Text("Söker kontakt med servern")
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
            Text(text)
                .font(Look.sans(14.5, relativeTo: .subheadline))
                .foregroundStyle(Look.onInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(Look.ink, in: .rect(cornerRadius: 20))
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.hasOlder.contains(store.at) { olderButton }
                rows
                if waiting { WaitDots().padding(.top, 18) }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 15)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition($place)
        .scrollDismissesKeyboard(.interactively)
        // Samtidigt med annat, så att länkar, kort och knappar fungerar som vanligt.
        .simultaneousGesture(TapGesture().onEnded { store.tappedAway += 1 })
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { area in
            area.contentSize.height - area.visibleRect.maxY > 320
        } action: { _, now in
            far = now
        }
        .onChange(of: store.spot) { if let row = store.spot { withAnimation(Look.glide) { place.scrollTo(id: row, anchor: .center) } } }
        .onChange(of: store.sent) { withAnimation(Look.glide) { place.scrollTo(edge: .bottom) } }
        .overlay { if store.list?.isEmpty == true { empty.allowsHitTesting(false) } }
        .overlay(alignment: .bottomTrailing) { down }
        .animation(Look.spring, value: far)
    }

    @ViewBuilder private var rows: some View {
        let list = store.list ?? []
        ForEach(Array(list.enumerated()), id: \.element.row) { index, message in
            let before = index > 0 ? list[index - 1] : nil
            let next = index + 1 < list.count ? list[index + 1] : nil
            MessageRow(store: store, message: message, before: before, tail: message.mine && next?.mine != true, held: $held)
        }
    }

    /// Tre prickar tills första ordet kommer.
    private var waiting: Bool {
        guard store.here?.busy == true, let last = store.list?.last else { return false }
        return last.mine || last.state == "retried" || (last.sort == .approve && last.state != nil)
    }

    private var olderButton: some View {
        Button("Visa äldre") {
            Task { if let row = await store.older() { place.scrollTo(id: row, anchor: .top) } }
        }
        .font(Look.sans(14, .medium, relativeTo: .subheadline))
        .foregroundStyle(Look.muted)
        .frame(maxWidth: .infinity, minHeight: 44)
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

struct WaitDots: View {
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: calm)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                dot(now, 0)
                dot(now, 1)
                dot(now, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(Look.bubble, in: .rect(cornerRadius: 19))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Duet skriver")
    }

    private func dot(_ now: Double, _ index: Double) -> some View {
        let t = (now - index * 0.15).truncatingRemainder(dividingBy: 1.2) / 1.2
        let lift = t < 0.6 ? sin(t / 0.6 * Double.pi) : 0
        return Circle()
            .fill(Color(red: 0.643, green: 0.639, blue: 0.616))
            .frame(width: 7, height: 7)
            .opacity(0.5 + 0.5 * lift)
            .offset(y: -4 * lift)
    }
}

// MARK: Toppen

private struct TopBar: View {
    @Bindable var store: Store

    var body: some View {
        let main = store.here?.main ?? true
        ZStack(alignment: .top) {
            // I Allt sveper man fram menyn, där även inställningarna finns.
            if !main {
                HStack(alignment: .top) {
                    RoundButton(symbol: "chevron.left", label: "Tillbaka till Allt") { store.go(ChatThread.mainID) }
                    Spacer()
                    RoundButton(symbol: "ellipsis", label: "Mer om tråden") { store.sheet = .thread }
                }
                .padding(.top, 9)
            }
            if main { MainFace(store: store) } else { ThreadName(store: store).padding(.top, 7) }
        }
        .padding(.horizontal, 15)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}

private struct MainFace: View {
    let store: Store

    var body: some View {
        let busy = store.here?.busy == true
        let asleep = !busy && store.settings.night?.on == true && Calendar.current.component(.hour, from: Date()) < 6
        VStack(spacing: -7) {
            Button {
                Haptics.tap()
                store.talking = true
            } label: {
                Figure(mode: busy ? .think : asleep ? .sleep : .idle, size: 62)
                    .frame(width: 64, height: 64)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .overlay(alignment: .topTrailing) { badge.allowsHitTesting(false) }
            .accessibilityLabel("Prata med Duet")
            .accessibilityIdentifier("figur")
            .accessibilityValue(news)
            .accessibilityAction(named: "Öppna menyn") { store.menuOpen = true }
            .accessibilityAction(named: "Inställningar") { store.sheet = .settings }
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
        .animation(Look.spring, value: store.elsewhere)
    }

    @ViewBuilder private var badge: some View {
        if store.elsewhere > 0 {
            Text("\(store.elsewhere)")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(minWidth: 19, minHeight: 19)
                .background(Look.accent, in: .capsule)
                .overlay { Capsule().strokeBorder(Look.page, lineWidth: 2) }
                .offset(x: 6, y: -5)
                .transition(.scale)
                .accessibilityHidden(true)
        }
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
                    Text(sub.text)
                        .font(Look.sans(12.5, relativeTo: .caption))
                        .foregroundStyle(sub.color)
                }
                .lineLimit(1)
            }
            .padding(.leading, 5)
            .padding(.trailing, 18)
            .frame(minHeight: 50)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(maxWidth: 240)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Visar mer om tråden")
    }

    private var sub: (text: String, color: Color) {
        guard let thread = store.here else { return ("", Look.muted) }
        if thread.needs { return ("Behöver dig", Look.amber) }
        if thread.busy { return (thread.status ?? "Tänker", Look.blue) }
        return ("Tråd", Look.muted)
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
                    Text(thread.needs ? "Behöver dig: " + thread.last : thread.last)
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
