import SwiftUI

/// Duets egen ö. Den växer ut ur den riktiga när man trycker på åtgärdsknappen: datorn, tv:n och Duet bredvid.
/// Bilden på skärmen lyfts ut i en bubbla och kastas till den andra skärmen med en knyck. Ett svep ner öppnar Duet.
struct HomeIsland: View {
    typealias Place = HomeState.Place

    let store: Store
    @State private var home: HomeLink
    @State private var open = false
    @State private var shown = false
    @State private var leaving = false
    /// Duet har lämnat det svarta och är på väg över samtalet.
    @State private var landing = false
    @State private var pull: CGFloat = 0
    /// Skärmen som nyss tog emot bubblan.
    @State private var hit: Place?
    @State private var flight: Flight?
    /// 0 på skärmen, 1 svävar, 2 framme.
    @State private var travel = 0.0
    @State private var nudge = CGSize.zero
    @State private var hint = false
    @State private var tilt = Tilt()
    @State private var motion = FigureMotion()
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.scenePhase) private var phase
    /// Appens eget läge. Ön är alltid mörk, men Duet landar i samtalet.
    @Environment(\.colorScheme) private var scheme

    struct Flight: Equatable {
        let id = UUID()
        let from: Place
        let to: Place
        let image: UIImage?
        var sent = false
        /// Skärmen tänds bakom bubblan innan den försvinner, så att bilden aldrig blinkar till.
        var landed = false
    }
    private var aloft: Bool { flight != nil && flight?.landed != true }

    init(store: Store, backend: Backend) {
        self.store = store
        _home = State(initialValue: HomeLink(backend))
    }

    var body: some View {
        GeometryReader { area in
            let edges = area.safeAreaInsets
            let plan = Plan(width: area.size.width, height: area.size.height + edges.top + edges.bottom, top: edges.top, line: line != nil)
            ZStack(alignment: .topLeading) {
                Color.black
                    .opacity(open ? (flight == nil ? 0.74 - 0.3 * min(1, pull / 260) : 0.92) : 0)
                    .animation(.easeOut(duration: 0.45), value: flight == nil)
                    .contentShape(.rect)
                    .onTapGesture { if flight == nil { leave() } else { putBack() } }
                    .accessibilityHidden(true)
                panel(plan)
                figure(plan)
                if let flight { bubble(flight, plan) }
            }
            .frame(width: plan.width, height: plan.height, alignment: .topLeading)
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .simultaneousGesture(swipe)
        .onAppear(perform: enter)
        .onDisappear {
            home.stop()
            tilt.stop()
        }
        .onChange(of: phase) { if phase == .active { home.start() } else { home.stop() } }
        .onChange(of: store.islandPress) { primary() }
        .accessibilityAction(.escape) { leave() }
    }

    // MARK: Mått

    /// Allt ligger på bestämda platser, så att bubblan vet exakt varifrån och vart.
    struct Plan {
        let width: CGFloat
        let height: CGFloat
        let top: CGFloat
        let line: Bool

        private var scale: CGFloat { min(1.15, (width - 52) / 350) }
        var small: CGRect { CGRect(x: width / 2 - 63, y: max(8, top - 48), width: 126, height: 37) }
        var big: CGRect { CGRect(x: 8, y: 8, width: width - 16, height: top + 122 * scale + (line ? 40 : 4)) }
        func screen(_ place: Place) -> CGRect {
            place == .dator
                ? CGRect(x: 28, y: top + 14 * scale, width: 104 * scale, height: 60 * scale)
                : CGRect(x: 28 + 121 * scale, y: top + 6 * scale, width: 121 * scale, height: 68 * scale)
        }
        var captions: CGFloat { top + 103 * scale }
        var figure: CGFloat { 118 * scale }
        var figureCenter: CGPoint { CGPoint(x: width - 24 - 44 * scale, y: top + 52 * scale) }
        /// Figurens plats i toppen av samtalet.
        var homeCenter: CGPoint { CGPoint(x: width / 2, y: top + 36) }
        var hover: CGRect {
            let size: CGFloat = min(210, width * 0.52)
            return CGRect(x: width / 2 - size / 2, y: big.maxY + (height - big.maxY) * 0.4 - size / 2, width: size, height: size)
        }
    }

    // MARK: Panelen

    private func panel(_ plan: Plan) -> some View {
        let box = open ? plan.big : plan.small
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: open ? 46 : 18.5, style: .continuous)
                .fill(.black)
                .frame(width: box.width, height: box.height + pull * 0.45)
                .offset(x: box.minX, y: box.minY)
            ZStack(alignment: .topLeading) {
                device(.dator, plan)
                device(.tv, plan)
                if let line { row(line, plan) }
            }
            .disabled(pull > 0)
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || calm ? 1 : 0.6, anchor: .top)
            .blur(radius: shown || calm ? 0 : 9)
            .offset(y: pull * 0.18)
        }
        .animation(Look.spring, value: line?.text)
    }

    private struct Line {
        var symbol: String?
        let text: String
        var action: () -> Void = {}
    }

    /// Ett besked om det som händer, annars det viktigaste från Duet.
    private var line: Line? {
        if let note = home.note { return Line(text: note) }
        if home.lost { return Line(symbol: "wifi.slash", text: "Jag når inte servern") }
        guard let card = home.news, card.sort != "lugnt" else { return nil }
        let text = card.rubrik.isEmpty ? card.text : card.rubrik
        return Line(symbol: card.symbol, text: text.replacingOccurrences(of: "\n", with: " ")) {
            store.jump(card.trad)
            leave()
        }
    }

    private func row(_ line: Line, _ plan: Plan) -> some View {
        Button(action: line.action) {
            HStack(spacing: 8) {
                if let symbol = line.symbol { Image(systemName: symbol).foregroundStyle(Look.accentText) }
                Text(line.text).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(Look.sans(14.5, relativeTo: .subheadline))
            .foregroundStyle(Look.muted)
            .frame(width: plan.width - 64, height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(Press())
        .position(x: plan.width / 2, y: plan.big.maxY - 29)
        .transition(.opacity)
    }

    private func device(_ place: Place, _ plan: Plan) -> some View {
        let box = plan.screen(place)
        // Medan bilden är i bubblan är båda skärmarna tomma.
        let shows = !aloft && home.state.visar == place
        return Button { press(place) } label: {
            VStack(spacing: 0) {
                ScreenShape(place: place, picture: shows ? home.picture : nil, light: light(place), size: box.size)
                    .scaleEffect(hit == place ? 1.13 : 1)
                    .padding(.top, box.minY - plan.top)
                Spacer(minLength: 0)
                Text(caption(place))
                    .font(Look.sans(13.5, .medium, relativeTo: .footnote))
                    .foregroundStyle(shows ? Look.faint : Look.ink)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.opacity)
                    .frame(height: 20)
            }
            .frame(width: box.width, height: plan.captions + 10 - plan.top)
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.95))
        .offset(x: box.minX, y: plan.top)
        .animation(.easeOut(duration: 0.3), value: caption(place))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((place == .dator ? "Datorn. " : "Tv:n. ") + caption(place))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("skarm-" + place.rawValue)
        .accessibilityAction { press(place) }
    }

    private func light(_ place: Place) -> ScreenShape.Light {
        if home.waking.contains(place) { return .waking }
        if home.state.visar == place, !aloft { return .on }
        return home.state.ready(place) ? .ready : .asleep
    }

    private func caption(_ place: Place) -> String {
        let name = place == .dator ? "datorn" : "tv:n"
        if !home.known, !home.lost, !home.waking.contains(place) { return name.prefix(1).uppercased() + name.dropFirst() }
        if home.waking.contains(place) { return "Väcker " + name }
        // Medan bubblan svävar finns det bara ett ställe att ta vägen.
        if aloft, let flight { return flight.to == place ? "Kasta hit" : " " }
        if home.state.visar == place { return "Visar nu" }
        return home.state.ready(place) ? "Byt till " + name : "Väck " + name
    }

    // MARK: Duet

    private func figure(_ plan: Plan) -> some View {
        let spot = leaving ? plan.homeCenter : plan.figureCenter
        let size: CGFloat = leaving ? Greeting.small / plan.figure : 1
        let mode: Figure.Mode = !home.waking.isEmpty || flight?.sent == true ? .think : store.face
        return Figure(mode: mode, size: plan.figure, shared: motion, smooth: true)
            .contentShape(.circle)
            // Den lutar sig mot bubblan medan den svävar.
            .rotationEffect(.degrees(flight != nil && travel < 1.5 ? -9 : 0))
            .scaleEffect((shown || leaving || calm ? 1 : 0.2) * size)
            // I en tråd finns ingen figur i toppen att landa på.
            .opacity(leaving ? (store.here?.main == false ? 0 : 1) : (shown ? 1 : 0))
            .environment(\.colorScheme, landing ? scheme : .dark)
            .position(x: spot.x, y: spot.y + (leaving ? 0 : pull * 0.7))
            .onTapGesture { leave() }
            .accessibilityElement()
            .accessibilityLabel("Öppna Duet")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("ofigur")
            .accessibilityAction { leave() }
    }

    // MARK: Bubblan

    private func bubble(_ flight: Flight, _ plan: Plan) -> some View {
        let name = flight.to == .tv ? "tv:n" : "datorn"
        return ZStack(alignment: .topLeading) {
            FlyingBubble(travel: travel, nudge: nudge, image: flight.image, from: plan.screen(flight.from), hover: plan.hover,
                         to: plan.screen(flight.to), tilt: tilt, calm: calm)
                .gesture(throwing)
                .onTapGesture { toss() }
                .accessibilityElement()
                .accessibilityLabel("Bilden i en bubbla. Tryck för att kasta den till " + name)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("bubbla")
                .accessibilityAction { toss() }
            Text("Knyck telefonen mot " + name)
                .font(Look.serif(20, .medium, relativeTo: .title3))
                .foregroundStyle(Look.ink)
                .frame(width: plan.width)
                .position(x: plan.width / 2, y: plan.hover.maxY + 58)
                .opacity(hint ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    private var throwing: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in if flight?.sent == false { nudge = value.translation } }
            .onEnded { value in
                guard flight?.sent == false else { return }
                if hypot(value.velocity.width, value.velocity.height) > 450 || value.translation.height < -90 {
                    toss()
                } else {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) { nudge = .zero }
                }
            }
    }

    private func lift(to place: Place) {
        guard flight == nil, let from = home.state.visar, from != place else { return }
        nudge = .zero
        travel = 0
        let next = Flight(from: from, to: place, image: home.picture)
        flight = next
        Haptics.hold()
        Task {
            // Bubblan måste ha ritats på skärmen en gång innan den kan ge sig av därifrån.
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(.timingCurve(0.42, 0, 0.12, 1, duration: calm ? 0.25 : 0.72)) { travel = 1 }
            tilt.start { toss() }
            try? await Task.sleep(for: .milliseconds(850))
            guard flight?.id == next.id, flight?.sent == false else { return }
            Haptics.landed()
            withAnimation(.easeOut(duration: 0.4)) { hint = true }
        }
    }

    private func toss() {
        guard let now = flight, !now.sent, travel >= 1 else { return }
        flight?.sent = true
        tilt.stop()
        Haptics.hold()
        withAnimation(.easeOut(duration: 0.15)) { hint = false }
        withAnimation(.timingCurve(0.5, 0, 0.75, 0.55, duration: calm ? 0.25 : 0.52)) { travel = 2 }
        Task {
            async let moved = home.move(to: now.to)
            try? await Task.sleep(for: .milliseconds(calm ? 260 : 530))
            Haptics.yes()
            withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) { hit = now.to }
            let fine = await moved
            withAnimation(.spring(response: 0.42, dampingFraction: 0.42)) { hit = nil }
            guard flight?.id == now.id else { return }
            if fine {
                motion.pop = 1
                flight?.landed = true
                try? await Task.sleep(for: .milliseconds(420))
                guard flight?.id == now.id else { return }
                flight = nil
                travel = 0
            } else {
                Haptics.warning()
                await back(now, 0.7)
            }
        }
    }

    /// Tillbaka till skärmen den kom ifrån.
    private func back(_ now: Flight, _ seconds: Double) async {
        withAnimation(.timingCurve(0.42, 0, 0.12, 1, duration: seconds)) {
            travel = 0
            nudge = .zero
        }
        try? await Task.sleep(for: .seconds(seconds))
        if flight?.id == now.id { flight = nil }
    }

    private func putBack() {
        guard let now = flight, !now.sent else { return }
        tilt.stop()
        flight?.sent = true
        withAnimation(.easeOut(duration: 0.15)) { hint = false }
        Task { await back(now, 0.5) }
    }

    // MARK: Tryck och svep

    private func press(_ place: Place) {
        guard flight == nil else { return toss() }
        let state = home.state
        Haptics.tap()
        if state.visar == place {
            let other: Place = place == .tv ? .dator : .tv
            if state.ready(other) { lift(to: other) }
        } else if state.ready(place) {
            lift(to: place)
        } else if place == .tv, !state.dator.vaken, state.tv.mac == nil {
            home.say("Väck datorn först.")
        } else {
            home.wake(place)
        }
    }

    /// Åtgärdsknappen igen medan ön är framme: nästa steg, så att allt går att göra med en knapp.
    private func primary() {
        guard flight == nil else { return toss() }
        guard let now = home.state.visar else { return press(.dator) }
        press(now == .tv ? .dator : .tv)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in if flight == nil, !leaving { pull = max(0, value.translation.height) } }
            .onEnded { value in
                guard flight == nil, !leaving else { return }
                let far = value.predictedEndTranslation.height
                if value.translation.height > 100 || far > 260 || far < -120 {
                    leave()
                } else {
                    withAnimation(Look.spring) { pull = 0 }
                }
            }
    }

    private func enter() {
        home.start()
        withAnimation(calm ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.72)) { open = true }
        withAnimation(calm ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.7).delay(0.1)) { shown = true }
        Haptics.landed()
        if store.isDemo, ProcessInfo.processInfo.arguments.contains("film") { act() }
    }

    /// Duet hoppar ut ur ön och landar på sin plats i samtalet, och ön drar ihop sig bakom.
    private func leave() {
        guard !leaving else { return }
        Haptics.tap()
        withAnimation(.spring(response: 0.52, dampingFraction: 0.74)) { leaving = true }
        withAnimation(.easeIn(duration: 0.16)) { shown = false }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            open = false
            pull = 0
        }
        Task {
            try? await Task.sleep(for: .milliseconds(130))
            landing = true
            try? await Task.sleep(for: .milliseconds(430))
            Haptics.landed()
            store.island = false
        }
    }

    /// Byggets film: allt spelas upp av sig självt.
    private func act() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            press(.tv)
            try? await Task.sleep(for: .seconds(3.4))
            press(.tv)
            try? await Task.sleep(for: .seconds(2.6))
            toss()
            try? await Task.sleep(for: .seconds(2.6))
            leave()
        }
    }
}

// MARK: Skärmarna

/// En liten datorskärm eller tv, med det som faktiskt syns på den.
private struct ScreenShape: View {
    enum Light { case asleep, waking, ready, on }
    let place: HomeState.Place
    let picture: UIImage?
    let light: Light
    let size: CGSize
    @Environment(\.accessibilityReduceMotion) private var calm

    private var round: CGFloat { place == .dator ? 7 : 5 }

    var body: some View {
        ZStack {
            Color(white: light == .ready ? 0.17 : 0.075)
            if light == .on {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill().frame(width: size.width, height: size.height).transition(.opacity)
                } else {
                    LinearGradient(colors: [Color(white: 0.36), Color(white: 0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            if light == .waking { waking }
            if light == .asleep { lamp }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: round))
        .overlay { RoundedRectangle(cornerRadius: round).strokeBorder(.white.opacity(light == .asleep ? 0.2 : 0.42), lineWidth: 1.5) }
        .shadow(color: .white.opacity(light == .on ? 0.22 : 0), radius: 12)
        .animation(.easeOut(duration: 0.35), value: light)
        .overlay(alignment: .bottom) { stand.offset(y: 9) }
    }

    @ViewBuilder private var stand: some View {
        let color = Color.white.opacity(0.3)
        if place == .dator {
            VStack(spacing: 0) {
                Rectangle().fill(color).frame(width: 9, height: 6)
                Capsule().fill(color).frame(width: 32, height: 3)
            }
        } else {
            HStack {
                Capsule().fill(color).frame(width: 15, height: 3)
                Spacer()
                Capsule().fill(color).frame(width: 15, height: 3)
            }
            .frame(width: size.width * 0.72, height: 9, alignment: .top)
        }
    }

    /// Lampan på en skärm som sover andas långsamt.
    private var lamp: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: calm)) { time in
            let breath: Double = 0.5 + 0.5 * sin(time.date.timeIntervalSinceReferenceDate * 1.7)
            Circle().fill(Look.accent).frame(width: 4, height: 4).opacity(0.3 + 0.7 * breath)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 7)
    }

    /// Som en gammal bildskärm: en ljus linje som drar ut sig och blir bredare tills bilden kommer.
    private var waking: some View {
        TimelineView(.animation(paused: calm)) { time in
            let t: Double = calm ? 0.6 : (time.date.timeIntervalSinceReferenceDate / 1.3).truncatingRemainder(dividingBy: 1)
            let wide: Double = min(1, t * 2.2)
            let fade: Double = t < 0.7 ? 1 : max(0, 1 - (t - 0.7) / 0.3)
            let tall: Double = 1.5 + 5 * max(0, t - 0.45)
            Capsule()
                .fill(.white)
                .frame(width: max(2, size.width * 0.86 * wide), height: tall)
                .shadow(color: Look.accent, radius: 9)
                .opacity(fade)
        }
    }
}

// MARK: Bubblan i luften

/// Bilden dras ut ur skärmen, rundas till en bubbla, svävar och kastas i en båge in i den andra skärmen.
struct FlyingBubble: View, Animatable {
    var travel: Double
    var nudge: CGSize
    let image: UIImage?
    let from: CGRect
    let hover: CGRect
    let to: CGRect
    let tilt: Tilt
    let calm: Bool

    var animatableData: AnimatablePair<Double, CGSize.AnimatableData> {
        get { AnimatablePair(travel, nudge.animatableData) }
        set {
            travel = newValue.first
            nudge.animatableData = newValue.second
        }
    }

    struct Pose {
        var center: CGPoint
        var size: CGSize
        var round: CGFloat
        /// Hur långt den dras ut i färdriktningen.
        var stretch: Double
        var angle: Double
    }

    nonisolated static func pose(_ travel: Double, from: CGRect, hover: CGRect, to: CGRect) -> Pose {
        func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        let up = travel <= 1
        let t: CGFloat = min(1, max(0, up ? travel : travel - 1))
        let u: CGFloat = 1 - t
        let a = up ? from : hover
        let b = up ? hover : to
        // Bågen: lite åt sidan på väg ut, och en vid sväng på väg till den andra skärmen.
        let side: CGFloat = up ? -26 : (to.midX > hover.midX ? -120 : 120)
        let bendX: CGFloat = (a.midX + b.midX) / 2 + side
        let bendY: CGFloat = a.midY + (b.midY - a.midY) * (up ? 0.62 : 0.25)
        let x: CGFloat = u * u * a.midX + 2 * u * t * bendX + t * t * b.midX
        let y: CGFloat = u * u * a.midY + 2 * u * t * bendY + t * t * b.midY
        let dx: CGFloat = u * (bendX - a.midX) + t * (b.midX - bendX)
        let dy: CGFloat = u * (bendY - a.midY) + t * (b.midY - bendY)
        let size: CGSize
        let round: CGFloat
        if up {
            size = CGSize(width: mix(a.width, b.width, t), height: mix(a.height, b.height, t))
            round = mix(7, min(size.width, size.height) / 2, min(1, t * 1.35))
        } else {
            // Rund nästan hela vägen, och plattas ut mot skärmen precis när den landar.
            let land: CGFloat = max(0, (t - 0.84) / 0.16)
            let ball: CGFloat = mix(a.width, 42, min(1, t / 0.9))
            size = CGSize(width: mix(ball, b.width, land), height: mix(ball, b.height, land))
            round = mix(ball / 2, 5, land)
        }
        let stretch: Double = sin(Double.pi * Double(t)) * (up ? 0.22 : 0.42)
        return Pose(center: CGPoint(x: x, y: y), size: size, round: round, stretch: stretch, angle: atan2(Double(dy), Double(dx)))
    }

    var body: some View {
        let pose = Self.pose(travel, from: from, hover: hover, to: to)
        // Svävandet tonas ut så fort den är på väg någonstans.
        let free: Double = calm ? 0 : max(0, 1 - abs(travel - 1) * 2.5)
        let glass: Double = min(1, travel * 1.6) * (travel > 1.84 ? max(0, (2 - travel) / 0.16) : 1)
        TimelineView(.animation(paused: calm)) { time in
            let now = time.date.timeIntervalSinceReferenceDate
            let wobble: Double = 0.018 * sin(now * 3.1) * free
            let x: Double = (Double(nudge.width) + tilt.x * 70 + 5 * sin(now * 1.1)) * free
            let y: Double = (Double(nudge.height) - tilt.y * 60 + 8 * sin(now * 1.6)) * free
            ball(pose, glass)
                .scaleEffect(x: 1 + wobble, y: 1 - wobble)
                .position(x: pose.center.x + x, y: pose.center.y + y)
        }
    }

    private func ball(_ pose: Pose, _ glass: Double) -> some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: pose.size.width, height: pose.size.height)
            } else {
                LinearGradient(colors: [Color(white: 0.5), Color(white: 0.24)], startPoint: .top, endPoint: .bottom)
            }
            shine(pose.size.width).opacity(glass)
        }
        // Bilden ska stå rätt upp även när bubblan dras ut snett.
        .frame(width: pose.size.width, height: pose.size.height)
        .clipShape(.rect(cornerRadius: pose.round))
        .overlay { rim(pose.round).opacity(glass) }
        .shadow(color: Look.accent.opacity(0.35 * glass), radius: 34, y: 12)
        .contentShape(.rect(cornerRadius: pose.round))
        .rotationEffect(.radians(-pose.angle))
        .scaleEffect(x: 1 + pose.stretch, y: 1 - pose.stretch * 0.6)
        .rotationEffect(.radians(pose.angle))
    }

    private func shine(_ wide: CGFloat) -> some View {
        ZStack {
            RadialGradient(colors: [.clear, .clear, .black.opacity(0.5)], center: .center, startRadius: 0, endRadius: wide * 0.56)
            Ellipse()
                .fill(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                .frame(width: wide * 0.5, height: wide * 0.24)
                .blur(radius: wide * 0.025)
                .offset(x: -wide * 0.13, y: -wide * 0.32)
            Circle()
                .fill(.white.opacity(0.5))
                .frame(width: wide * 0.05, height: wide * 0.05)
                .blur(radius: 1.5)
                .offset(x: wide * 0.27, y: wide * 0.29)
        }
    }

    private func rim(_ round: CGFloat) -> some View {
        let colors: [Color] = [.white.opacity(0.85), Look.accent.opacity(0.7), .white.opacity(0.15), Look.blue.opacity(0.8), .white.opacity(0.85)]
        return RoundedRectangle(cornerRadius: round)
            .strokeBorder(AngularGradient(colors: colors, center: .center, angle: .degrees(220)), lineWidth: 2)
    }
}
