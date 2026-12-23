import PDFKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

// MARK: Filer i samtalet

/// En fil som en liten bricka: vad det är, vad den heter och hur stor den är.
struct FileChip: View {
    let file: SentFile
    var mine = true
    var opening = false

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: file.symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Look.accentText)
                .frame(width: 38, height: 38)
                .background(Look.card.opacity(mine ? 0.55 : 1), in: .rect(cornerRadius: 12))
                .overlay { if opening { ProgressView().controlSize(.small) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(Look.sans(15.5, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Look.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file.about)
                    .font(Look.sans(13, relativeTo: .caption))
                    .foregroundStyle(Look.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .background(mine ? Look.mine : Look.bubble, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}

struct SentFiles: View {
    let store: Store
    let message: Message
    let files: [SentFile]
    @State private var opening: String?

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                Button {
                    guard opening == nil else { return }
                    opening = file.name
                    Task {
                        await store.peek(file, of: message)
                        opening = nil
                    }
                } label: {
                    FileChip(file: file, mine: message.mine, opening: opening == file.name)
                }
                .buttonStyle(Press(scale: 0.97))
                .accessibilityHint("Öppnar filen")
            }
        }
        .frame(maxWidth: 272)
    }
}

extension Store {
    /// Öppnar en fil i telefonens egen visare, där man kan zooma, dela och spara.
    func peek(_ file: SentFile, of message: Message) async {
        var data: Data?
        if let path = file.url {
            data = await fetch(path)
        } else {
            data = outbox.first { $0.id == message.row }?.draft.files.first { $0.name == file.name }?.blob.data
        }
        guard let data, let url = Peek.write(data, file.name) else { return say(offline ? "Filen öppnas när nätet är tillbaka." : "Filen går inte att öppna.") }
        show([url], first: url)
    }

    /// Bilderna i ett meddelande, i storlek som man kan bläddra och zooma i.
    func peek(_ paths: [String], first: Int) async {
        var urls: [URL] = []
        var chosen: URL?
        for (index, path) in paths.enumerated() {
            guard let data = await fetch(path), let url = Peek.write(data, "Bild \(index + 1).jpg") else { continue }
            urls.append(url)
            if index == first { chosen = url }
        }
        guard let chosen else { return say(offline ? "Bilden öppnas när nätet är tillbaka." : "Bilden går inte att öppna.") }
        show(urls, first: chosen)
    }

    /// En bild eller fil från servern. Det som har hämtats en gång finns kvar i telefonen.
    func fetch(_ path: String) async -> Data? {
        if path.hasPrefix("data:"), let comma = path.firstIndex(of: ",") {
            return Data(base64Encoded: String(path[path.index(after: comma)...]))
        }
        guard path.hasPrefix("/api/files/") else { return nil }
        if !isDemo, let kept = await PictureShelf.load(path) { return kept }
        guard let data = try? await backend?.file(path) else { return nil }
        if !isDemo { PictureShelf.save(data, path) }
        return data
    }
}

enum Peek {
    /// Egen mapp varje gång, så att filen behåller sitt namn utan att krocka med en annan.
    static func write(_ data: Data, _ name: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("visa/" + UUID().uuidString, isDirectory: true)
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent(clean.isEmpty ? "Fil" : clean)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            return url
        } catch { return nil }
    }

    static func clear() { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("visa")) }
}

// MARK: Välja och skanna

enum FilePick {
    static let most = 4
    static let biggest = 15_000_000
    static let together = 20_000_000

    static let types: [UTType] = [.pdf, .plainText, .commaSeparatedText, .json, .xml, .html, .sourceCode, .image]
        + ["docx", "xlsx", "pptx", "md"].compactMap { UTType(filenameExtension: $0) }

    enum Problem: LocalizedError {
        case unreadable(String), big(String), empty(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "\(name) går inte att läsa."
            case .big(let name): "\(name) är för stor. Högst 15 MB per fil."
            case .empty(let name): "\(name) är tom."
            }
        }
    }

    /// Läser en fil från Filer eller från Dela. Körs utanför gränssnittet.
    nonisolated static func read(_ url: URL) throws -> (name: String, data: Data) {
        let name = url.lastPathComponent
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > biggest { throw Problem.big(name) }
        var found: Data?
        var trouble: NSError?
        // Filer i iCloud hämtas ner först.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &trouble) { found = try? Data(contentsOf: $0) }
        guard let data = found else { throw Problem.unreadable(name) }
        guard !data.isEmpty else { throw Problem.empty(name) }
        guard data.count <= biggest else { throw Problem.big(name) }
        return (name, data)
    }
}

extension Store {
    /// Lägger en fil i utkastet. Bilder blir vanliga bilder.
    func attach(_ name: String, _ data: Data, to thread: String) {
        guard threads[thread] != nil else { return }
        guard drafts[thread, default: Draft()].attached < FilePick.most else { return say("Högst fyra bilder och filer åt gången.") }
        let kind = UTType(filenameExtension: (name as NSString).pathExtension)
        if kind?.conforms(to: .image) == true, let image = UIImage(data: data), let small = Composer.shrink(image) {
            drafts[thread, default: Draft()].photos.append(Blob(small))
            return
        }
        let already = drafts[thread, default: Draft()].files
        guard already.reduce(data.count, { $0 + $1.blob.data.count }) <= FilePick.together else { return say("Filerna är för stora tillsammans. Skicka dem var för sig.") }
        let file = PickedFile(name: name, blob: Blob(data))
        guard !already.contains(file) else { return }
        drafts[thread, default: Draft()].files.append(file)
    }

    func attach(_ urls: [URL], to thread: String) async {
        for url in urls.prefix(FilePick.most) {
            do {
                let file = try await Task.detached(priority: .userInitiated) { try FilePick.read(url) }.value
                attach(file.name, file.data, to: thread)
            } catch { say((error as? LocalizedError)?.errorDescription ?? "Filen går inte att läsa.") }
        }
    }
}

/// Telefonens egen skanner. Sidorna blir en PDF.
struct ScanView: UIViewControllerRepresentable {
    let done: (Data?) -> Void

    static var works: Bool { VNDocumentCameraViewController.isSupported }

    func makeCoordinator() -> Coordinator { Coordinator(done) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (Data?) -> Void
        init(_ done: @escaping (Data?) -> Void) { self.done = done }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let paper = PDFDocument()
            for index in 0..<min(scan.pageCount, 30) {
                autoreleasepool {
                    guard let small = Composer.shrink(scan.imageOfPage(at: index)), let image = UIImage(data: small), let page = PDFPage(image: image) else { return }
                    paper.insert(page, at: paper.pageCount)
                }
            }
            done(paper.pageCount > 0 ? paper.dataRepresentation() : nil)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { done(nil) }
    }
}

// MARK: Dokument som PDF

@MainActor
enum Paper {
    /// A4 med samma typsnitt och färger som i appen, alltid ljus.
    static func pdf(_ doc: Doc) -> URL? {
        let page = CGSize(width: 595, height: 842)
        let margin: CGFloat = 46
        let wide = page.width - margin * 2
        // Varje stycke ritas för sig, så att en sidbrytning aldrig går mitt i en rad.
        var parts: [AnyView] = [AnyView(Text(doc.title).font(.system(size: 26, weight: .medium, design: .serif)).padding(.bottom, 14))]
        parts += DocBody.pieces(doc.text)
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        var y: CGFloat = 0
        var open = false
        func turn() {
            if open { pdf.endPDFPage() }
            pdf.beginPDFPage(nil)
            open = true
            y = margin
        }
        turn()
        for part in parts {
            let renderer = ImageRenderer(content: part
                .frame(width: wide, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Look.ink)
                .environment(\.colorScheme, .light)
                .environment(\.dynamicTypeSize, .medium))
            renderer.proposedSize = ProposedViewSize(width: wide, height: nil)
            renderer.render { size, draw in
                let room = page.height - margin * 2
                // Något som är högre än en hel sida krymps så att det får plats.
                let scale = min(1, room / max(1, size.height))
                let height = size.height * scale
                if y > margin, y + height > page.height - margin { turn() }
                pdf.saveGState()
                pdf.translateBy(x: margin, y: page.height - y - height)
                pdf.scaleBy(x: scale, y: scale)
                draw(pdf)
                pdf.restoreGState()
                y += height
            }
        }
        if open { pdf.endPDFPage() }
        pdf.closePDF()
        return Peek.write(data as Data, String(doc.title.prefix(60)) + ".pdf")
    }
}

/// Delar en fil som görs först när man ber om den.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: Visa stort

/// Det man vill visa upp för någon annan: en adress för en taxichaufför eller en beställning. En rad per sida, så stor den får plats.
struct BigText: View {
    let lines: [String]
    let close: () -> Void
    @State private var at = 0
    @State private var turned = false
    @State private var bright: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            Look.page.ignoresSafeArea()
            TabView(selection: $at) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(.system(size: 76, weight: .medium, design: .serif))
                        .minimumScaleFactor(0.22)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Look.ink)
                        .textSelection(.enabled)
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .rotationEffect(.degrees(turned ? 180 : 0))
            .animation(calm ? nil : Look.spring, value: turned)
        }
        .safeAreaInset(edge: .top) {
            HStack {
                RoundButton(symbol: "xmark", label: "Stäng", action: close)
                Spacer()
                if lines.count > 1 {
                    Text("\(at + 1) av \(lines.count)").font(Look.sans(15, .medium)).foregroundStyle(Look.muted).monospacedDigit()
                    Spacer()
                }
                RoundButton(symbol: "arrow.trianglehead.2.clockwise.rotate.90", label: "Vänd mot den som sitter mittemot") {
                    Haptics.tap()
                    turned.toggle()
                }
            }
            .padding(.horizontal, 15)
            .padding(.top, 10)
        }
        .onAppear {
            // Läsbart även i solen.
            let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
            bright = screen?.brightness
            screen?.brightness = 1
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            if let bright { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first?.brightness = bright }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Raderna i ett dokument eller ett meddelande, utan tecken för rubriker och listor.
    static func lines(of text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { DocText.plain($0, limit: 400).trimmingCharacters(in: .whitespaces) }
            .filter { line in line.contains { $0.isLetter || $0.isNumber } }
    }
}
