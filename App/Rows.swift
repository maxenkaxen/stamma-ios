import SwiftUI
import UIKit

/// En rad i samtalet: tid, citat, bilder, bubbla eller kort, och reaktion.
struct MessageRow: View, Equatable {
    nonisolated static func == (a: MessageRow, b: MessageRow) -> Bool { a.message == b.message && a.before == b.before }

    let store: Store
    let message: Message
    let before: Message?
    @Binding var held: HeldBubble?

    private var gap: Bool { before.map { message.at - $0.at > 25 * 60_000 } ?? true }
    private var hidden: Bool {
        switch message.sort {
        case .suggest, .thread: message.state == "hidden"
        case .error: message.state == "retried"
        default: false
        }
    }

    var body: some View {
        if message.mine, let routine = message.data.rutin {
            Label(routine, systemImage: "arrow.trianglehead.2.clockwise")
                .font(Look.sans(13.5, .medium, relativeTo: .footnote))
                .foregroundStyle(Look.faint)
                .frame(maxWidth: .infinity)
                .padding(.top, 22)
                .accessibilityLabel("Rutinen " + routine)
        } else if !hidden {
            VStack(alignment: message.mine ? .trailing : .leading, spacing: 0) {
                if gap, message.sort != .brief, message.sort != .kvall { stamp }
                if message.data.samtal != nil, message.data.samtal != before?.data.samtal { CallDivider(store: store, message: message) }
                quote
                content
                reaction
                if message.mine, message.data.telefon != nil || message.id == message.clientId { PhoneAnswer(store: store, message: message) }
            }
            .frame(maxWidth: .infinity, alignment: message.mine ? .trailing : .leading)
            .padding(.top, top)
            .background {
                RoundedRectangle(cornerRadius: 28).fill(Look.accent.opacity(store.spot == message.row ? 0.16 : 0)).padding(-6)
            }
            .animation(.easeInOut(duration: 0.4), value: store.spot)
            .modifier(Entrance(fresh: store.fresh.contains(message.row), mine: message.mine) { store.landed(message.row) })
        }
    }

    private var top: CGFloat {
        if gap { return message.sort == .brief || message.sort == .kvall ? 16 : 0 }
        return before?.role == message.role ? 8 : 18
    }

    private var stamp: some View {
        Text(Clock.day(message.at) + " " + Clock.time(message.at))
            .font(Look.sans(12.5, .medium, relativeTo: .caption))
            .foregroundStyle(Look.faint)
            .frame(maxWidth: .infinity)
            .padding(.top, before == nil ? 4 : 20)
            .padding(.bottom, 12)
    }

    @ViewBuilder private var quote: some View {
        // Under bilden och efter ett streck syns det redan vad det gäller.
        if message.data.stryk == nil, !store.looking, let id = message.data.replyTo, let old = store.messages[message.threadId]?.first(where: { $0.id == id }) {
            Label(old.short(60), systemImage: "arrowshape.turn.up.left")
                .font(Look.sans(13.5, relativeTo: .footnote))
                .foregroundStyle(Look.faint)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
        }
    }

    @ViewBuilder private var reaction: some View {
        if let face = message.reaction {
            Text(face)
                .font(.system(size: 14.5))
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(Look.card, in: .capsule)
                .overlay { Capsule().strokeBorder(Look.ink.opacity(0.06), lineWidth: 1) }
                .shadow(color: Look.shade.opacity(0.09), radius: 4, y: 2)
                .padding(.horizontal, 10)
                .padding(.top, -7)
                .transition(.scale)
                .accessibilityLabel("Reaktion " + face)
        }
    }

    @ViewBuilder private var content: some View {
        switch message.sort {
        case .text: TextRow(store: store, message: message, held: $held)
        case .suggest: SuggestCard(store: store, message: message)
        case .choice: ChoiceRow(store: store, message: message)
        case .draft: DraftCard(store: store, message: message)
        case .doc: DocCard(store: store, message: message)
        case .thread: ThreadCard(store: store, message: message)
        case .error: ErrorRow(store: store, message: message)
        case .dator: MachineCard(store: store, message: message)
        case .approve: ApproveCard(store: store, message: message)
        case .rutin: RoutineCard(store: store, message: message)
        case .kalender: CalendarCard(store: store, message: message)
        case .brief: MorningPage(store: store, message: message)
        case .kvall: EveningPage(store: store, message: message)
        case .kort: CardPile(store: store, message: message)
        case .flyg: FlightRow(store: store, message: message)
        case .kassa: SlipRow(store: store, message: message)
        }
    }
}

/// Det som kommer medan man tittar på glider in. Annat står bara där.
private struct Entrance: ViewModifier {
    let fresh: Bool
    let mine: Bool
    let done: () -> Void
    @State private var landed = false
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        let away = fresh && !landed
        content
            .opacity(away ? 0 : 1)
            .scaleEffect(away && mine && !calm ? 0.92 : 1, anchor: .bottomTrailing)
            .offset(y: away && !calm ? (mine ? 34 : 12) : 0)
            .onAppear {
                guard fresh else { return }
                withAnimation(Look.spring) { landed = true }
                done()
            }
    }
}

// MARK: Bubblor

extension Message {
    /// Vad meddelandet handlar om, på en rad.
    func short(_ limit: Int) -> String {
        let plain = DocText.plain(text, limit: limit)
        if !plain.isEmpty { return plain }
        if let images = data.images, !images.isEmpty { return images.count == 1 ? "Bilden" : "Bilderna" }
        return data.files?.first?.name ?? data.stryk ?? ""
    }
}

enum BubbleText {
    private final class Kept { let text: AttributedString; init(_ text: AttributedString) { self.text = text } }
    nonisolated(unsafe) private static let kept: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 400
        return cache
    }()

    /// Färdiga svar ritas om ofta men ändras aldrig, så de tolkas bara en gång.
    static func whole(_ text: String) -> AttributedString {
        if let known = kept.object(forKey: text as NSString) { return known.text }
        let made = make(text)
        kept.setObject(Kept(made), forKey: text as NSString)
        return made
    }

    /// Fet, länkar och enkla listor. Listorna får punkter och ett litet avstånd.
    static func make(_ text: String) -> AttributedString {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        var out = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 { out += AttributedString("\n") }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                out += AttributedString("•  ")
                out += DocText.inline(String(trimmed.dropFirst(2)))
            } else {
                out += DocText.inline(line)
            }
        }
        return out
    }

    /// Det senaste är orange, som blött bläck, och mörknar en bit bakom fjädern.
    static func wet(_ text: AttributedString, _ reach: Int) -> AttributedString {
        var dry = text
        var fresh = AttributedString()
        for step in 0..<6 where reach > step * 3 && !dry.characters.isEmpty {
            let start = dry.characters.index(dry.endIndex, offsetBy: -3, limitedBy: dry.startIndex) ?? dry.startIndex
            var piece = AttributedString(dry[start..<dry.endIndex])
            piece.foregroundColor = Look.accent.mix(with: Look.ink, by: 1 - Double(reach - step * 3) / Double(Reveal.damp))
            fresh = piece + fresh
            dry = AttributedString(dry[dry.startIndex..<start])
        }
        return dry + fresh
    }

    /// Klipper vid ett ord, så att halva ord inte blinkar till.
    static func cut(_ text: String, _ count: Int) -> String {
        guard count < text.count else { return text }
        let part = text.prefix(count)
        guard let space = part.lastIndex(of: " ") else { return String(part) }
        return String(part[..<space])
    }
}

struct Bubble: View {
    let text: AttributedString
    let mine: Bool
    /// Fjädern står vid sista ordet.
    var writing = false
    var dot: Dot?
    /// Strecket man drar just nu, och var orden ligger.
    var trail: StrikeTrail?
    var words: WordBox?
    /// Bara en ritad kontur, för det telefonen svarar själv.
    var drawn = false

    /// Punkten sist i ett svar som det finns mer av.
    struct Dot {
        let full: Bool
        let finger: CGPoint?
        let moved: (_ from: CGPoint, _ to: CGPoint, _ screen: CGPoint) -> Void
        let ended: (_ whole: Bool) -> Void
    }

    /// Punkten får plats som om den vore ett sista ord.
    private static let room: AttributedString = {
        var room = AttributedString("\u{00A0}m")
        room.swiftUI.foregroundColor = .clear
        return room
    }()

    private var shown: Text {
        let whole = dot == nil ? text : text + Self.room
        return trail == nil ? Text(whole) : Strikes.marked(whole)
    }

    var body: some View {
        shown
            .font(Look.sans(17))
            .lineSpacing(2)
            .foregroundStyle(Look.ink)
            .tint(Look.blue)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(dot == nil && trail == nil ? shown : Text(text))
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { area in
                    if let trail, let words {
                        let _ = words.keep(Strikes.find(layouts, area))
                        StrikeLine(words: words.under(trail), trail: trail)
                            .stroke(Look.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            .allowsHitTesting(false)
                    }
                    if let dot, let end = Self.end(layouts, area) {
                        let home = CGPoint(x: end.x - 7.4, y: end.y - 5.4)
                        // Platsen på skärmen behövs bara när någon drar. Annars räknas den om vid varje rullning.
                        let corner: CGPoint = dot.finger == nil ? .zero : area.frame(in: .global).origin
                        PullDot(full: dot.full, home: CGPoint(x: corner.x + home.x, y: corner.y + home.y), finger: dot.finger)
                            .contentShape(.circle)
                            .gesture(FingerDrag(kind: .hold, moved: dot.moved, ended: dot.ended))
                            .position(home)
                            .accessibilityHidden(true)
                    }
                    if writing, let end = Self.end(layouts, area) {
                        QuillTip()
                            .offset(x: end.x - QuillTip.nib.x + 3, y: end.y - QuillTip.nib.y + 1)
                            .animation(.spring(response: 0.13, dampingFraction: 0.9), value: end)
                            // Den lyfter från pappret när allt är skrivet.
                            .transition(.asymmetric(insertion: .opacity, removal: .offset(x: 14, y: -20).combined(with: .opacity)))
                            .allowsHitTesting(false)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(drawn ? Color.clear : mine ? Look.mine : Look.bubble, in: .rect(cornerRadius: Look.round))
            .background { if drawn { HandFrame() } }
    }

    /// Där sista raden slutar, på linjen som bokstäverna står på.
    private static func end(_ layouts: [Text.LayoutKey.AnchoredLayout], _ area: GeometryProxy) -> CGPoint? {
        guard let text = layouts.last, let line = text.layout.last else { return nil }
        let start = area[text.origin]
        let box = line.typographicBounds
        return CGPoint(x: start.x + box.origin.x + box.width, y: start.y + box.origin.y)
    }
}

private struct TextRow: View {
    let store: Store
    let message: Message
    @Binding var held: HeldBubble?
    @State private var reveal: Reveal
    @State private var pressed = false
    @State private var frame = FrameBox()
    @State private var pull: Pull
    /// Fingret på punkten, och hur många meningar som var framme när det kom dit.
    @State private var finger: CGPoint?
    @State private var base = 0
    @State private var start = CGPoint.zero
    @State private var moved = false
    @State private var trail: StrikeTrail?
    @State private var words = WordBox()
    @Environment(\.accessibilityReduceMotion) private var calm

    init(store: Store, message: Message, held: Binding<HeldBubble?>) {
        self.store = store
        self.message = message
        _held = held
        _reveal = State(initialValue: Reveal(streaming: message.streaming))
        let out = store.pulled[message.id] ?? 0
        let stops = out > 0 ? message.data.mer.map(Pull.stops) ?? [] : []
        _pull = State(initialValue: Pull(out > 0 && !stops.isEmpty ? stops[min(out, stops.count) - 1] : 0))
    }

    private var goal: Reveal.Goal { Reveal.Goal(count: message.text.count, streaming: message.streaming) }
    private var live: @MainActor () -> Reveal.Goal? { { [store, message] in store.goal(of: message) } }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let images = message.data.images, !images.isEmpty { SentPictures(store: store, paths: images) }
            if let files = message.data.files, !files.isEmpty { SentFiles(store: store, message: message, files: files) }
            if !message.text.isEmpty || message.data.stryk != nil, reveal.shown > 0 { bubble }
            if let spots = message.data.spots, !spots.isEmpty, message.data.bild != nil, !message.streaming, !store.looking { shower }
            // Bara det som inte har fått sitt riktiga id kan vara på väg.
            if message.mine, message.id == message.clientId, let journey = store.journey(message.id) {
                JourneyLine(store: store, row: message.id, journey: journey)
            }
        }
        .onChange(of: goal, initial: true) { reveal.follow(live) }
        .onChange(of: out) { follow() }
    }

    /// Orden är fortfarande på väg fram.
    /// Fjädern hinner fram till sista ordet innan den lyfter.
    private var writing: Bool { !message.mine && reveal.shown != Int.max && reveal.wet > Reveal.damp - 8 }

    private var ink: AttributedString {
        if message.mine { return Strikes.mine(message) }
        guard reveal.shown == Int.max else { return BubbleText.wet(BubbleText.make(BubbleText.cut(message.text, reveal.shown)), reveal.wet) }
        let extra = message.data.mer.map(pull.shown) ?? ""
        let text = BubbleText.whole(message.text + (extra.isEmpty ? "" : " " + extra))
        return Strikes.mark(pull.wet > 0 ? BubbleText.wet(text, pull.wet) : text, message.data.struket)
    }

    // MARK: Punkten

    /// Hur många meningar som är framme.
    private var out: Int { message.data.mer == nil ? 0 : store.pulled[message.id] ?? 0 }

    private var dot: Bubble.Dot? {
        guard !message.mine, reveal.shown == Int.max, let mer = message.data.mer, !mer.isEmpty else { return nil }
        let count = Pull.stops(mer).count
        return Bubble.Dot(full: out >= count, finger: finger) { _, _, screen in
            if finger == nil {
                base = out
                start = screen
                moved = false
            }
            finger = screen
            // På skärmen, för punkten flyttar sig när texten växer.
            let way: CGFloat = (screen.x - start.x) + (screen.y - start.y)
            if abs(way) > 8 { moved = true }
            if moved { draw(min(count, max(0, base + Int((way / 30).rounded())))) }
        } ended: { whole in
            // Ett tryck utan att dra tar fram allt, eller viker undan det.
            if whole, !moved { draw(base == count ? 0 : count) }
            finger = nil
        }
    }

    private func draw(_ count: Int) {
        guard count != out else { return }
        Haptics.step()
        store.pulled[message.id] = count
    }

    /// Samma svar kan stå både i samtalet och under bilden.
    private func follow() {
        guard let mer = message.data.mer else { return }
        let stops = Pull.stops(mer), count = out
        pull.go(to: count == 0 ? 0 : stops[min(count, stops.count) - 1], calm: calm)
    }

    // MARK: Strecket

    /// Bara det Duet har skrivit klart går att stryka i.
    private var stroke: FingerDrag {
        FingerDrag(kind: .across, on: !message.mine && !message.streaming && reveal.shown == Int.max && !store.looking && finger == nil) { from, to, _ in
            if trail == nil { Haptics.tap() }
            trail = StrikeTrail(from: from, to: to)
        } ended: { whole in
            if whole, let trail {
                let phrase = Strikes.phrase(ink, words.under(trail).map(\.index))
                if Strikes.several(phrase, in: ink) {
                    store.say("Stryk några ord till, så att det syns vilket du menar.")
                } else if phrase.count > 1 {
                    Haptics.yes()
                    store.strike(phrase, in: message)
                }
            }
            trail = nil
        }
    }

    private var shower: some View {
        Button {
            Haptics.tap()
            store.point(at: message)
        } label: {
            Label("Visa i bilden", systemImage: "viewfinder")
                .font(Look.sans(14.5, .medium, relativeTo: .subheadline))
                .foregroundStyle(Look.accentText)
                .padding(.horizontal, 6)
                .frame(maxWidth: 312, minHeight: 36, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Meddelandet så som det syns, med det som är framdraget.
    private var seen: Message {
        guard let mer = message.data.mer, pull.drawn > 0 else { return message }
        var seen = message
        seen.text += " " + pull.shown(of: mer)
        return seen
    }

    private var bubble: some View {
        Bubble(text: ink, mine: message.mine, writing: writing, dot: dot, trail: trail, words: words)
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(Look.spring, value: pressed)
            // Mäts bara medan man håller. Annars räknas varje bubbla om vid varje rullning.
            .background { if pressed { Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame.value = $0 } } }
            .onLongPressGesture(minimumDuration: 0.38, maximumDistance: 10) {
                guard finger == nil, trail == nil else { return }
                Haptics.hold()
                held = HeldBubble(message: seen, frame: frame.value)
            } onPressingChanged: { pressed = $0 }
            .gesture(stroke)
            .animation(Look.spring, value: writing)
            .frame(maxWidth: 312, alignment: message.mine ? .trailing : .leading)
            .accessibilityAction(named: "Fler val") {
                pressed = true
                Task {
                    try? await Task.sleep(for: .milliseconds(80))
                    pressed = false
                    held = HeldBubble(message: seen, frame: frame.value)
                }
            }
            .accessibilityActions {
                if let mer = message.data.mer, out == 0 { Button("Visa mer") { draw(Pull.stops(mer).count) } }
            }
    }
}

/// Under en bubbla som inte har kommit fram: vad den väntar på, och vad man kan göra åt det.
private struct JourneyLine: View {
    let store: Store
    let row: String
    let journey: Store.Journey

    var body: some View {
        Menu {
            Button("Försök igen", systemImage: "arrow.clockwise") { store.tryAgain(row) }
            Button("Ändra", systemImage: "pencil") { store.takeBack(row) }
            Button("Ta bort", systemImage: "trash", role: .destructive) { withAnimation(Look.spring) { store.discard(row) } }
        } label: {
            Label(text, systemImage: symbol)
                .font(Look.sans(13, .medium, relativeTo: .footnote))
                .foregroundStyle(journey == .waiting ? Look.faint : Look.red)
                .multilineTextAlignment(.trailing)
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .contentShape(.rect)
        }
        .frame(maxWidth: 300, alignment: .trailing)
        .transition(.opacity)
    }

    private var text: String {
        switch journey {
        case .waiting: "Skickas när nätet är tillbaka"
        case .refused(let why): why
        }
    }
    private var symbol: String { journey == .waiting ? "clock" : "exclamationmark.circle" }
}

/// Hur mycket av texten som syns. Texten kommer i ryck men visas i jämn takt.
/// Räkneverket läser själv hur långt svaret har kommit. SwiftUI hoppar över ändringar som kommer tätt,
/// och då stod både texten och fjädern stilla mitt i en mening.
@MainActor @Observable
final class Reveal {
    struct Goal: Equatable {
        let count: Int
        let streaming: Bool
    }

    private(set) var shown: Int
    /// Så många tecken bakom fjädern är fortfarande våta. När allt är skrivet torkar de.
    private(set) var wet = Reveal.damp
    static let damp = 18
    @ObservationIgnored private var running = false

    init(streaming: Bool) { shown = streaming ? 0 : Int.max }

    /// Går tills svaret är klart och helt framme, eller tills raden är borta.
    func follow(_ live: @escaping @MainActor () -> Goal?) {
        guard shown != Int.max, !running else { return }
        running = true
        Task { [weak self] in
            while let self, self.step(live()) { try? await Task.sleep(for: .milliseconds(33)) }
        }
    }

    private func step(_ goal: Goal?) -> Bool {
        let left = (goal?.count ?? 0) - shown
        if left > 0 {
            // De första orden står där direkt. Sedan skrivs resten, fortare ju mer som väntar.
            shown += shown == 0 ? min(left, 14) : min(left, max(4, Int(Double(left) * 0.17)))
            return true
        }
        if goal?.streaming == true { return true }
        if goal != nil, shown > 0, wet > 0 {
            wet -= 2
            return true
        }
        shown = Int.max
        return false
    }
}

/// Bubblans plats på skärmen. Ritar inte om något när den ändras.
final class FrameBox { var value = CGRect.zero }

private struct SentPictures: View {
    let store: Store
    let paths: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                Button { Task { await store.peek(paths, first: index) } } label: {
                    RemotePicture(path: path)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: paths.count == 1 ? 200 : 118)
                        .clipShape(.rect(cornerRadius: Look.round))
                }
                .buttonStyle(Press(scale: 0.97))
                .accessibilityLabel(paths.count == 1 ? "Bild du skickade" : "Bild \(index + 1) av \(paths.count) som du skickade")
            }
        }
    }
}

/// En bild från servern, eller en som just skickats och redan finns i telefonen.
struct RemotePicture: View {
    let path: String
    @Environment(\.backend) private var backend
    @State private var image: UIImage?
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 32_000_000
        return cache
    }()

    static func clearCache() {
        cache.removeAllObjects()
        OwnPictures.clear()
    }

    /// Servern har fått bilden och gett den ett namn. Den finns redan här, så den ska inte hämtas tillbaka.
    static func move(_ local: String, to path: String, keep: Bool) {
        if let image = cache.object(forKey: local as NSString) { put(image, path) }
        guard let data = OwnPictures.data(local) else { return }
        if keep { PictureShelf.save(data, path) }
    }

    private static func put(_ image: UIImage, _ path: String) {
        cache.setObject(image, forKey: path as NSString, cost: Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
    }

    var body: some View {
        Rectangle()
            .fill(Look.panel)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .task(id: path) { await load() }
    }

    init(path: String) {
        self.path = path
        // Finns den redan ska den synas från första bildrutan.
        _image = State(initialValue: Self.cache.object(forKey: path as NSString))
    }

    private func load() async {
        if let known = Self.cache.object(forKey: path as NSString) {
            if image !== known { image = known }
            return
        }
        var data: Data?
        if path.hasPrefix(OwnPictures.mark) { data = OwnPictures.data(path) } else if path.hasPrefix("/api/files/") {
            let real = !(backend is Demo)
            if real { data = await PictureShelf.load(path) }
            if data == nil {
                data = try? await backend?.file(path)
                if real, let data, !Task.isCancelled { PictureShelf.save(data, path) }
            }
        }
        guard let data, !Task.isCancelled,
              let found = await Task.detached(priority: .userInitiated, operation: { FilePick.thumbnail(data, size: 960) }).value,
              !Task.isCancelled else { return }
        Self.put(found, path)
        image = found
    }
}

private struct BackendKey: EnvironmentKey { static let defaultValue: Backend? = nil }
extension EnvironmentValues {
    var backend: Backend? {
        get { self[BackendKey.self] }
        set { self[BackendKey.self] = newValue }
    }
}

// MARK: Kort

struct CardHead: View {
    let symbol: String
    let title: String
    let why: String?
    /// Symbolen byts mot en bock när man har sagt ja.
    var agreed = false
    /// Ja kom nyss, så bocken trycks dit.
    var live = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if agreed {
                Stamp(live: live)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Look.accentText)
                    .frame(width: 38, height: 38)
                    .background(Look.tint, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Look.sans(17, .semibold, relativeTo: .headline))
                    .foregroundStyle(Look.ink)
                if let why {
                    Text(why)
                        .font(Look.sans(15, relativeTo: .subheadline))
                        .foregroundStyle(Look.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct DoneLine: View {
    let text: String
    var good = true

    var body: some View {
        HStack(spacing: 7) {
            if good { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)) }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(Look.sans(14.5, relativeTo: .subheadline))
        .foregroundStyle(good ? Look.green : Look.muted)
    }
}

private struct SuggestCard: View {
    let store: Store
    let message: Message
    @State private var live = false

    var body: some View {
        let started = message.state == "started"
        VStack(alignment: .leading, spacing: 14) {
            CardHead(symbol: "lightbulb", title: message.text, why: started ? "Igång" : message.data.why, agreed: started, live: live)
            if !started {
                HStack(spacing: 8) {
                    Pill(title: "Dölj") { store.act(message, state: "hidden") }
                    Pill(title: "Starta", kind: .go, yes: true) {
                        live = true
                        store.act(message, state: "started")
                    }
                }
            }
        }
        .padding(16)
        .cardSurface()
        .animation(Look.spring, value: message.state)
    }
}

private struct CalendarCard: View {
    let store: Store
    let message: Message
    @State private var adding = false
    @State private var live = false

    var body: some View {
        let added = message.state == "added"
        let why = [added ? "Inlagt" : nil, CalendarLink.when(message.data), message.data.plats].compactMap { $0 }.joined(separator: "\n")
        VStack(alignment: .leading, spacing: 14) {
            CardHead(symbol: "calendar", title: message.text, why: why, agreed: added, live: live)
            if message.state == nil {
                HStack(spacing: 8) {
                    Pill(title: "Nej tack") { store.act(message, state: "hidden") }
                    Pill(title: "Lägg in", kind: .go, yes: true) {
                        guard !adding else { return }
                        adding = true
                        live = true
                        Task {
                            await store.addToCalendar(message)
                            adding = false
                        }
                    }
                }
                .disabled(adding)
            } else if !added {
                DoneLine(text: "Inte inlagt", good: false)
            }
        }
        .padding(16)
        .cardSurface()
        .animation(Look.spring, value: message.state)
    }
}

private struct RoutineCard: View {
    let store: Store
    let message: Message

    var body: some View {
        let routine = store.routines.first { $0.id == message.data.routineId }
        let rings = routine.map { $0.ring == true } ?? (message.data.ring == true)
        let when: String? = message.data.when.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        VStack(alignment: .leading, spacing: 14) {
            CardHead(symbol: message.data.kind == "uppdrag" ? "arrow.trianglehead.2.clockwise" : "bell", title: message.text, why: (routine?.when ?? when).map { $0 + (rings ? ", ringer upp dig" : "") })
            if message.state == "removed" {
                DoneLine(text: "Borttagen", good: false)
            } else if routine == nil {
                DoneLine(text: "Inte aktiv längre", good: false)
            } else {
                HStack(spacing: 8) {
                    Pill(title: "Ta bort") { store.act(message, state: "removed") }
                    Pill(title: "Ändra") { store.sheet = .routines }
                }
            }
        }
        .padding(16)
        .cardSurface()
    }
}

private struct ThreadCard: View {
    let store: Store
    let message: Message

    var body: some View {
        if message.state == "started" {
            started
        } else {
            VStack(alignment: .leading, spacing: 14) {
                CardHead(symbol: "bubble.left", title: message.text, why: "Jag tar det i en egen tråd, så blir det lugnt här.")
                HStack(spacing: 8) {
                    Pill(title: "Dölj") { store.act(message, state: "hidden") }
                    Pill(title: "Starta", kind: .go, yes: true) { store.act(message, state: "started") }
                }
            }
            .padding(16)
            .cardSurface()
        }
    }

    private var started: some View {
        let thread = message.data.threadId.flatMap { store.threads[$0] }
        return Button {
            if let thread { store.go(thread.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(Look.faint)
                Text(message.text).foregroundStyle(Look.ink).lineLimit(1)
                if let note = note(thread) { Text(note.text).foregroundStyle(note.color).lineLimit(1) }
            }
            .font(Look.sans(16, relativeTo: .callout))
            .frame(minHeight: 44)
            .padding(.leading, 8)
        }
        .buttonStyle(Press())
        .disabled(thread == nil)
    }

    private func note(_ thread: ChatThread?) -> (text: String, color: Color)? {
        guard let thread else { return nil }
        if thread.needs { return (thread.ask, Look.amber) }
        if thread.busy { return ("jobbar", Look.blue) }
        return thread.unread > 0 ? ("nya svar", Look.blue) : nil
    }
}

private struct ChoiceRow: View {
    let store: Store
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Bubble(text: BubbleText.make(message.text), mine: false)
                .frame(maxWidth: 312, alignment: .leading)
            Flow(spacing: 8) {
                ForEach(message.data.options ?? [], id: \.self) { option in
                    Pill(title: option, kind: message.state == option ? .go : .plain, wide: false) {
                        store.act(message, state: option)
                    }
                    .opacity(message.state == nil || message.state == option ? 1 : 0.42)
                    .disabled(message.state != nil)
                }
            }
        }
    }
}

/// Lägger knapparna på rad och bryter när det blir fullt.
struct Flow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = place(proposal.width ?? 340, subviews)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            let fit = CGSize(width: min(size.width, width), height: size.height)
            if x > 0, x + fit.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: fit))
            x += fit.width + spacing
            row = max(row, fit.height)
        }
        return frames
    }
}

private struct ErrorRow: View {
    let store: Store
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message.text).font(Look.sans(17)).foregroundStyle(Look.ink)
            if message.data.retry == true {
                Pill(title: "Försök igen", wide: false) { store.act(message, state: "retried") }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .background(Look.bubble, in: .rect(cornerRadius: Look.round))
        .frame(maxWidth: 312, alignment: .leading)
    }
}

private struct DraftCard: View {
    let store: Store
    let message: Message
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.openURL) private var openURL

    private var kind: String { message.data.kind ?? "text" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            bar
            letter
            buttons.padding(14)
        }
        .cardSurface()
    }

    private var bar: some View {
        HStack(spacing: 9) {
            Image(systemName: kind == "mejl" ? "envelope" : kind == "sms" ? "message" : "text.alignleft")
            Text(kind == "mejl" ? "Mejl" : kind == "sms" ? "Sms" : "Text").fontWeight(.medium)
            Spacer()
            small("doc.on.doc", "Kopiera") {
                UIPasteboard.general.string = editing ? text : message.text
                store.say("Kopierat")
            }
            if message.state == nil {
                small(editing ? "checkmark" : "pencil", editing ? "Spara texten" : "Ändra texten") { editing ? save() : edit() }
            }
        }
        .font(Look.sans(15.5, relativeTo: .subheadline))
        .foregroundStyle(Look.muted)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.top, 6)
    }

    private func small(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(Press())
        .accessibilityLabel(label)
    }

    private var letter: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let to = message.data.to, !to.isEmpty { meta("Till: " + to) }
            if let subject = message.data.subject, !subject.isEmpty { meta("Ämne: " + subject) }
            if editing {
                TextField("Text", text: $text, axis: .vertical)
                    .focused($focused)
                    .padding(9)
                    .background(Look.page, in: .rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.accent, lineWidth: 2) }
            } else {
                Text(message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Look.sans(16))
        .foregroundStyle(Look.ink)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.panel, in: .rect(cornerRadius: 15))
        .padding(.horizontal, 14)
    }

    private func meta(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(text).font(Look.sans(15, relativeTo: .subheadline)).foregroundStyle(Look.faint)
            Rectangle().fill(Look.line).frame(height: 1)
        }
    }

    @ViewBuilder private var buttons: some View {
        if message.state == "sent" {
            DoneLine(text: kind == "mejl" ? "Öppnat i Mail. Du skickar det själv där."
                : kind == "sms" ? "Öppnat i Meddelanden. Du skickar det själv där." : "Kopierad")
        } else if message.state != nil {
            DoneLine(text: "Sparat till senare", good: false)
        } else {
            HStack(spacing: 8) {
                Pill(title: "Inte nu") { store.act(message, state: "dismissed") }
                Pill(title: kind == "mejl" ? "Öppna i Mail" : kind == "sms" ? "Öppna sms" : "Kopiera", kind: .go) { open() }
            }
        }
    }

    private func edit() {
        text = message.text
        editing = true
        focused = true
    }

    private func save() {
        editing = false
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty, clean != message.text { store.act(message, text: clean) }
    }

    /// Appen skickar aldrig själv. Den öppnar Mail eller Meddelanden med texten ifylld.
    private func open() {
        let clean = editing ? text.trimmingCharacters(in: .whitespacesAndNewlines) : message.text
        editing = false
        let changed = clean != message.text && !clean.isEmpty ? clean : nil
        let body = changed ?? message.text
        if kind == "text" {
            UIPasteboard.general.string = body
            return store.act(message, state: "sent", text: changed)
        }
        guard let url = Self.link(kind: kind, to: message.data.to ?? "", subject: message.data.subject ?? "", body: body) else {
            return store.say("Det gick inte att öppna.")
        }
        openURL(url) { done in
            if done {
                store.act(message, state: "sent", text: changed)
            } else {
                UIPasteboard.general.string = body
                store.say("Ingen app tog emot texten. Den är kopierad.")
            }
        }
    }

    static func link(kind: String, to: String, subject: String, body: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func safe(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let digits = to.filter { $0.isNumber || $0 == "+" }
        if kind == "sms" { return URL(string: "sms:\(digits.count > 5 ? digits : "")&body=\(safe(body))") }
        let address = to.contains("@") ? safe(to).replacingOccurrences(of: "%40", with: "@") : ""
        return URL(string: "mailto:\(address)?subject=\(safe(subject))&body=\(safe(body))")
    }
}

private struct DocCard: View {
    let store: Store
    let message: Message

    var body: some View {
        let doc = message.data.docId.flatMap { store.docs[$0] }
        Button {
            guard let doc else { return store.say("Dokumentet finns inte kvar.") }
            store.sheet = .doc(doc.id)
        } label: {
            VStack(spacing: 0) {
                if let doc { peek(doc) }
                foot(doc)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.985))
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((doc?.title ?? message.text) + ", dokument")
        .accessibilityValue(doc?.editing == true ? "Duet skriver" : "")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func peek(_ doc: Doc) -> some View {
        if doc.editing {
            // Slutet av texten syns medan den skrivs, som ett papper som matas fram.
            DocBody(text: doc.text, live: true, onToggle: nil)
                .scaleEffect(0.84, anchor: .bottomLeading)
                .padding(14)
                .frame(height: 158, alignment: .bottomLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.46)) }
                .allowsHitTesting(false)
        } else {
            DocPreview(text: doc.text)
                .padding(14)
                .allowsHitTesting(false)
        }
    }

    private func foot(_ doc: Doc?) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Look.line).frame(height: 1)
            HStack(spacing: 11) {
                Image(systemName: doc?.symbol ?? "doc.text").font(.system(size: 18)).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(doc?.title ?? message.text).font(Look.sans(16, .semibold, relativeTo: .headline)).lineLimit(1)
                    HStack(spacing: 6) {
                        if doc?.editing == true { BeatDot() }
                        Text(doc.map { $0.editing ? "Duet skriver" : "Uppdaterad " + Clock.ago($0.updatedAt) } ?? "Finns inte kvar")
                    }
                    .font(Look.sans(13.5, relativeTo: .footnote))
                    .foregroundStyle(Look.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .medium)).foregroundStyle(Look.faint)
            }
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}

struct BeatDot: View {
    var color = Look.accent
    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 7))
            .foregroundStyle(color)
            .symbolEffect(.pulse)
            .accessibilityHidden(true)
    }
}

// MARK: Håll inne

struct HeldBubble: Equatable {
    let message: Message
    let frame: CGRect
}

/// Bubblan lyfts fram med reaktioner och val, resten blir suddigt.
struct HoldMenu: View {
    let store: Store
    let held: HeldBubble
    let close: () -> Void
    @State private var open = false

    private var mine: Bool { held.message.mine }
    /// Servern har inte fått det än, så det går inte att svara på eller bygga vidare på.
    private var sent: Bool { !store.outbox.contains { $0.id == held.message.id } }

    var body: some View {
        GeometryReader { area in
            let home = area.frame(in: .global)
            let menuHeight: CGFloat = (sent ? 216 : 118) + (mine ? 0 : 70)
            let space = max(0, home.height - menuHeight)
            let bubble = min(held.frame.height, home.height * 0.4, space)
            let y = min(max(60, held.frame.minY - home.minY), space - bubble)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .opacity(open ? 1 : 0)
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Stäng")
                    .accessibilityAddTraits(.isButton)
                VStack(alignment: mine ? .trailing : .leading, spacing: 8) {
                    Bubble(text: BubbleText.make(held.message.text), mine: mine)
                        .frame(maxWidth: held.frame.width, maxHeight: bubble, alignment: .top)
                        .clipped()
                    menu
                        .scaleEffect(open ? 1 : 0.8, anchor: mine ? .topTrailing : .topLeading)
                        .opacity(open ? 1 : 0)
                }
                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                .padding(.horizontal, 15)
                .offset(y: y)
            }
        }
        .onAppear { withAnimation(Look.spring) { open = true } }
        .accessibilityAddTraits(.isModal)
    }

    private var menu: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 8) {
            if !mine { faces }
            VStack(spacing: 0) {
                if sent {
                    item("Svara", "arrowshape.turn.up.left") { store.draft.reply = held.message }
                    Rectangle().fill(Look.line).frame(height: 1)
                }
                item("Kopiera", "doc.on.doc") {
                    UIPasteboard.general.string = held.message.text
                    store.say("Kopierat")
                }
                Rectangle().fill(Look.line).frame(height: 1)
                item("Visa stort", "textformat.size.larger") { store.big = BigText.lines(of: held.message.text) }
                if sent {
                    Rectangle().fill(Look.line).frame(height: 1)
                    item("Egen tråd", "bubble.left") { Task { await store.branch(held.message) } }
                }
            }
            .frame(width: 232)
            .background(Look.card)
            .clipShape(.rect(cornerRadius: 19))
            .shadow(color: Look.shade.opacity(0.1), radius: 16, y: 8)
        }
    }

    private var faces: some View {
        HStack(spacing: 0) {
            ForEach(["👍", "❤️", "😂", "🎉", "👎"], id: \.self) { face in
                Button {
                    Haptics.tap()
                    close()
                    store.act(held.message, reaction: .some(held.message.reaction == face ? nil : face))
                } label: {
                    Text(face)
                        .font(.system(size: 25))
                        .frame(width: 46, height: 46)
                        .background(held.message.reaction == face ? Look.bubble : .clear, in: .circle)
                }
                .buttonStyle(Press(scale: 1.25))
                .accessibilityLabel("Reagera " + face)
            }
        }
        .padding(4)
        .background(Look.card, in: .capsule)
        .shadow(color: Look.shade.opacity(0.1), radius: 16, y: 8)
    }

    private func item(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button {
            close()
            action()
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: symbol)
            }
            .font(Look.sans(16.5))
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 16)
            .frame(height: 49)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
