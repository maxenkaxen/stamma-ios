import AVKit
import PhotosUI
import SwiftUI
import UIKit

/// Visa Duet något. Man tar en bild, öglan sveper över hela skärmen medan han tittar,
/// drar ihop sig till figuren och fjädern skriver svaret under.
struct LensView: View {
    @Bindable var store: Store
    @State private var lens = Lens()
    @State private var step = Step.aiming
    @State private var shot: Shot?
    @State private var thread = ChatThread.mainID
    @State private var row: String?
    @State private var began = Date()
    @State private var landing: Date?
    /// Öglan har blivit figuren på bildens kant.
    @State private var settled = false
    @State private var asking = true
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
    /// Så stor del av skärmen bilden tar när svaret kommer.
    private static let share: CGFloat = 0.36

    var body: some View {
        GeometryReader { outer in
            let safe = outer.safeAreaInsets
            GeometryReader { inner in stage(inner.size, safe) }.ignoresSafeArea()
        }
        .background { Color.black.ignoresSafeArea() }
        .statusBarHidden(step != .answered)
        .onCameraCaptureEvent { event in if event.phase == .ended { shoot() } }
        .task { await lens.start() }
        .task {
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation(.easeOut(duration: 0.7)) { asking = false }
        }
        .onChange(of: picked) { load() }
        .onChange(of: ready) { if ready { land() } }
        .onChange(of: store.sheet) { leave(for: store.sheet) }
        .onChange(of: store.at) { store.looking = false }
        .onChange(of: store.watching) { if store.watching != nil { store.looking = false } }
        .onDisappear {
            work?.cancel()
            lens.stop()
        }
    }

    private func stage(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        ZStack(alignment: .top) {
            Look.page.opacity(step == .answered ? 1 : 0)
            // Fjädern börjar skriva när figuren har landat.
            if settled { answer(size, safe) }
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
        .frame(width: small ? size.width - 32 : size.width, height: small ? size.height * Self.share : size.height)
        .clipShape(.rect(cornerRadius: small ? 30 : 48))
        .padding(.top, small ? safe.top + 6 : 0)
        .animation(.easeOut(duration: 0.3), value: lens.phase)
        .accessibilityLabel(shot == nil ? "Kameran" : "Bilden du tog")
    }

    private func photo(_ image: UIImage) -> some View {
        Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped().allowsHitTesting(false)
    }

    // MARK: Öglan

    private func age(_ now: Date) -> Double { calm ? 1.3 : max(0, now.timeIntervalSince(began)) }

    private func home(_ size: CGSize, _ safe: EdgeInsets) -> CGPoint {
        CGPoint(x: size.width / 2, y: safe.top + 6 + size.height * Self.share)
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
        guard let row, let index = talk.lastIndex(where: { $0.row == row }) else { return [] }
        return talk[(index + 1)...].filter { !$0.mine }
    }
    private var ready: Bool { step == .looking && replies.contains { $0.sort != .text || !$0.text.isEmpty } }

    private func answer(_ size: CGSize, _ safe: EdgeInsets) -> some View {
        let rows = replies
        let mine = talk.last { $0.row == row }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.row) { index, message in
                    MessageRow(store: store, message: message, before: index > 0 ? rows[index - 1] : mine, held: $held)
                }
            }
            .padding(.horizontal, 15)
            .padding(.top, 30)
            .padding(.bottom, safe.bottom + 96)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .padding(.top, safe.top + 6 + size.height * Self.share)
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
        .padding(.bottom, max(safe.bottom, 16) + 8)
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
        HStack(spacing: 12) {
            Button {
                Haptics.tap()
                store.looking = false
                store.writing = true
            } label: {
                Text("Fråga mer")
                    .font(Look.sans(17))
                    .foregroundStyle(Look.muted)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.leading, 19)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
            Button { again() } label: {
                Figure(mode: .idle, size: 78).frame(width: 52, height: 52).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Ta en ny bild")
        }
        .padding(.horizontal, 24)
        .transition(.move(edge: .bottom).combined(with: .opacity))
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
            row = store.present(small, in: thread)
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(Look.spring) { late = true }
        }
    }

    private func fail(_ words: String) {
        store.say(words)
        again()
    }

    /// Svaret har börjat komma. Öglan får alltid svepa färdigt första varvet.
    private func land() {
        work = Task {
            let left = 1.5 - Date().timeIntervalSince(began)
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            guard !Task.isCancelled, step == .looking else { return }
            lens.stop()
            // Figuren tar över öglan där den är, så att bytet inte syns.
            motion.take(over: Sweep.turn(age(Date()) + Sweep.gathering))
            landing = Date()
            withAnimation(.spring(response: 0.62, dampingFraction: 0.86)) { step = .answered }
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
            row = nil
            landing = nil
            settled = false
        }
        Task { await lens.start() }
    }

    /// Ett kort i svaret öppnar något. Det kan inte visas förrän kameran har stängts.
    private func leave(for sheet: Store.Sheet?) {
        guard let sheet, store.looking else { return }
        store.sheet = nil
        store.looking = false
        Task {
            try? await Task.sleep(for: .milliseconds(550))
            store.sheet = sheet
        }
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
    static let gathering = 0.72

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
        content.fullScreenCover(isPresented: $store.looking) { LensView(store: store) }
    }
}
