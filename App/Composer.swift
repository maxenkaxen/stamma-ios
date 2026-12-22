import PhotosUI
import SwiftUI
import UIKit

/// Skrivfältet: plus, text, diktering och en knapp som är Prata, Skicka eller Stoppa.
struct Composer: View {
    @Bindable var store: Store
    @FocusState private var focused: Bool
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosing = false
    @State private var camera = false
    @State private var dictation = Dictation()

    var body: some View {
        VStack(spacing: 0) {
            if let reply = store.draft.reply { replyLine(reply) }
            if !store.draft.photos.isEmpty { pictures }
            HStack(alignment: .bottom, spacing: 0) {
                plus
                field
                if store.draft.empty || dictation.on { mic }
                mainButton
            }
        }
        .padding(5)
        .glassEffect(.regular, in: .rect(cornerRadius: 27))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(Look.spring, value: store.draft.photos.count)
        .animation(Look.spring, value: store.draft.reply?.id)
        .photosPicker(isPresented: $choosing, selection: $picked, maxSelectionCount: max(1, 4 - store.draft.photos.count), matching: .images)
        .onChange(of: picked) { load() }
        .fullScreenCover(isPresented: $camera) {
            CameraView { image in
                camera = false
                if let image { add(image, to: store.at) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: store.at) { dictation.stop() }
        .onChange(of: store.talking) { if store.talking { dictation.stop(); focused = false } }
        .onDisappear { dictation.stop() }
        .onChange(of: store.draft.reply?.id) { if store.draft.reply != nil { focused = true } }
        .onChange(of: store.menuOpen) { if store.menuOpen { focused = false } }
    }

    private var plus: some View {
        Menu {
            Button("Välj bilder", systemImage: "photo.on.rectangle") { choosing = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Ta en bild", systemImage: "camera") { camera = true }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 20, weight: .medium)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .foregroundStyle(Look.ink)
        .disabled(store.draft.photos.count >= 4)
        .accessibilityLabel("Lägg till bild")
    }

    private var field: some View {
        TextField("Meddelande", text: $store.draft.text, axis: .vertical)
            .font(Look.sans(17))
            .foregroundStyle(Look.ink)
            .tint(Look.accent)
            .lineLimit(1...6)
            .focused($focused)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .accessibilityIdentifier("skriv")
    }

    private var mic: some View {
        Button {
            Haptics.tap()
            dictate()
        } label: {
            Image(systemName: dictation.on ? "mic.fill" : "mic")
                .font(.system(size: 19))
                .foregroundStyle(dictation.on ? Look.accent : Look.ink)
                .symbolEffect(.pulse, isActive: dictation.on)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(Press())
        .accessibilityLabel(dictation.on ? "Sluta diktera" : "Diktera")
    }

    private enum Role { case talk, send, stop }
    private var role: Role {
        if !store.draft.empty { return .send }
        return store.here?.busy == true ? .stop : .talk
    }

    private var mainButton: some View {
        let role = self.role
        return Button {
            Haptics.tap()
            press(role)
        } label: {
            Image(systemName: role == .send ? "arrow.up" : role == .stop ? "stop.fill" : "waveform")
                .font(.system(size: role == .stop ? 15 : 18, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(Look.onInk)
                .frame(width: 44, height: 44)
                .background(Look.ink, in: .circle)
        }
        .buttonStyle(Press(scale: 0.9))
        .animation(Look.spring, value: role)
        .padding(.leading, 2)
        .accessibilityLabel(role == .send ? "Skicka" : role == .stop ? "Stoppa" : "Prata")
        .accessibilityIdentifier("huvudknapp")
    }

    private func press(_ role: Role) {
        switch role {
        case .send:
            dictation.stop()
            store.send()
        case .stop: store.stop()
        case .talk:
            focused = false
            dictation.stop()
            store.talking = true
        }
    }

    private func dictate() {
        if dictation.on { return dictation.stop() }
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
        .foregroundStyle(Look.muted)
        .padding(.leading, 12)
        .background(Look.panel, in: .rect(cornerRadius: 15))
        .padding(.horizontal, 4)
        .padding(.bottom, 5)
    }

    private var pictures: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(Array(store.draft.photos.enumerated()), id: \.offset) { index, data in
                    if let image = UIImage(data: data) { thumb(image, index) }
                }
            }
            .padding(8)
        }
        .scrollIndicators(.hidden)
    }

    private func thumb(_ image: UIImage, _ index: Int) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 62, height: 62)
            .clipShape(.rect(cornerRadius: 14))
            .overlay(alignment: .topTrailing) {
                Button {
                    guard store.draft.photos.indices.contains(index) else { return }
                    store.draft.photos.remove(at: index)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 21))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Look.onInk, Look.ink)
                        .frame(width: 36, height: 36)
                }
                .offset(x: 13, y: -13)
                .accessibilityLabel("Ta bort bilden")
            }
            .accessibilityLabel("Vald bild")
    }

    private func load() {
        guard !picked.isEmpty else { return }
        let items = picked
        let thread = store.at
        picked = []
        Task {
            for item in items {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    store.say("Den bilden går inte att läsa.")
                    continue
                }
                add(image, to: thread)
            }
        }
    }

    private func add(_ image: UIImage, to thread: String) {
        guard store.threads[thread] != nil, let data = Self.shrink(image), store.drafts[thread, default: Draft()].photos.count < 4 else { return }
        store.drafts[thread, default: Draft()].photos.append(data)
    }

    /// Högst 1600 punkter på längsta sidan. Ritas om, så att plats och annat dolt i bilden inte följer med.
    static func shrink(_ image: UIImage) -> Data? {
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
