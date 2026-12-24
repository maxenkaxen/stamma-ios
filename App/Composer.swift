import PhotosUI
import SwiftUI
import UIKit

/// Skrivfältet: plus, text och en mikrofon som blir Skicka när man har skrivit något.
struct Composer: View {
    @Bindable var store: Store
    @FocusState private var focused: Bool
    /// Om man skriver i fältet just nu, enligt UIKit. Se `Typing`.
    @State private var typing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosing = false
    @State private var places = PlaceFinder()
    @State private var placing: Task<Void, Never>?
    @State private var picking = false
    @State private var scanning = false
    @State private var destination = ChatThread.mainID
    @State private var dictation = Dictation()
    @State private var wide: CGFloat = 0

    // Delad i två, så att Xcode hinner typkontrollera den.
    private var bar: some View {
        VStack(spacing: 0) {
            if let reply = store.draft.reply { replyLine(reply) }
            if store.draft.attached > 0 { attachments }
            if let sum, !fits(sum) {
                answer(sum)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 15)
                    .padding(.top, 9)
                    .transition(.opacity)
            }
            HStack(alignment: .bottom, spacing: 0) {
                field
                plus
                if role == .stop { mic.transition(.scale(scale: 0.4).combined(with: .opacity)) }
                mainButton
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        // Kort i vila, hela bredden när man skriver.
        .padding(.horizontal, resting ? 36 : 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(Look.glide, value: resting)
        .animation(MorphKey.motion, value: role)
        .animation(Look.spring, value: store.draft.attached)
        .animation(Look.spring, value: store.draft.reply?.id)
        .animation(Look.spring, value: sum.map(fits))
    }

    // Delad i två, annars orkar Xcode inte räkna ut typerna.
    var body: some View {
        watched
        .onDisappear { stopInput() }
        .onChange(of: store.draft.reply?.id) { if store.draft.reply != nil { focused = true } }
        .onChange(of: store.menuOpen) { if store.menuOpen { lower() } }
        .onChange(of: store.tappedAway) { lower() }
        .onChange(of: store.writing, initial: true) { startWriting() }
    }

    private var watched: some View {
        bar
        .photosPicker(isPresented: $choosing, selection: $picked, maxSelectionCount: max(1, FilePick.most - store.draft.attached), matching: .images)
        .onChange(of: picked) { load() }
        .modifier(FilePickers(store: store, thread: destination, picking: $picking, scanning: $scanning))
        .onChange(of: store.at) { stopInput() }
        .modifier(Typing(on: $typing))
        .onChange(of: typing) { if typing { store.ready() } else { focused = false } }
        .onChange(of: store.draft.empty) { if !store.draft.empty { store.ready() } }
        .onChange(of: store.talking) { if store.talking { stopInput(); lower() } }
        .onChange(of: store.away) { if store.away { stopInput(); lower() } }
        .onChange(of: Phone.shared.live) { if Phone.shared.live { stopInput() } }
    }

    private func startWriting() {
        guard store.writing else { return }
        store.writing = false
        Task {
            // Tangentbordet kommer inte fram medan ett ark stängs eller appen öppnas. Det provas tills det går.
            for _ in 0..<12 {
                if store.away || store.talking || typing { return }
                // Står den kvar på sant utan att man skriver händer inget förrän den har växlat.
                if focused { focused = false } else { focused = true }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    private var resting: Bool { !typing && store.draft.empty && store.draft.reply == nil && !dictation.on }
    private func lower() {
        focused = false
        guard typing else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var full: Bool { store.draft.attached >= FilePick.most }

    private func stopInput() {
        dictation.stop()
        placing?.cancel()
        placing = nil
    }

    private var plus: some View {
        Menu {
            // Tre i bredd, så att allt syns utan att menyn blir en lång lista.
            ControlGroup {
                Button("Kamera", systemImage: "camera.viewfinder") { store.look(here: true) }
                Button("Ring", systemImage: "phone") { Phone.shared.dial(store.at, demo: store.isDemo) }
                Button("Tolken", systemImage: "translate") { store.interpret() }
            }
            ControlGroup {
                Button("Räck över", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") { store.show(.cards(first: nil, from: nil)) }
                Button("Hitta hem", systemImage: "location.north.line") { store.show(.home) }
                Button("Min plats", systemImage: "mappin.and.ellipse") { place() }.disabled(placing != nil)
            }
            ControlGroup {
                Button("Bilder", systemImage: "photo.on.rectangle") { destination = store.at; choosing = true }.disabled(full)
                Button("Filer", systemImage: "doc") { destination = store.at; picking = true }.disabled(full)
                if ScanView.works { Button("Skanna", systemImage: "doc.viewfinder") { destination = store.at; scanning = true }.disabled(full) }
            }
            if store.travelling { travel }
        } label: {
            Glyph(kind: .plus).foregroundStyle(Look.muted).frame(width: 44, height: 44).contentShape(.rect)
        }
        // Plus och mikrofon sitter tätt, 37 punkter mellan mitten och mitten.
        .padding(.trailing, -7)
        .accessibilityLabel("Lägg till bild eller fil")
        .accessibilityHint("Öppnar också kameran, Tolken, korten och Hitta hem")
    }

    /// Bara på resan. Den tredje byts när man har kommit fram.
    private var travel: some View {
        ControlGroup {
            Button("Kassan", systemImage: "banknote") { store.sheet = .purse }
            Button("Papper", systemImage: "wallet.pass") { store.sheet = .papers }
            if let flight = store.flight(), flight.landar > Clock.now {
                Button("Flyget", systemImage: "airplane") { store.sheet = .flight(flight.id) }
            } else if let last = Arrival.stamps.last {
                Button("På plats", systemImage: "globe.asia.australia") { store.show(.arrival(last, fresh: false)) }
            } else {
                Button("Inför resan", systemImage: "suitcase") { store.sheet = .trip }
            }
        }
    }

    /// Skrivs i fältet i stället för att skickas, så att man kan fråga något om platsen.
    private func place() {
        guard placing == nil else { return }
        dictation.stop()
        let thread = store.at
        let current = store.session
        placing = Task {
            defer { if !Task.isCancelled { placing = nil } }
            do {
                let words = store.isDemo ? PlaceFinder.sentence("Via Garibaldi 12, Rom", .init(latitude: 41.88950, longitude: 12.46680)) : try await places.words()
                guard !Task.isCancelled, store.session == current, store.at == thread, store.paired else { return }
                let before = store.draft.text
                store.draft.text = before.isEmpty ? words : before + " " + words
                focused = true
            } catch {
                guard !Task.isCancelled, store.session == current, store.at == thread else { return }
                store.say((error as? LocalizedError)?.errorDescription ?? "Jag kan inte se var du är just nu.")
            }
        }
    }

    private var field: some View {
        let hint: String = store.draft.strike == nil ? "Meddela Duet" : "Vad är rätt?"
        return TextField("Meddela Duet", text: $store.draft.text, prompt: Text(hint).foregroundStyle(Look.muted), axis: .vertical)
            .font(Look.sans(17))
            .foregroundStyle(Look.ink)
            .tint(Look.accent)
            .lineLimit(1...6)
            .focused($focused)
            .padding(.vertical, 11)
            .padding(.leading, 15)
            .frame(minHeight: 44)
            .accessibilityIdentifier("skriv")
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { wide = $0 }
            .overlay(alignment: .leading) { counted }
    }

    // MARK: Räkna medan man skriver

    private var sum: QuickSum? {
        guard store.draft.reply == nil, store.draft.attached == 0 else { return nil }
        let local: String? = store.isDemo ? "VND" : QuickSum.currency(in: TimeZone.current.identifier)
        return QuickSum.read(store.draft.text, rates: store.rates, local: local)
    }

    /// Svaret står direkt efter det man har skrivit, eller på en egen rad när det inte får plats.
    private func fits(_ sum: QuickSum) -> Bool {
        let font = UIFont.systemFont(ofSize: Look.scaled(17, .body))
        let both: CGFloat = ((store.draft.text + sum.text) as NSString).size(withAttributes: [.font: font]).width
        return both + 32 < wide
    }

    @ViewBuilder private var counted: some View {
        if let sum, fits(sum) {
            HStack(spacing: 8) {
                Text(store.draft.text).font(Look.sans(17)).hidden()
                answer(sum)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.leading, 15)
            .transition(.opacity)
        }
    }

    /// Ett tryck lägger in hela raden, så att den går att skicka.
    private func answer(_ sum: QuickSum) -> some View {
        Button {
            Haptics.tap()
            store.draft.text = sum.full
        } label: {
            Text(sum.text)
                .font(Look.sans(17))
                .foregroundStyle(Look.accentText)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.22), value: sum.text)
                // Siffrorna rullar, men svaret följer texten utan att släpa.
                .geometryGroup()
                .contentShape(.rect)
        }
        .buttonStyle(Press())
        .accessibilityLabel(sum.spoken)
        .accessibilityHint("Lägger in hela raden i meddelandet")
    }

    private var mic: some View {
        Button {
            Haptics.tap()
            dictate()
        } label: {
            MicGlyph(on: dictation.on)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(Press())
        .accessibilityLabel(dictation.on ? "Sluta diktera" : "Diktera")
    }

    private var role: MorphKey.Role {
        // Mikrofonen ligger kvar tills man har pratat klart, så att man inte råkar skicka när man vill sluta.
        if dictation.on { return .mic }
        if !store.draft.empty { return .send }
        return store.here?.busy == true ? .stop : .mic
    }

    private var mainButton: some View {
        let role = self.role
        return Button {
            Haptics.tap()
            press(role)
        } label: {
            MorphKey(role: role, listening: dictation.on)
        }
        .buttonStyle(Press(scale: 0.88))
        .accessibilityLabel(role == .send ? "Skicka" : role == .stop ? "Stoppa" : dictation.on ? "Sluta diktera" : "Diktera")
        .accessibilityIdentifier("huvudknapp")
    }

    private func press(_ role: MorphKey.Role) {
        switch role {
        case .send:
            dictation.stop()
            store.send()
        case .stop: store.stop()
        case .mic: dictate()
        }
    }

    private func dictate() {
        if dictation.on { return dictation.stop() }
        stopInput()
        let thread = store.at
        let start = store.draft.text
        store.ready()
        dictation.start { words in
            store.drafts[thread, default: Draft()].text = (start.isEmpty ? "" : start + " ") + words
        } problem: { store.say($0) }
    }

    // MARK: Svar och bilder

    private func replyLine(_ message: Message) -> some View {
        HStack(spacing: 8) {
            if let strike = store.draft.strike {
                Text(strike).strikethrough(color: Look.accent).lineLimit(2).padding(.vertical, 8)
            } else {
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 13))
                Text(message.short(80)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { store.draft.reply = nil } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 40, height: 36).contentShape(.rect)
            }
            .accessibilityLabel(store.draft.strike == nil ? "Svara inte på det" : "Stryk det inte")
        }
        .font(Look.sans(14, relativeTo: .footnote))
        .foregroundStyle(Look.muted)
        .padding(.leading, 12)
        .background(Look.panel, in: .rect(cornerRadius: 15))
        .padding(.horizontal, 4)
        .padding(.bottom, 5)
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(Array(store.draft.photos.enumerated()), id: \.offset) { index, photo in
                    if let image = UIImage(data: photo.data) { thumb(image, index) }
                }
                ForEach(store.draft.files) { paper($0) }
            }
            .padding(8)
        }
        .scrollIndicators(.hidden)
    }

    private func paper(_ file: PickedFile) -> some View {
        FileChip(file: SentFile(name: file.name, url: nil, size: file.blob.data.count, sort: SentFile.sort(of: file.name)), mine: false)
            .frame(maxWidth: 216)
            .overlay(alignment: .topTrailing) {
                cross("Ta bort " + file.name) { store.draft.files.removeAll { $0 == file } }
            }
    }

    private func cross(_ label: String, _ remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 21))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Look.onInk, Look.ink)
                .frame(width: 36, height: 36)
        }
        .offset(x: 13, y: -13)
        .accessibilityLabel(label)
    }

    private func thumb(_ image: UIImage, _ index: Int) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 62, height: 62)
            .clipShape(.rect(cornerRadius: 14))
            .overlay(alignment: .topTrailing) {
                cross("Ta bort bilden") {
                    guard store.draft.photos.indices.contains(index) else { return }
                    store.draft.photos.remove(at: index)
                }
            }
            .accessibilityLabel("Vald bild")
    }

    private func load() {
        guard !picked.isEmpty else { return }
        let items = picked
        let thread = destination
        let current = store.session
        picked = []
        Task {
            for item in items {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    store.say("Den bilden går inte att läsa.")
                    continue
                }
                guard current == store.session else { return }
                await store.attach("Bild.jpg", data, to: thread, photo: true)
            }
        }
    }

    /// Högst 1600 punkter på längsta sidan. Ritas om, så att plats och annat dolt i bilden inte följer med.
    nonisolated static func shrink(_ image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let k = min(1, 1600 / longest)
        let size = CGSize(width: max(1, (image.size.width * k).rounded()), height: max(1, (image.size.height * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.8)
    }
}

/// Filväljaren och skannern för sig, så att Xcode hinner typkontrollera skrivfältet.
private struct FilePickers: ViewModifier {
    let store: Store
    let thread: String
    @Binding var picking: Bool
    @Binding var scanning: Bool

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $picking, allowedContentTypes: FilePick.types, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { Task { await store.attach(urls, to: thread) } }
            }
            .fullScreenCover(isPresented: $scanning) {
                ScanView { paper in
                    scanning = false
                    if let paper { Task { await store.attach("Skannat " + Clock.stamp + ".pdf", paper, to: thread) } }
                } problem: { text in
                    scanning = false
                    store.say(text)
                }
                .ignoresSafeArea()
            }
    }
}

/// Mikrofonen vrider sig undan medan en svart cirkel växer fram och pilen skjuts upp i den.
struct MorphKey: View {
    enum Role { case mic, send, stop }
    static let motion = Animation.spring(response: 0.4, dampingFraction: 0.62)

    private struct Ring {
        var scale = 0.8
        var opacity = 0.0
    }

    let role: Role
    let listening: Bool
    @State private var sparks = 0
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Look.accent, lineWidth: 2)
                .keyframeAnimator(initialValue: Ring(), trigger: sparks) { ring, value in
                    ring.scaleEffect(value.scale).opacity(value.opacity)
                } keyframes: { _ in
                    KeyframeTrack(\.scale) {
                        MoveKeyframe(0.8)
                        CubicKeyframe(1.35, duration: 0.5)
                    }
                    KeyframeTrack(\.opacity) {
                        MoveKeyframe(0.7)
                        CubicKeyframe(0, duration: 0.5)
                    }
                }
            Circle()
                .fill(Look.ink)
                .scaleEffect(role == .mic ? 0.15 : 1)
                .opacity(role == .mic ? 0 : 1)
            icon(MicGlyph(on: listening), shown: role == .mic, turn: 80, lift: -8)
            icon(symbol("arrow.up", 18), shown: role == .send, turn: -80, lift: 18)
            icon(symbol("stop.fill", 15), shown: role == .stop, turn: 0, lift: 0)
        }
        .frame(width: 44, height: 44)
        .contentShape(.circle)
        .animation(calm ? .easeOut(duration: 0.15) : Self.motion, value: role)
        .animation(.easeOut(duration: 0.15), value: listening)
        .onChange(of: role) { old, new in if old == .mic, new == .send, !calm { sparks += 1 } }
    }

    private func symbol(_ name: String, _ size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(Look.onInk)
    }

    private func icon(_ face: some View, shown: Bool, turn: Double, lift: CGFloat) -> some View {
        let away = !shown && !calm
        return face
            .rotationEffect(.degrees(away ? turn : 0))
            .scaleEffect(away ? 0.3 : 1)
            .offset(y: away ? lift : 0)
            .blur(radius: away ? 4 : 0)
            .opacity(shown ? 1 : 0)
    }
}

/// Grå i vila. Orange och ifylld medan den lyssnar, och då andas den.
struct MicGlyph: View {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Glyph(kind: .mic, full: on)
            .foregroundStyle(on ? Look.accent : Look.muted)
            .phaseAnimator(on && !calm ? [1, 0.45] : [1]) { face, light in face.opacity(light) } animation: { _ in .easeInOut(duration: 0.6) }
    }
}

/// Om man skriver i chattens fält. SwiftUI:s FocusState blir aldrig sann när menyn med plus ligger till höger om fältet
/// (iOS 26), och då varken breddades fältet eller gick ner när man tryckte ovanför. UIKit säger det säkert.
private struct Typing: ViewModifier {
    @Binding var on: Bool

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
                if Self.inChat(note.object) { on = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { note in
                if Self.inChat(note.object) { on = false }
            }
    }

    /// Fält i ark och helskärmar ovanpå chatten räknas inte.
    private static func inChat(_ object: Any?) -> Bool {
        guard let field = object as? UITextView else { return false }
        var next: UIResponder? = field
        while let at = next, !(at is UIViewController) { next = at.next }
        guard var page = next as? UIViewController else { return true }
        while let parent = page.parent { page = parent }
        return page.presentingViewController == nil
    }
}
