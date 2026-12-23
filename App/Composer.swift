import PhotosUI
import SwiftUI
import UIKit

/// Skrivfältet: plus, text och en mikrofon som blir Skicka när man har skrivit något.
struct Composer: View {
    @Bindable var store: Store
    @FocusState private var focused: Bool
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosing = false
    @State private var camera = false
    @State private var cameraSession = 0
    @State private var reading = false
    @State private var places = PlaceFinder()
    @State private var placing: Task<Void, Never>?
    @State private var picking = false
    @State private var scanning = false
    @State private var destination = ChatThread.mainID
    @State private var dictation = Dictation()

    // Delad i två, så att Xcode hinner typkontrollera den.
    private var bar: some View {
        VStack(spacing: 0) {
            if let reply = store.draft.reply { replyLine(reply) }
            if store.draft.attached > 0 { attachments }
            HStack(alignment: .bottom, spacing: 0) {
                field
                plus
                if role == .stop { mic.transition(.scale(scale: 0.4).combined(with: .opacity)) }
                mainButton
            }
        }
        .padding(4)
        .background(Look.field, in: .rect(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(Look.fieldEdge, lineWidth: 1.5).allowsHitTesting(false) }
        .shadow(color: Look.shade.opacity(0.22), radius: 14, y: 6)
        // Kort i vila, hela bredden när man skriver.
        .padding(.horizontal, resting ? 36 : 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(Look.glide, value: resting)
        .animation(MorphKey.motion, value: role)
        .animation(Look.spring, value: store.draft.attached)
        .animation(Look.spring, value: store.draft.reply?.id)
    }

    var body: some View {
        bar
        .photosPicker(isPresented: $choosing, selection: $picked, maxSelectionCount: max(1, FilePick.most - store.draft.attached), matching: .images)
        .onChange(of: picked) { load() }
        .modifier(FilePickers(store: store, thread: destination, picking: $picking, scanning: $scanning))
        .fullScreenCover(isPresented: $camera) {
            CameraView { image in
                guard camera else { return }
                camera = false
                defer { reading = false }
                guard cameraSession == store.session, let image else { return }
                guard let data = Self.shrink(image) else { return store.say("Den bilden går inte att läsa.") }
                keep(Blob(data))
            }
            .ignoresSafeArea()
        }
        .onChange(of: store.at) { stopInput() }
        .onChange(of: store.talking) { if store.talking { stopInput(); focused = false } }
        .onChange(of: store.interpreting) { if store.interpreting { stopInput(); focused = false } }
        .onChange(of: Phone.shared.live) { if Phone.shared.live { stopInput() } }
        .onDisappear { stopInput() }
        .onChange(of: store.draft.reply?.id) { if store.draft.reply != nil { focused = true } }
        .onChange(of: store.menuOpen) { if store.menuOpen { focused = false } }
        .onChange(of: store.tappedAway) { focused = false }
        .onChange(of: store.writing, initial: true) {
            guard store.writing else { return }
            store.writing = false
            Task {
                // Tangentbordet kommer inte fram medan ett ark stängs eller appen öppnas.
                try? await Task.sleep(for: .milliseconds(400))
                if !store.interpreting, !store.talking { focused = true }
            }
        }
    }

    private var resting: Bool { !focused && store.draft.empty && store.draft.reply == nil && !dictation.on }
    private var full: Bool { store.draft.attached >= FilePick.most }

    private func stopInput() {
        dictation.stop()
        placing?.cancel()
        placing = nil
    }

    private var plus: some View {
        Menu {
            let canShoot = UIImagePickerController.isSourceTypeAvailable(.camera)
            Section {
                Button("Ring Duet", systemImage: "phone") { Phone.shared.dial(store.at, demo: store.isDemo) }
                Button("Tolken", systemImage: "translate") { store.interpret() }
                if canShoot { Button("Översätt en skylt eller meny", systemImage: "text.viewfinder") { shoot(reading: true) }.disabled(full) }
            }
            Button("Välj bilder", systemImage: "photo.on.rectangle") { destination = store.at; choosing = true }.disabled(full)
            if canShoot { Button("Ta en bild", systemImage: "camera") { shoot(reading: false) }.disabled(full) }
            Button("Min plats", systemImage: "location") { place() }.disabled(placing != nil)
            Button("Välj filer", systemImage: "doc") { destination = store.at; picking = true }.disabled(full)
            if ScanView.works { Button("Skanna papper", systemImage: "doc.viewfinder") { destination = store.at; scanning = true }.disabled(full) }
        } label: {
            Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .foregroundStyle(Look.fieldText)
        .accessibilityLabel("Lägg till bild eller fil")
        .accessibilityHint("Öppnar också Tolken och Min plats")
    }

    private func shoot(reading: Bool) {
        stopInput()
        destination = store.at
        cameraSession = store.session
        self.reading = reading
        camera = true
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

    private func keep(_ photo: Blob) {
        let before = store.drafts[destination] ?? Draft()
        store.attach(photo, name: nil, to: destination)
        guard reading, destination == store.at, store.draft.photos.count > before.photos.count else { return }
        let ask = "Översätt det som står på bilden till svenska."
        if before.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { store.draft.text = ask }
        // Hade man redan börjat skriva något får man skicka det själv.
        if before.empty, before.reply == nil { store.send() }
    }

    private var field: some View {
        TextField("Meddela Duet", text: $store.draft.text, prompt: Text("Meddela Duet").foregroundStyle(Look.fieldText.opacity(0.8)), axis: .vertical)
            .font(Look.sans(17))
            .foregroundStyle(.white)
            .tint(Look.accent)
            .lineLimit(1...6)
            .focused($focused)
            .padding(.vertical, 11)
            .padding(.leading, 17)
            .frame(minHeight: 44)
            .accessibilityIdentifier("skriv")
    }

    private var mic: some View {
        Button {
            Haptics.tap()
            dictate()
        } label: {
            Image(systemName: dictation.on ? "mic.fill" : "mic")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(dictation.on ? Look.accent : Look.fieldText)
                .symbolEffect(.pulse, isActive: dictation.on)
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
        dictation.start { words in
            store.drafts[thread, default: Draft()].text = (start.isEmpty ? "" : start + " ") + words
        } problem: { store.say($0) }
    }

    // MARK: Svar och bilder

    private func replyLine(_ message: Message) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left").font(.system(size: 13))
            Text(DocText.plain(message.text, limit: 80)).lineLimit(1)
            Spacer(minLength: 0)
            Button { store.draft.reply = nil } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 40, height: 36).contentShape(.rect)
            }
            .accessibilityLabel("Svara inte på det")
        }
        .font(Look.sans(14, relativeTo: .footnote))
        .foregroundStyle(Look.fieldText)
        .padding(.leading, 14)
        .background(.white.opacity(0.09), in: .rect(cornerRadius: 21))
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
        return small.jpegData(compressionQuality: 0.85)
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

/// Mikrofonen vrider sig undan medan en vit cirkel växer fram och pilen skjuts upp i den.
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
                .fill(.white)
                .scaleEffect(role == .mic ? 0.15 : 1)
                .opacity(role == .mic ? 0 : 1)
            icon("mic", size: 19, shown: role == .mic && !listening, still: role == .mic, turn: 80, lift: -8, color: Look.fieldText)
            icon("mic.fill", size: 19, shown: role == .mic && listening, still: role == .mic, turn: 80, lift: -8, color: Look.accent)
                .symbolEffect(.pulse, isActive: role == .mic && listening)
            icon("arrow.up", size: 18, shown: role == .send, turn: -80, lift: 18, color: Look.field)
            icon("stop.fill", size: 15, shown: role == .stop, turn: 0, lift: 0, color: Look.field)
        }
        .frame(width: 44, height: 44)
        .contentShape(.circle)
        .animation(calm ? .easeOut(duration: 0.15) : Self.motion, value: role)
        .animation(.easeOut(duration: 0.15), value: listening)
        .onChange(of: role) { old, new in if old == .mic, new == .send, !calm { sparks += 1 } }
    }

    /// `still` när bara fyllnaden byts och ikonen ska ligga kvar.
    private func icon(_ symbol: String, size: CGFloat, shown: Bool, still: Bool = false, turn: Double, lift: CGFloat, color: Color) -> some View {
        let away = !shown && !still && !calm
        return Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .rotationEffect(.degrees(away ? turn : 0))
            .scaleEffect(away ? 0.3 : 1)
            .offset(y: away ? lift : 0)
            .blur(radius: away ? 4 : 0)
            .opacity(shown ? 1 : 0)
    }
}

struct CameraView: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
