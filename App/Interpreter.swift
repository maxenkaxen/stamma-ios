import AVFoundation
import SwiftUI
import Translation
import UIKit

/// Ett språk som tolken kan, med de få ord som den andra behöver se.
struct Tongue: Identifiable, Equatable {
    /// Samma kod som på servern.
    let id: String
    let locale: String
    let name: String
    let own: String
    let speak: String
    let listening: String

    static let swedish = Tongue(id: "sv", locale: "sv-SE", name: "svenska", own: "Svenska", speak: "Tryck och prata", listening: "Jag lyssnar")
    static let all: [Tongue] = [
        Tongue(id: "vi", locale: "vi-VN", name: "vietnamesiska", own: "Tiếng Việt", speak: "Chạm để nói", listening: "Đang nghe"),
        Tongue(id: "en", locale: "en-US", name: "engelska", own: "English", speak: "Tap to speak", listening: "Listening"),
        Tongue(id: "th", locale: "th-TH", name: "thailändska", own: "ไทย", speak: "แตะเพื่อพูด", listening: "กำลังฟัง"),
        Tongue(id: "zh", locale: "zh-CN", name: "kinesiska", own: "中文", speak: "点按说话", listening: "正在听"),
        Tongue(id: "ja", locale: "ja-JP", name: "japanska", own: "日本語", speak: "タップして話す", listening: "聞いています"),
        Tongue(id: "ko", locale: "ko-KR", name: "koreanska", own: "한국어", speak: "탭하여 말하기", listening: "듣는 중"),
        Tongue(id: "id", locale: "id-ID", name: "indonesiska", own: "Bahasa Indonesia", speak: "Ketuk untuk bicara", listening: "Mendengarkan"),
        Tongue(id: "fr", locale: "fr-FR", name: "franska", own: "Français", speak: "Touchez pour parler", listening: "J’écoute"),
        Tongue(id: "de", locale: "de-DE", name: "tyska", own: "Deutsch", speak: "Zum Sprechen tippen", listening: "Ich höre zu"),
        Tongue(id: "es", locale: "es-ES", name: "spanska", own: "Español", speak: "Toca para hablar", listening: "Escuchando"),
        Tongue(id: "it", locale: "it-IT", name: "italienska", own: "Italiano", speak: "Tocca per parlare", listening: "In ascolto"),
        Tongue(id: "pt", locale: "pt-PT", name: "portugisiska", own: "Português", speak: "Toque para falar", listening: "A ouvir"),
    ]
    static let key = "tolkens-sprak"
    static var chosen: Tongue {
        let id = UserDefaults.standard.string(forKey: key)
        return all.first { $0.id == id } ?? all[0]
    }
}

/// Apples egen översättning i telefonen, för när nätet är borta. Den är sämre än Duet men bättre än ingenting.
@MainActor
enum PocketTranslator {
    static func status(_ tongue: Tongue) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: Locale.Language(identifier: Tongue.swedish.id), to: Locale.Language(identifier: tongue.id))
    }

    static func translate(_ text: String, from: String, to: String) async -> String? {
        let source = Locale.Language(identifier: from), target = Locale.Language(identifier: to)
        guard await LanguageAvailability().status(from: source, to: target) == .installed else { return nil }
        return try? await TranslationSession(installedSource: source, target: target).translate(text).targetText
    }
}

/// Ett samtal mellan två personer med telefonen emellan sig. Var och en har sin halva.
@MainActor @Observable
final class Interpreter {
    enum Side {
        case me, them
        var other: Side { self == .me ? .them : .me }
    }
    enum Mode: Equatable { case idle, starting(Side), listening(Side), translating(Side), speaking(Side) }
    struct Line: Identifiable, Equatable {
        let id = UUID()
        let from: Side
        let said: String
        let told: String
        let tongue: Tongue
        func text(for side: Side) -> String { side == from ? said : told }
    }
    struct Unsent: Equatable {
        let text: String
        let from: Side
    }

    private(set) var mode = Mode.idle
    private(set) var lines: [Line] = []
    private(set) var note: String?
    /// Det som inte gick fram, så att man slipper säga det igen.
    private(set) var unsent: Unsent?
    /// Orden som är på väg genom figuren.
    private(set) var carried = ""
    var tongue = Tongue.chosen {
        didSet { UserDefaults.standard.set(tongue.id, forKey: Tongue.key) }
    }
    @ObservationIgnored let ear = Ear()
    @ObservationIgnored let mouth = Mouth()
    @ObservationIgnored private let backend: Backend
    /// Utan mikrofon och röst, för provläget och testerna.
    @ObservationIgnored private let quiet: Bool
    @ObservationIgnored private let talk = "tolk-" + UUID().uuidString
    @ObservationIgnored private var round: Task<Void, Never>?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var holding = false
    /// Språket kan laddas ner för att tolka utan nät.
    private(set) var offersDownload = false

    init(_ backend: Backend, quiet: Bool = false) {
        self.backend = backend
        self.quiet = quiet
    }

    var level: Double {
        switch mode {
        case .listening: ear.level.value
        case .speaking: quiet ? 0.5 : mouth.level
        default: 0.12
        }
    }
    var working: Bool { if case .translating = mode { true } else { false } }

    /// Claude startas i förväg, så att den första repliken också går fort.
    func open() {
        Task { [backend, talk] in await backend.interpreter(talk, on: true) }
    }

    func close() {
        halt()
        Task { [backend, talk] in await backend.interpreter(talk, on: false) }
    }

    /// Lägger man ifrån sig telefonen ska den inte lyssna.
    func halt() {
        round?.cancel()
        mouth.stop()
        ear.stop()
        carried = ""
        mode = .idle
    }

    /// Fingret på knappen. Svarar om det här trycket började lyssna.
    func press(_ side: Side) -> Bool {
        switch mode {
        case .translating: return false
        case .listening(side):
            closing = true
            return false
        case .starting(side):
            halt()
            return false
        default: break
        }
        round?.cancel()
        mouth.stop()
        note = nil
        unsent = nil
        closing = false
        holding = true
        mode = .starting(side)
        Haptics.tap()
        round = Task { await listen(to: side) }
        return true
    }

    /// Höll man inne knappen är man klar när man släpper. Ett kort tryck lyssnar tills det blir tyst.
    func release(afterHolding: Bool) {
        holding = false
        if afterHolding { closing = true }
    }

    func say(_ text: String, from side: Side = .me) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !working else { return }
        round?.cancel()
        mouth.stop()
        ear.stop()
        note = nil
        unsent = nil
        carried = String(clean.prefix(2000))
        mode = .translating(side)
        round = Task { await carry(carried, from: side) }
    }

    func again() {
        guard let unsent else { return }
        say(unsent.text, from: unsent.from)
    }

    /// Läser upp det senaste som den sidan fick höra.
    func hearAgain(_ side: Side) {
        guard mode == .idle || mode == .speaking(side), let line = lines.last(where: { $0.from != side }) else { return }
        round?.cancel()
        mouth.stop()
        round = Task { await tell(line, to: side) }
    }

    func checkDownload() async {
        let tongue = tongue
        let offers = quiet ? !offersDownload : await PocketTranslator.status(tongue) == .supported
        if tongue == self.tongue { offersDownload = offers }
    }

    /// Duet i första hand. Dröjer svaret, eller är nätet borta, får telefonen göra det.
    private func translate(_ said: String, from: String, to: String) async throws -> (text: String, own: Bool) {
        let backend = backend, talk = talk, quiet = quiet
        return try await withThrowingTaskGroup(of: (Result<String, Error>?, Bool).self) { group in
            group.addTask { @MainActor in
                do { return (.success(try await backend.translate(talk, to: to, said)), false) } catch { return (.failure(error), false) }
            }
            group.addTask { @MainActor in
                do { try await Task.sleep(for: .seconds(6)) } catch { return (nil, true) }
                guard !quiet, let text = await PocketTranslator.translate(said, from: from, to: to) else { return (nil, true) }
                return (.success(text), true)
            }
            defer { group.cancelAll() }
            while let (result, own) = try await group.next() {
                switch result {
                case .success(let text)?: return (text, own)
                case .failure(let error)?:
                    if !quiet, !Task.isCancelled, let text = await PocketTranslator.translate(said, from: from, to: to) { return (text, true) }
                    throw error
                case nil: continue
                }
            }
            throw ServerError.unreachable
        }
    }

    private func rest(_ text: String? = nil) {
        ear.stop()
        carried = ""
        note = text
        mode = .idle
    }

    private func listen(to side: Side) async {
        if quiet { return await pretend(side) }
        do { try await ear.start(talkback: true, language: side == .me ? Tongue.swedish.locale : tongue.locale) } catch is CancellationError { return } catch {
            guard !Task.isCancelled else { return }
            return rest((error as? LocalizedError)?.errorDescription)
        }
        guard !Task.isCancelled else { return }
        mode = .listening(side)
        let start = ProcessInfo.processInfo.systemUptime
        var silence = TurnSilence()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let text = ear.text
            let done = silence.ready(text, level: ear.level.value, at: elapsed) && !holding
            guard done || closing || ear.ended || elapsed > (text.isEmpty ? 15 : 55) else { continue }
            let said = await ear.finish()
            guard !Task.isCancelled else { return }
            guard !said.isEmpty else { return rest("Jag hörde inget. Prova igen lite närmare telefonen.") }
            return await carry(said, from: side)
        }
    }

    private func carry(_ said: String, from side: Side) async {
        carried = said
        mode = .translating(side)
        let tongue = tongue
        do {
            let (from, to) = side == .me ? (Tongue.swedish.id, tongue.id) : (tongue.id, Tongue.swedish.id)
            let told = try await translate(said, from: from, to: to)
            guard !Task.isCancelled else { return }
            carried = ""
            let line = Line(from: side, said: said, told: told.text, tongue: tongue)
            lines.append(line)
            await tell(line, to: side.other)
            if told.own, !Task.isCancelled { note = "Dåligt nät, så telefonen översatte själv." }
        } catch {
            guard !Task.isCancelled else { return }
            unsent = Unsent(text: said, from: side)
            rest((error as? LocalizedError)?.errorDescription ?? "Det gick inte att översätta just nu.")
        }
    }

    private func tell(_ line: Line, to side: Side) async {
        mode = .speaking(side)
        Haptics.landed()
        if quiet {
            try? await Task.sleep(for: .seconds(1.4))
        } else {
            await ear.readyToSpeak()
            guard !Task.isCancelled else { return }
            mouth.say(line.text(for: side), language: side == .me ? Tongue.swedish.locale : line.tongue.locale)
            repeat { try? await Task.sleep(for: .milliseconds(90)) } while mouth.busy && !Task.isCancelled
        }
        guard !Task.isCancelled else { return }
        rest()
    }

    private func pretend(_ side: Side) async {
        ear.pretendReset()
        mode = .listening(side)
        let words = side == .me ? "Hej, vad kostar två kaffe med is?" : "Hai ly cà phê sữa đá là năm mươi nghìn"
        for word in words.split(separator: " ") {
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            ear.pretend(String(word))
        }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        await carry(words, from: side)
    }
}

// MARK: Skärmen

/// Telefonen ligger mellan två personer. Den övre halvan är vänd mot den andra, och orden går genom figuren i mitten.
struct InterpreterView: View {
    let store: Store
    @State private var tolk: Interpreter
    @State private var writing = false
    @AppStorage("tolken-vand") private var turned = true
    @State private var download: TranslationSession.Configuration?

    init(store: Store, backend: Backend) {
        self.store = store
        _tolk = State(initialValue: Interpreter(backend, quiet: store.isDemo))
    }

    var body: some View {
        VStack(spacing: 0) {
            HalfTalk(tolk: tolk, side: .them, figureAbove: turned, write: {}, download: {})
                .rotationEffect(.degrees(turned ? 180 : 0))
                .background { far }
            HalfTalk(tolk: tolk, side: .me, figureAbove: true, write: { writing = true }, download: { fetch() })
        }
        .overlay { middle }
        .background(Look.page.ignoresSafeArea())
        .animation(Look.glide, value: turned)
        .sheet(isPresented: $writing) {
            WriteLine(tongue: tolk.tongue) { tolk.say($0) }.presentationDetents([.height(210)])
        }
        .task(id: tolk.tongue.id) { await tolk.checkDownload() }
        .translationTask(download) { session in
            // iOS frågar själv innan något laddas ner.
            try? await session.prepareTranslation()
            await tolk.checkDownload()
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            tolk.open()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            tolk.close()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in tolk.halt() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { tolk.halt() }
        }
    }

    private func fetch() {
        if store.isDemo {
            Task { await tolk.checkDownload() }
            return
        }
        let wanted = TranslationSession.Configuration(source: Locale.Language(identifier: Tongue.swedish.id), target: Locale.Language(identifier: tolk.tongue.id))
        if download == wanted { download?.invalidate() } else { download = wanted }
    }

    private var far: some View {
        UnevenRoundedRectangle(bottomLeadingRadius: 36, bottomTrailingRadius: 36)
            .fill(Look.tint)
            .ignoresSafeArea(edges: .top)
    }

    private var middle: some View {
        HStack {
            RoundButton(symbol: "xmark", label: "Stäng tolken") { store.interpreting = false }
            Spacer()
            Figure(mode: figure, size: 112, level: { tolk.level })
                .rotationEffect(.degrees(facingThem ? 180 : 0))
                .animation(.spring(response: 0.6, dampingFraction: 0.72), value: facingThem)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Spacer()
            RoundButton(symbol: "arrow.up.arrow.down", label: turned ? "Vänd texten mot mig" : "Vänd texten mot den andra") { turned.toggle() }
        }
        .padding(.horizontal, 18)
    }

    private var figure: Figure.Mode {
        switch tolk.mode {
        case .idle: .idle
        case .starting, .translating: .think
        case .listening, .speaking: .voice
        }
    }

    /// Figuren vänder sig mot den som pratar eller lyssnar.
    private var facingThem: Bool {
        guard turned else { return false }
        return tolk.mode == .listening(.them) || tolk.mode == .speaking(.them)
    }
}

private struct HalfTalk: View {
    let tolk: Interpreter
    let side: Interpreter.Side
    let figureAbove: Bool
    let write: () -> Void
    let download: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm

    private var tongue: Tongue { side == .me ? .swedish : tolk.tongue }
    private var latest: Interpreter.Line? { tolk.lines.last }
    private var mine: Bool { tolk.mode == .listening(side) || tolk.mode == .starting(side) }
    private var theirs: Bool { tolk.mode == .listening(side.other) || tolk.mode == .starting(side.other) }

    var body: some View {
        VStack(spacing: 12) {
            words
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(theirs ? 0.35 : 1)
                .animation(Look.spring, value: tolk.lines)
                .animation(.easeOut(duration: 0.2), value: tolk.mode)
            if side == .me, let note = tolk.note { problem(note) }
            keys
        }
        .padding(.top, figureAbove ? 66 : 12)
        .padding(.bottom, figureAbove ? 12 : 66)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var words: some View {
        if mine {
            big(tolk.ear.text.isEmpty ? tongue.listening : tolk.ear.text, tolk.ear.text.isEmpty ? Look.faint : Look.ink)
        } else if tolk.mode == .translating(side) {
            big(tolk.carried, Look.muted).modifier(Shine())
        } else if let latest {
            Button { tolk.hearAgain(side) } label: {
                big(latest.text(for: side), latest.from == side ? Look.muted : Look.ink)
            }
            .buttonStyle(Press(scale: 0.98))
            .disabled(latest.from == side)
            .accessibilityHint(latest.from == side ? "" : "Läser upp igen")
            .id(latest.id)
            .transition(calm ? .opacity : .asymmetric(insertion: .modifier(active: FromFigure(on: true, above: figureAbove), identity: FromFigure(on: false, above: figureAbove)), removal: .opacity))
        } else if side == .me {
            starters
        } else {
            big(tongue.speak, Look.faint)
        }
    }

    private func big(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(Look.serif(29, relativeTo: .title))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .lineLimit(7)
            .minimumScaleFactor(0.5)
            .environment(\.locale, Locale(identifier: tongue.locale))
    }

    private var starters: some View {
        VStack(spacing: 8) {
            Pill(title: "Förklara för den andra", wide: false) {
                tolk.say("Hej! Jag pratar inte \(tolk.tongue.name). Tryck på knappen på din sida och prata, så översätter telefonen åt oss.")
            }
            Pill(title: "Vad kostar det?", wide: false) { tolk.say("Vad kostar det?") }
            Pill(title: "Kan jag betala med kort?", wide: false) { tolk.say("Kan jag betala med kort?") }
            if tolk.offersDownload {
                Button(action: download) {
                    Label("Ladda ner \(tolk.tongue.name) för dåligt nät", systemImage: "arrow.down.circle")
                        .font(Look.sans(15, relativeTo: .subheadline))
                        .foregroundStyle(Look.muted)
                        .frame(minHeight: 44)
                }
                .buttonStyle(Press())
            }
        }
    }

    private func problem(_ note: String) -> some View {
        VStack(spacing: 8) {
            Text(note).font(Look.sans(15, relativeTo: .subheadline)).foregroundStyle(Look.muted).multilineTextAlignment(.center)
            if let unsent = tolk.unsent {
                Pill(title: "Försök igen", kind: .go, wide: false) { tolk.again() }
                    .accessibilityHint(unsent.text)
            }
        }
    }

    private var keys: some View {
        HStack {
            if side == .me { languages } else { Color.clear.frame(width: 104, height: 48) }
            Spacer(minLength: 4)
            MicKey(tolk: tolk, side: side, label: side == .me ? "Prata svenska" : "Prata " + tolk.tongue.name)
            Spacer(minLength: 4)
            HStack {
                Spacer(minLength: 0)
                if side == .me {
                    small("keyboard", "Skriv i stället", write)
                } else if tolk.lines.contains(where: { $0.from == .me }) {
                    small("speaker.wave.2", "Läs upp igen") { tolk.hearAgain(.them) }
                }
            }
            .frame(width: 104, height: 48)
        }
    }

    private func small(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(Look.ink).frame(width: 48, height: 48).contentShape(.rect)
        }
        .buttonStyle(Press())
        .accessibilityLabel(label)
    }

    private var languages: some View {
        Menu {
            ForEach(Tongue.all) { one in
                Button { tolk.tongue = one } label: {
                    if one == tolk.tongue { Label(one.name.capitalized, systemImage: "checkmark") } else { Text(one.name.capitalized) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(tolk.tongue.own).lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .font(Look.sans(15.5, .medium, relativeTo: .subheadline))
            .foregroundStyle(Look.ink)
            .frame(width: 104, height: 48, alignment: .leading)
            .contentShape(.rect)
        }
        .accessibilityLabel("Den andras språk, " + tolk.tongue.name)
    }
}

/// Översättningen kommer ut ur figuren och växer till sin plats.
private struct FromFigure: ViewModifier {
    let on: Bool
    let above: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(on ? 0.2 : 1, anchor: above ? .top : .bottom)
            .offset(y: on ? (above ? -70 : 70) : 0)
            .blur(radius: on ? 9 : 0)
            .opacity(on ? 0 : 1)
    }
}

/// Tryck en gång och prata, eller håll inne medan man pratar.
private struct MicKey: View {
    let tolk: Interpreter
    let side: Interpreter.Side
    let label: String
    @State private var down: Date?
    @State private var began = false

    private var on: Bool { tolk.mode == .listening(side) || tolk.mode == .starting(side) }

    var body: some View {
        ZStack {
            if on { ring }
            Circle().fill(on ? Look.accent : Look.ink)
            Image(systemName: on ? "stop.fill" : "mic.fill")
                .font(.system(size: on ? 22 : 27, weight: .medium))
                .foregroundStyle(on ? Color.white : Look.onInk)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 76, height: 76)
        .scaleEffect(down == nil ? 1 : 0.92)
        .opacity(tolk.working ? 0.4 : 1)
        .animation(Look.spring, value: on)
        .animation(Look.spring, value: down == nil)
        .contentShape(.circle)
        .gesture(touch)
        .accessibilityElement()
        .accessibilityLabel(on ? "Klar" : label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if tolk.press(side) { tolk.release(afterHolding: false) }
        }
        .accessibilityIdentifier(side == .me ? "tolk-jag" : "tolk-andra")
    }

    private var ring: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
            Circle().fill(Look.accent.opacity(0.2)).scaleEffect(1.08 + 0.42 * tolk.level)
        }
    }

    private var touch: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard down == nil else { return }
                down = Date()
                began = tolk.press(side)
            }
            .onEnded { _ in
                let held = Date().timeIntervalSince(down ?? Date()) > 0.45
                down = nil
                if began { tolk.release(afterHolding: held) }
            }
    }
}

private struct WriteLine: View {
    let tongue: Tongue
    let send: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Skriv på svenska", text: $text, axis: .vertical)
                .font(Look.serif(22, relativeTo: .title3))
                .lineLimit(1...3)
                .focused($focused)
                .submitLabel(.send)
            Spacer(minLength: 0)
            Pill(title: "Säg det på " + tongue.name, kind: .go) {
                send(text)
                dismiss()
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(22)
        .background(Look.page)
        .onAppear { focused = true }
    }
}

/// Egen, så att Xcode hinner typkontrollera huvudvyn.
struct Interpreting: ViewModifier {
    @Bindable var store: Store

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $store.interpreting) {
            if let backend = store.backend { InterpreterView(store: store, backend: backend) }
        }
    }
}
