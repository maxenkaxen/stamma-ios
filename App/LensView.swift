import AVKit
import PhotosUI
import SwiftUI
import UIKit

/// Visa Duet något. Man tar en bild, öglan sveper över hela skärmen medan han tittar,
/// drar ihop sig till figuren och fjädern skriver svaret under. Sedan kan man trycka i bilden och fråga vidare om den.
struct LensView: View {
    @Bindable var store: Store
    @State private var lens = Lens()
    @State private var step: Step
    @State private var shot: Shot?
    /// Raderna som telefonen har läst i bilden.
    @State private var lines: [TextLine] = []
    @State private var thread = ChatThread.mainID
    /// Meddelandet med bilden, och den senaste frågan om den.
    @State private var photoRow: String?
    @State private var row: String?
    /// Från samtalet: svaret man öppnade, när bilden ligger längre bak än det som är hämtat.
    @State private var source: Message?
    @State private var began = Date()
    @State private var landing: Date?
    /// Öglan har blivit figuren på bildens kant.
    @State private var settled: Bool
    @State private var asking = true
    @State private var basket = Basket()
    /// Raden man tryckte på senast, när det inte finns något att beställa.
    @State private var told: Spot?
    @State private var showing: [String]?
    @State private var words = ""
    @State private var keyboard: CGFloat = 0
    @State private var dictation = Dictation()
    @FocusState private var typing: Bool
    @State private var ring: Ring?
    @State private var picked: PhotosPickerItem?
    @State private var held: HeldBubble?
    @State private var motion = FigureMotion()
    @State private var work: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.colorScheme) private var scheme
    /// Det har tagit en stund, så då berättar han vad han gör.
    @State private var late = false

    private enum Step { case aiming, looking, answered }
    private struct Ring: Equatable { let id = UUID(); let place: CGPoint }

    init(store: Store) {
        self.store = store
        // Från samtalet: bilden och svaret står redan där.
        _step = State(initialValue: store.pointed == nil ? .aiming : .answered)
        _settled = State(initialValue: store.pointed != nil)
    }

    /// Så stor del av skärmen bilden tar när svaret kommer. Pekar han i den blir den större.
    private var share: CGFloat { pointing.spots.isEmpty || keyboard > 0 ? 0.36 : 0.5 }

    // Delad i två, så att Xcode hinner typkontrollera den.
    private var whole: some View {
        GeometryReader { outer in
            let safe = outer.safeAreaInsets
            GeometryReader { inner in stage(inner.size, safe) }.ignoresSafeArea()
        }
        // Tangentbordet mäts för sig, så att bilden inte hoppar.
        .ignoresSafeArea(.keyboard)
        .background { Color.black.ignoresSafeArea() }
        .statusBarHidden(step != .answered)
        .onCameraCaptureEvent { event in if event.phase == .ended { shoot() } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen: CGFloat = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }.first ?? frame.maxY
            withAnimation(Look.glide) { keyboard = max(0, screen - frame.minY) }
        }
        .fullScreenCover(isPresented: Binding(get: { showing != nil }, set: { if !$0 { showing = nil } })) {
            BigText(lines: showing ?? []) { showing = nil }
        }
    }

    var body: some View {
        whole
        .task { if let message = store.pointed { await open(message) } else { await lens.start() } }
        .task {
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation(.easeOut(duration: 0.7)) { asking = false }
        }
        .task(id: shot.map { ObjectIdentifier($0.upright) }) {
            lines = []
            // Först när öglan är igång, så att den inte hackar.
            try? await Task.sleep(for: .milliseconds(350))
            if let shot, !Task.isCancelled { lines = await Aim.lines(shot.upright) }
        }
        .onChange(of: picked) { load() }
        .onChange(of: ready) { if ready { land() } }
        .onChange(of: store.sheet) { leave(for: store.sheet) }
        .onChange(of: store.at) { store.looking = false }
        .onChange(of: store.watching) { if store.watching != nil { store.looking = false } }
        .onDisappear {
            work?.cancel()
            dictation.stop()
            lens.stop()
            store.pointed = nil
        }
    }

    private func stage(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        ZStack(alignment: .top) {
            Look.page.opacity(step == .answered ? 1 : 0)
            // Svaret börjar skrivas medan öglan drar ihop sig, så att man aldrig väntar på en rörelse.
            if step == .answered { answer(size, safe) }
            picture(size, safe)
            if step != .aiming, !settled { ink(size, safe) }
            if settled { badge.position(home(size, safe)) }
            chrome(size, safe)
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: Bilden

    private func picture(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        let small = step == .answered
        let looking = step == .looking
        return ZStack {
            if !small, lens.phase == .ready {
                Finder(core: lens.core, frozen: looking) { ring = Ring(place: $0) }
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { lens.core.pinch($0.magnification, done: false) }
                        .onEnded { lens.core.pinch($0.magnification, done: true) })
                    .transition(.opacity)
            } else if !small, lens.phase == .missing, store.isDemo, let sample = Lens.sample { photo(sample) }
            if let ring, step == .aiming { FocusRing().position(ring.place).id(ring.id).allowsHitTesting(false) }
            if let shot { photo(shot.shown).saturation(looking ? 0.6 : 1).transition(.opacity) }
            if small, let shot, !pointing.spots.isEmpty {
                PointedPicture(image: shot.upright, pointing: pointing, basket: basket, lines: lines) { choose($0) }.transition(.opacity)
            }
            Color.black.opacity(looking ? 0.46 : 0).allowsHitTesting(false)
            // Det öglan passerar lyses upp.
            if looking, let shot {
                TimelineView(.animation(paused: calm)) { time in
                    photo(shot.shown).mask {
                        Canvas { context, area in
                            context.addFilter(.blur(radius: 26))
                            let line = Sweep.line(in: area, at: age(time.date), gather: 0, home: .zero)
                            context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 130, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { if small { caption } }
        .frame(width: small ? size.width - 32 : size.width, height: small ? size.height * share : size.height)
        .clipShape(.rect(cornerRadius: small ? 30 : 48))
        .padding(.top, small ? safe.top + 6 : 0)
        .animation(.easeOut(duration: 0.3), value: lens.phase)
        .animation(Look.glide, value: pointing.spots.isEmpty)
        .accessibilityElement(children: pointing.spots.isEmpty ? .ignore : .contain)
        .accessibilityLabel(shot == nil ? "Kameran" : "Bilden du tog")
    }

    /// Vad det är man tryckte på.
    @ViewBuilder private var caption: some View {
        if let told {
            Text(told.story)
                .font(Look.sans(15, .medium, relativeTo: .callout))
                .foregroundStyle(Look.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 18)
                .padding(.bottom, 40)
                .id(told.name)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
    }

    private func photo(_ image: UIImage) -> some View {
        Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped().allowsHitTesting(false)
    }

    // MARK: Öglan

    private func age(_ now: Date) -> Double { calm ? 1.3 : max(0, now.timeIntervalSince(began)) }

    private func home(_ size: CGSize, _ safe: EdgeInsets) -> CGPoint {
        CGPoint(x: size.width / 2, y: safe.top + 6 + size.height * share)
    }

    private func ink(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        let home = home(size, safe)
        return TimelineView(.animation(paused: calm && landing == nil)) { time in
            let gather = landing.map { time.date.timeIntervalSince($0) / Sweep.gathering } ?? 0
            Canvas { context, area in Sweep.paint(in: context, area: area, at: age(time.date), gather: gather, home: home) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var badge: some View {
        Figure(mode: store.threads[thread]?.busy == true ? .think : .idle, size: Sweep.badge, shared: motion)
            .frame(width: 64, height: 64)
            .glassEffect(.regular, in: .circle)
            .allowsHitTesting(false)
    }

    // MARK: Svaret

    private var talk: [Message] { store.messages[thread] ?? [] }
    private var replies: [Message] {
        guard let row, let index = talk.lastIndex(where: { $0.row == row }) else { return row == nil ? [source].compactMap { $0 } : [] }
        return talk[(index + 1)...].prefix { !$0.mine }.filter { $0.data.samtal == nil && $0.sort != .kvall && $0.sort != .brief }
    }
    private var ready: Bool { step == .looking && replies.contains { $0.sort != .text || !$0.text.isEmpty } }
    /// Det man frågar om: bilden, eller svaret som pekar i den.
    private var photo: Message? { photoRow.flatMap { row in talk.last { $0.row == row } } ?? source }
    private var pointing: Pointing {
        guard let photo else { return Pointing() }
        let after = talk.lastIndex { $0.row == photo.row }.map { Array(talk[($0 + 1)...]) } ?? talk
        return Pointing((photo.mine ? [] : [photo]) + after.filter { !$0.mine }, in: photo.data.images ?? photo.data.bild.map { [$0] })
    }

    private func answer(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        let mine = talk.last { $0.row == row }
        // Frågar man vidare syns frågan. Första gången är bilden frågan.
        let rows = (row == photoRow ? [] : [mine].compactMap { $0 }) + replies
        let panel: CGFloat = pointing.order == nil || basket.items.isEmpty ? 0 : 176
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.row) { index, message in
                    MessageRow(store: store, message: message, before: index > 0 ? rows[index - 1] : mine, held: $held)
                }
                if replies.isEmpty, store.threads[thread]?.busy == true { Quill().padding(.top, 14) }
            }
            .padding(.horizontal, 15)
            .padding(.top, 34)
            .padding(.bottom, max(safe.bottom, keyboard) + 96 + panel)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: pointing.spots) { basket.follow(pointing.spots) }
        .id(row)
        .padding(.top, safe.top + 6 + size.height * share)
        .transition(.opacity)
    }

    // MARK: Knapparna

    private func chrome(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            round(.cross, "Stäng kameran", icon: 15) { store.looking = false }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 28)
                .padding(.top, safe.top + 18)
            if step == .aiming, asking {
                Text("Vad tittar vi på?")
                    .font(Look.serif(30, .medium, relativeTo: .title))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 12)
                    .padding(.top, 26)
                    .transition(.opacity.combined(with: .offset(y: -10)))
            }
            Spacer(minLength: 0)
            switch step {
            case .aiming: aiming
            case .looking: note
            case .answered: after
            }
        }
        .padding(.bottom, keyboard > 0 ? keyboard + 8 : max(safe.bottom, 16) + 8)
        // Över kameran är glaset mörkt. När svaret står på sidan följer det appens läge igen.
        .environment(\.colorScheme, step == .answered ? scheme : .dark)
    }

    @ViewBuilder private var aiming: some View {
        if lens.phase == .denied {
            VStack(spacing: 14) {
                Text("Duet får inte använda kameran än.").font(Look.sans(17)).foregroundStyle(.white)
                Pill(title: "Öppna Inställningar", wide: false) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            .frame(maxHeight: .infinity)
        }
        HStack {
            PhotosPicker(selection: $picked, matching: .images) {
                Glyph(kind: .pictures, size: 21).foregroundStyle(Look.ink).frame(width: 52, height: 52).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Välj en bild")
            Spacer()
            Button { shoot() } label: {
                Figure(mode: .idle, size: 142, smooth: true).frame(width: 92, height: 92).contentShape(.circle)
            }
            .buttonStyle(Press(scale: 0.88))
            .glassEffect(.regular.interactive(), in: .circle)
            .disabled(lens.phase == .starting || lens.phase == .denied)
            .accessibilityLabel("Ta bilden")
            .accessibilityIdentifier("avtryckare")
            Spacer()
            round(.light, lens.lit ? "Släck lampan" : "Tänd lampan", icon: 21, full: lens.lit) { lens.light() }
        }
        .padding(.horizontal, 44)
        .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
    }

    /// Syns bara när det tar tid eller när något är i vägen.
    @ViewBuilder private var note: some View {
        let words = row.flatMap { store.journey($0) }.map { journey -> String in
            switch journey {
            case .waiting: "Jag tittar så fort du har nät"
            case .refused(let why): why
            }
        } ?? (late ? store.threads[thread]?.status : nil)
        if let words, shot != nil {
            Text(words)
                .font(Look.sans(14.5, .medium, relativeTo: .footnote))
                .foregroundStyle(Look.ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity)
        }
    }

    private var after: some View {
        VStack(spacing: 10) {
            if let order = pointing.order, !basket.items.isEmpty, keyboard == 0 {
                OrderPanel(order: order, basket: basket) { spot, step in
                    withAnimation(Look.spring) { basket.change(spot, by: step) }
                } show: {
                    showing = [basket.sentence(order)]
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(alignment: .bottom, spacing: 10) {
                question
                if keyboard == 0, !dictation.on {
                    Button { again() } label: {
                        Figure(mode: .idle, size: 78).frame(width: 52, height: 52).contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Ta en ny bild")
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, 16)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Samma fält som i samtalet, men frågan gäller bilden.
    private var question: some View {
        let empty = words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let role: MorphKey.Role = dictation.on || empty ? .mic : .send
        return HStack(alignment: .bottom, spacing: 0) {
            TextField("Fråga om bilden", text: $words, prompt: Text("Fråga om bilden").foregroundStyle(Look.muted), axis: .vertical)
                .font(Look.sans(17))
                .foregroundStyle(Look.ink)
                .tint(Look.accent)
                .lineLimit(1...4)
                .focused($typing)
                .padding(.vertical, 11)
                .padding(.leading, 15)
                .frame(minHeight: 44)
                .accessibilityIdentifier("fraga")
            Button {
                Haptics.tap()
                if role == .send { ask() } else { dictate() }
            } label: { MorphKey(role: role, listening: dictation.on) }
                .buttonStyle(Press(scale: 0.88))
                .accessibilityLabel(role == .send ? "Skicka" : dictation.on ? "Sluta diktera" : "Diktera")
                .accessibilityIdentifier("skicka-fraga")
        }
        .padding(4)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .animation(MorphKey.motion, value: role)
    }

    private func round(_ kind: GlyphShape.Kind, _ label: String, icon: CGFloat, full: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Glyph(kind: kind, size: icon, full: full)
                .foregroundStyle(full ? Look.accent : Look.ink)
                .frame(width: kind == .cross ? 44 : 52, height: kind == .cross ? 44 : 52)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    // MARK: Peka och fråga vidare

    private func choose(_ spot: Spot) {
        Haptics.tap()
        typing = false
        withAnimation(Look.spring) {
            if pointing.order != nil, spot.namn != nil {
                basket.change(spot, by: 1)
                told = spot
            } else { told = told == spot ? nil : spot }
        }
    }

    private func dictate() {
        if dictation.on { return dictation.stop() }
        let start = words
        store.ready(camera: true)
        dictation.start { heard in words = (start.isEmpty ? "" : start + " ") + heard } problem: { store.say($0) }
    }

    private func ask() {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let photo else { return }
        guard photo.id != photo.clientId else { return store.say("Bilden är på väg. Fråga om en liten stund.") }
        dictation.stop()
        words = ""
        typing = false
        withAnimation(Look.glide) {
            told = nil
            row = store.ask(text, about: photo, in: thread)
        }
    }

    /// Ett svar i samtalet som pekar i en bild.
    private func open(_ message: Message) async {
        thread = message.threadId
        let before = talk.prefix { $0.row != message.row }
        let pictures = before.last { $0.mine && $0.data.images?.contains(message.data.bild ?? "") == true }
        photoRow = pictures?.row
        row = pictures == nil ? nil : before.last { $0.mine }?.row
        source = pictures ?? message
        guard let path = message.data.bild, let data = await store.fetch(path), let image = UIImage(data: data) else {
            store.looking = false
            return store.say("Bilden finns inte kvar i samtalet.")
        }
        withAnimation(.easeOut(duration: 0.2)) { shot = Shot(image) }
    }

    // MARK: Gången

    private func shoot() {
        guard step == .aiming, lens.phase == .ready || (lens.phase == .missing && store.isDemo) else { return }
        look { await lens.shoot() }
    }

    private func load() {
        guard let item = picked else { return }
        picked = nil
        guard step == .aiming else { return }
        look {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return nil }
            return Shot(image)
        }
    }

    private func look(_ take: @escaping @MainActor () async -> Shot?) {
        Haptics.yes()
        began = Date()
        landing = nil
        settled = false
        late = false
        thread = store.at
        withAnimation(.easeOut(duration: 0.3)) { step = .looking }
        work?.cancel()
        work = Task {
            let taken = await take()
            guard !Task.isCancelled else { return }
            guard let taken else { return fail("Den bilden gick inte att ta. Försök igen.") }
            withAnimation(.easeOut(duration: 0.25)) { shot = taken }
            let upright = taken.upright
            let small = await Task.detached(priority: .userInitiated) { Composer.shrink(upright).map { Blob($0) } }.value
            guard !Task.isCancelled else { return }
            guard let small else { return fail("Den bilden går inte att läsa.") }
            photoRow = store.present(small, in: thread)
            row = photoRow
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(Look.spring) { late = true }
        }
    }

    private func fail(_ words: String) {
        store.say(words)
        again()
    }

    /// Svaret har börjat komma. Öglan får bara svepa fram över bilden en gång innan den ger plats.
    private func land() {
        work = Task {
            Pace.add(.bild, since: began)
            let left = (calm ? 0 : 0.62) - Date().timeIntervalSince(began)
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            guard !Task.isCancelled, step == .looking else { return }
            lens.stop()
            // Figuren tar över öglan där den är, så att bytet inte syns.
            motion.take(over: Sweep.turn(age(Date()) + Sweep.gathering))
            landing = Date()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { step = .answered }
            try? await Task.sleep(for: .seconds(Sweep.gathering))
            guard !Task.isCancelled else { return }
            Haptics.landed()
            settled = true
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    private func again() {
        Haptics.tap()
        work?.cancel()
        withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) {
            step = .aiming
            shot = nil
            photoRow = nil
            row = nil
            source = nil
            landing = nil
            settled = false
            told = nil
            basket = Basket()
        }
        dictation.stop()
        typing = false
        words = ""
        store.pointed = nil
        Task { await lens.start() }
    }

    /// Ett kort i svaret öppnar något. Det kan inte visas förrän kameran har stängts.
    private func leave(for sheet: Store.Sheet?) {
        guard let sheet, store.looking else { return }
        store.sheet = nil
        store.afterClosing = { store.sheet = sheet }
        store.looking = false
    }
}

/// En cirkel som ritas där man trycker.
private struct FocusRing: View {
    @State private var drawn = false
    @State private var gone = false

    var body: some View {
        Circle()
            .trim(from: 0, to: drawn ? 1 : 0)
            .stroke(Look.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .frame(width: 68, height: 68)
            .scaleEffect(drawn ? 1 : 1.3)
            .opacity(gone ? 0 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 0.35)) { drawn = true }
                withAnimation(.easeIn(duration: 0.3).delay(0.9)) { gone = true }
            }
    }
}

/// Figurens linje, fast över hela skärmen. Med `gather` 0–1 dras den ihop till figuren.
enum Sweep {
    static let badge: CGFloat = 62
    static let gathering = 0.55

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t: Double = clamp((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }

    static func turn(_ t: Double) -> Double { 0.1 + t * 0.36 }

    static func line(in area: CGSize, at t: Double, gather: Double, home: CGPoint) -> Path {
        let k: Double = smooth(0, 1, gather)
        let width = Double(area.width)
        let height = Double(area.height)
        let small = Double(badge) / 2
        let r: Double = mix(width * 0.86, small, k)
        let half: Double = mix(width * 0.6, small * 0.74, k)
        let tall: Double = mix(1.5, 1, k)
        // Linjen vandrar långsamt upp och ner, så att hela bilden blir sedd.
        let drift: Double = height * (0.52 + 0.13 * sin(t * 0.95 + 0.4))
        let x: Double = mix(width / 2, Double(home.x), k)
        let y: Double = mix(drift, Double(home.y), k)
        // Första varvet ritas den fram från vänster.
        let rush: Double = 1 - clamp(t / 0.62)
        let reach: Double = half * (1 - 2 * rush * rush)
        let round = turn(t)
        var path = Path()
        for i in 0...150 {
            let u: Double = half * (Double(i) / 75 - 1)
            if u > reach { break }
            let place = Curl.point(u, r: r, half: half, turn: round)
            let lift: Double = (Double(place.y) - r * 0.17) * tall + r * 0.17 * k
            let point = CGPoint(x: x + Double(place.x), y: y + lift)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    static func paint(in context: GraphicsContext, area: CGSize, at t: Double, gather: Double, home: CGPoint) {
        let k: Double = smooth(0, 1, gather)
        let path = line(in: area, at: t, gather: gather, home: home)
        func pen(_ width: Double) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        if gather > 0 {
            // Solen går upp på bildens kant.
            let small = Double(badge) / 2
            disc(in: context, at: home, radius: small * 1.03 * smooth(0.3, 0.9, gather), color: Look.page.opacity(0.92))
            disc(in: context, at: home, radius: small * 0.32 * smooth(0.42, 1, gather), color: Look.accent)
        }
        var glow = context
        glow.opacity = 0.75 * (1 - k)
        glow.addFilter(.blur(radius: 9))
        glow.stroke(path, with: .color(Color(red: 1, green: 0.54, blue: 0.36)), style: pen(20))
        context.stroke(path, with: .color(Color(red: 0.92, green: 0.525, blue: 0.38).mix(with: Look.ink, by: smooth(0.6, 1, gather))), style: pen(mix(8.5, 2.5, k)))
        var core = context
        core.opacity = 1 - smooth(0, 0.35, gather)
        core.stroke(path, with: .color(Color(red: 1, green: 0.89, blue: 0.84)), style: pen(2.4))
    }

    private static func disc(in context: GraphicsContext, at place: CGPoint, radius: Double, color: Color) {
        guard radius > 0 else { return }
        context.fill(Path(ellipseIn: CGRect(x: Double(place.x) - radius, y: Double(place.y) - radius, width: radius * 2, height: radius * 2)), with: .color(color))
    }
}

struct Looking: ViewModifier {
    @Bindable var store: Store

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $store.looking, onDismiss: { store.closed() }) { LensView(store: store) }
    }
}
