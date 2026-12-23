import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Dela till Duet från vilken app som helst: en sida, en text, bilder eller filer.
@objc(ShareController)
final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let share = Share(items: extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: ShareView(share: share))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

@MainActor @Observable
final class Share {
    struct Thing: Identifiable {
        let id = UUID()
        let name: String
        let picture: UIImage?
        let data: Data
    }
    enum Phase: Equatable { case loading, ready, sending, sent, kept, failed(String) }

    private(set) var phase = Phase.loading
    private(set) var things: [Thing] = []
    /// Sidan eller texten som delades.
    private(set) var link: URL?
    private(set) var quote = ""
    private(set) var note: String?
    var words = ""
    var thread = "allt"
    let threads: [ThreadName]
    let close: () -> Void
    private let id = "d" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    private static let most = 4
    private static let biggest = 15_000_000
    private static let together = 20_000_000

    init(items: [NSExtensionItem], close: @escaping () -> Void) {
        self.close = close
        threads = Common.read([ThreadName].self, ThreadName.file) ?? [ThreadName(id: "allt", title: "Allt")]
        guard Keychain.load() != nil else {
            phase = .failed("Öppna Duet en gång och försök sedan igen.")
            return
        }
        Task { await read(items) }
    }

    /// Påhittat innehåll till byggets bilder.
    init(demo: Void) {
        close = {}
        threads = [ThreadName(id: "allt", title: "Allt"), ThreadName(id: "rom", title: "Rom i februari"), ThreadName(id: "cykel", title: "Cykeln")]
        link = URL(string: "https://trattoria.example/meny")
        quote = "Trattoria da Vera: meny för våren"
        phase = .ready
    }

    var ready: Bool { phase == .ready || (failed && canSend) }
    var failed: Bool { if case .failed = phase { true } else { false } }
    private var canSend: Bool { !things.isEmpty || !message.isEmpty }

    private var message: String {
        [words.trimmingCharacters(in: .whitespacesAndNewlines), quote, link?.absoluteString ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func send() {
        guard ready, let server = Keychain.load() else { return }
        phase = .sending
        let pieces = things.map { (name: $0.name, picture: $0.picture != nil, data: $0.data) }
        let text = message
        // Lägg det i den delade mappen först. Stängs arket eller tappas nätet skickar appen det i stället, med samma id.
        let parcel = Parcel.pack(id: id, thread: thread, text: text, pieces: pieces)
        Task {
            do {
                try await server.load("POST", "/api/threads/\(thread)/messages", Parcel.body(id: id, text: text, pieces: pieces))
                parcel?.remove()
                phase = .sent
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                try? await Task.sleep(for: .milliseconds(850))
                close()
            } catch ServerError.refused(_, let why) {
                parcel?.remove()
                phase = .failed(why)
            } catch {
                guard parcel != nil else { return phase = .failed(error.localizedDescription) }
                phase = .kept
                try? await Task.sleep(for: .seconds(1.8))
                close()
            }
        }
    }

    // MARK: Det som delades

    private func read(_ items: [NSExtensionItem]) async {
        var skipped = false
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    guard things.count < Self.most, let file = await Self.file(provider, .image), let small = Self.shrink(file.data) else { skipped = true; continue }
                    things.append(Thing(name: file.name, picture: UIImage(data: small), data: small))
                } else if let url = await Self.link(provider) {
                    if url.isFileURL {
                        if !add((try? Data(contentsOf: url)).map { (url.lastPathComponent, $0) }) { skipped = true }
                    } else { link = url }
                } else if provider.registeredTypeIdentifiers.count == 1 || !provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: { $0.conforms(to: .data) && $0 != .plainText }) {
                    if !add(await Self.file(provider, type)) { skipped = true }
                } else if let text = await Self.text(provider) {
                    quote = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100_000))
                }
            }
            // Safari skickar sidans titel här.
            if quote.isEmpty, let title = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != link?.absoluteString {
                quote = String(title.prefix(20_000))
            }
        }
        if let link, quote == link.absoluteString { quote = "" }
        if skipped { note = "Allt fick inte plats. Högst fyra bilder och filer, 15 MB var." }
        phase = canSend ? .ready : .failed("Det här går inte att skicka till Duet.")
    }

    private func add(_ file: (name: String, data: Data)?) -> Bool {
        guard let file, things.count < Self.most, file.data.count <= Self.biggest,
              things.reduce(file.data.count, { $0 + $1.data.count }) <= Self.together else { return false }
        things.append(Thing(name: file.name, picture: nil, data: file.data))
        return true
    }

    private static func file(_ provider: NSItemProvider, _ type: UTType) async -> (name: String, data: Data)? {
        let suggested = provider.suggestedName
        return await withCheckedContinuation { answer in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 60_000_000,
                      let data = try? Data(contentsOf: url) else { return answer.resume(returning: nil) }
                var name = suggested ?? url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty { name += "." + url.pathExtension }
                answer.resume(returning: (name, data))
            }
        }
    }

    private static func link(_ provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), provider.canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { answer in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in answer.resume(returning: url) }
        }
    }

    private static func text(_ provider: NSItemProvider) async -> String? {
        guard provider.canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { answer in
            _ = provider.loadObject(ofClass: String.self) { text, _ in answer.resume(returning: text) }
        }
    }

    /// Högst 1600 punkter, utan plats och annat dolt. Läses direkt i rätt storlek, för ett tillägg får lite minne.
    private static func shrink(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: image.width, height: image.height)
        // Ritas på vitt, annars blir genomskinliga bilder svarta.
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.85)
    }
}

// MARK: Arket

struct ShareView: View {
    @Bindable var share: Share
    @FocusState private var writing: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    private var gone: Bool { share.phase == .sent }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content
                        .scaleEffect(gone && !calm ? 0.05 : 1, anchor: .top)
                        .offset(y: gone && !calm ? -70 : 0)
                        .opacity(gone ? 0 : 1)
                    if let note = share.note { Text(note).font(Look.sans(14)).foregroundStyle(Look.muted) }
                    if case .failed(let why) = share.phase { Text(why).font(Look.sans(15)).foregroundStyle(Look.red) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            if share.phase != .sent, share.phase != .kept { foot }
        }
        .foregroundStyle(Look.ink)
        .background(Look.page.ignoresSafeArea())
        .animation(calm ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.82), value: share.phase)
        .environment(\.locale, Locale(identifier: "sv_SE"))
    }

    private var header: some View {
        ZStack {
            VStack(spacing: 4) {
                Caught(caught: gone)
                Text(title).font(Look.serif(18, .semibold)).contentTransition(.opacity)
            }
            HStack {
                Button { share.close() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .medium)).frame(width: 44, height: 44).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stäng")
                Spacer()
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(height: 118)
        .padding(.horizontal, 10)
        .padding(.top, 10)
    }

    private var title: String {
        switch share.phase {
        case .sent: "Jag har det"
        case .kept: "Skickas när nätet är tillbaka"
        default: "Till Duet"
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !share.things.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) { ForEach(share.things) { thing($0) } }
                }
                .scrollIndicators(.hidden)
            }
            if !share.quote.isEmpty || share.link != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if !share.quote.isEmpty { Text(share.quote).font(Look.serif(17)).lineLimit(5) }
                    if let host = share.link?.host() { Label(host, systemImage: "link").font(Look.sans(14)).foregroundStyle(Look.muted).lineLimit(1) }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Look.card, in: .rect(cornerRadius: 22))
            }
            if share.phase == .loading { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
        }
    }

    @ViewBuilder private func thing(_ thing: Share.Thing) -> some View {
        if let picture = thing.picture {
            Image(uiImage: picture).resizable().scaledToFill().frame(width: 132, height: 132).clipShape(.rect(cornerRadius: 22)).accessibilityLabel("Bild")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "doc.text").font(.system(size: 22)).foregroundStyle(Look.accentText)
                Spacer(minLength: 0)
                Text(thing.name).font(Look.sans(14, .medium)).lineLimit(2)
                Text(ByteCountFormatter.string(fromByteCount: Int64(thing.data.count), countStyle: .file)).font(Look.sans(12)).foregroundStyle(Look.muted)
            }
            .padding(14)
            .frame(width: 164, height: 132, alignment: .leading)
            .background(Look.card, in: .rect(cornerRadius: 22))
        }
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: 12) {
            if share.threads.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(share.threads) { chip($0) } }.padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Vad ska jag göra med det?", text: $share.words, axis: .vertical)
                    .font(Look.sans(17))
                    .lineLimit(1...5)
                    .focused($writing)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Look.bubble, in: .rect(cornerRadius: 24))
                Button { writing = false; share.send() } label: {
                    Group {
                        if share.phase == .sending { ProgressView().tint(Look.onInk) } else { Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold)) }
                    }
                    .foregroundStyle(Look.onInk)
                    .frame(width: 46, height: 46)
                    .background(Look.ink, in: .circle)
                }
                .buttonStyle(.plain)
                .disabled(!share.ready)
                .opacity(share.ready || share.phase == .sending ? 1 : 0.35)
                .accessibilityLabel("Skicka")
            }
            .padding(.horizontal, 20)
        }
        .padding(.vertical, 12)
    }

    private func chip(_ thread: ThreadName) -> some View {
        let on = share.thread == thread.id
        return Button { share.thread = thread.id } label: {
            Text(thread.title)
                .font(Look.sans(15, .medium))
                .lineLimit(1)
                .foregroundStyle(on ? Look.onInk : Look.ink)
                .padding(.horizontal, 15)
                .frame(minHeight: 38)
                .background(on ? Look.ink : Look.card, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Figuren tar emot det man skickar: den sväller till när paketet når fram.
private struct Caught: View {
    let caught: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            Circle().fill(Look.accent).frame(width: 46, height: 46)
            CurlLine(turn: nil).stroke(Look.ink, style: StrokeStyle(lineWidth: 5.6, lineCap: .round, lineJoin: .round)).frame(width: 70, height: 70)
        }
        .keyframeAnimator(initialValue: 1.0, trigger: caught) { view, size in
            view.scaleEffect(calm ? 1 : size)
        } keyframes: { _ in
            CubicKeyframe(1.0, duration: 0.16)
            SpringKeyframe(1.32, duration: 0.18, spring: .snappy)
            SpringKeyframe(1.0, duration: 0.5, spring: .bouncy)
        }
        .frame(height: 74)
        .accessibilityHidden(true)
    }
}
