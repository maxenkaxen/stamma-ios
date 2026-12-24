import ImageIO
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
            ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                Button {
                    guard opening == nil else { return }
                    opening = file.name
                    Task {
                        await store.peek(file, of: message, index: index)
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
    func peek(_ file: SentFile, of message: Message, index: Int) async {
        let current = session
        var data: Data?
        if let path = file.url {
            data = await fetch(path)
        } else {
            data = outbox.first { $0.id == message.row }?.draft.files.dropFirst(index).first?.blob.data
        }
        guard current == session else { return }
        guard let data, let url = Peek.write(data, file.name) else { return say(offline ? "Filen öppnas när nätet är tillbaka." : "Filen går inte att öppna.") }
        show([url], first: url)
    }

    /// Bilderna i ett meddelande, i storlek som man kan bläddra och zooma i.
    func peek(_ paths: [String], first: Int) async {
        let current = session
        var urls: [URL] = []
        var chosen: URL?
        for (index, path) in paths.enumerated() {
            guard current == session else { break }
            guard let data = await fetch(path), let url = Peek.write(data, "Bild \(index + 1).jpg") else { continue }
            urls.append(url)
            if index == first { chosen = url }
        }
        guard current == session, let chosen else {
            Peek.remove(urls)
            return say(offline ? "Bilden öppnas när nätet är tillbaka." : "Bilden går inte att öppna.")
        }
        show(urls, first: chosen)
    }

    /// En bild eller fil från servern. Det som har hämtats en gång finns kvar i telefonen.
    func fetch(_ path: String) async -> Data? {
        let current = session
        if path.hasPrefix(OwnPictures.mark) { return OwnPictures.data(path) }
        guard path.hasPrefix("/api/files/") else { return nil }
        if !isDemo, let kept = await PictureShelf.load(path) { return kept }
        guard current == session, let data = try? await backend?.file(path), current == session else { return nil }
        if !isDemo { PictureShelf.save(data, path) }
        return data
    }

    /// Allt jag har skickat, det nyaste först. Bilderna får inte tränga undan filerna.
    var papers: [SavedFile] {
        var seen: Set<String> = []
        let sent = messages.values.joined().flatMap(\.papers)
        let all = (sent + oldPapers).sorted { $0.at > $1.at }.filter { seen.insert($0.path).inserted }
        let files = all.filter { !$0.isPicture }.prefix(60), pictures = all.filter(\.isPicture).prefix(40)
        return (files + pictures).sorted { $0.at > $1.at }
    }

    func papersMissing() async -> Int { isDemo ? 0 : await PictureShelf.secure(papers.map(\.path)).count }

    /// Biljetter och andra papper ska gå att öppna på planet också. `free`: bara när nätet inte kostar.
    func fetchPapers(free: Bool = false) async {
        guard !isDemo else { return }
        let current = session
        let missing = await PictureShelf.secure(papers.map(\.path))
        for path in missing {
            guard !Task.isCancelled, !free || KeepAwake.shared.canFetchFiles else { break }
            _ = await fetch(path)
        }
        if !missing.isEmpty { _ = await PictureShelf.secure(missing) }
        // Listan läses om: under hämtningen kan det ha kommit en ny biljett.
        guard current == session, !Task.isCancelled else { return }
        PictureShelf.tidy(papers.map(\.path))
    }

    /// Filerna och bilderna som flygningen lästes ur, den senaste först.
    func tickets(of flight: Flight) -> [SavedFile] {
        let paths = flight.biljett.filter { $0.hasPrefix("/api/files/") }.prefix(4)
        guard !paths.isEmpty else { return [] }
        let known = papers
        return paths.map { path in
            if let paper = known.first(where: { $0.path == path }) { return paper }
            let type = (path as NSString).pathExtension.lowercased()
            let picture = ["jpg", "jpeg", "png", "gif", "webp", "heic"].contains(type)
            return SavedFile(path: path, name: "Biljett." + type, sort: picture ? "bild" : "pdf", at: flight.lyfter, threadId: flight.threadId ?? "")
        }
    }

    func open(tickets: [SavedFile]) async {
        let current = session
        var urls: [URL] = []
        for (index, paper) in tickets.enumerated() {
            guard current == session else { break }
            guard let data = await fetch(paper.path), let url = Peek.write(data, paper.isPicture ? "Biljett \(index + 1).jpg" : paper.name) else { continue }
            urls.append(url)
        }
        guard current == session else { return Peek.remove(urls) }
        guard let first = urls.first else { return say(offline ? "Biljetten öppnas när nätet är tillbaka." : "Biljetten går inte att öppna.") }
        show(urls, first: first)
    }

    func open(paper: SavedFile) async {
        guard !paper.isPicture else { return await peek([paper.path], first: 0) }
        let current = session
        let data = await fetch(paper.path)
        guard current == session else { return }
        guard let data, let url = Peek.write(data, paper.name) else { return say(offline ? "Filen öppnas när nätet är tillbaka." : "Filen går inte att öppna.") }
        show([url], first: url)
    }
}

/// En biljett, en bokning eller en bild som jag har skickat. Listan sparas i telefonen, så att allt går att hitta utan nät.
struct SavedFile: Codable, Equatable, Identifiable {
    let path: String
    let name: String
    var sort = "bild"
    var size: Int?
    var sidor: Int?
    let at: Double
    let threadId: String
    var id: String { path }
    var isPicture: Bool { sort == "bild" }
    var file: SentFile { SentFile(name: name, url: path, size: size ?? 0, sort: sort, sidor: sidor) }
}

extension Message {
    var papers: [SavedFile] {
        let files = (data.files ?? []).compactMap { file in
            file.url.map { SavedFile(path: $0, name: file.name, sort: file.sort, size: file.size, sidor: file.sidor, at: at, threadId: threadId) }
        }
        let pictures = mine ? (data.images ?? []).map { SavedFile(path: $0, name: "Bild", at: at, threadId: threadId) } : []
        return (files + pictures).filter { $0.path.hasPrefix("/api/files/") }
    }
}

enum Peek {
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("visa", isDirectory: true)

    /// Egen mapp varje gång, så att filen behåller sitt namn utan att krocka med en annan.
    static func write(_ data: Data, _ name: String) -> URL? {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent(["", ".", ".."].contains(clean) ? "Fil" : clean)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    static func remove(_ urls: [URL]) {
        for url in urls {
            let folder = url.deletingLastPathComponent()
            guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
                  UUID(uuidString: folder.lastPathComponent) != nil else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func clear() { try? FileManager.default.removeItem(at: root) }
}

/// Filvisaren måste öppnas från det som ligger överst, annars händer ingenting.
struct Peeking: ViewModifier {
    @Bindable var store: Store
    let sheet: Bool

    func body(content: Content) -> some View {
        content.quickLookPreview(Binding(get: { (store.sheet != nil) == sheet ? store.peeking : nil }, set: { store.peeking = $0 }), in: store.peeks)
    }
}

// MARK: Alla papper

/// Allt jag har skickat till Duet, samlat. Det går att öppna utan nät.
struct PapersPage: View {
    let store: Store
    @State private var opening: String?

    var body: some View {
        let papers = store.papers
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(papers.enumerated()), id: \.element.id) { index, paper in
                    if index > 0 { Rectangle().fill(Look.line).frame(height: 1).padding(.leading, 76) }
                    Button {
                        guard opening == nil else { return }
                        opening = paper.id
                        Task {
                            await store.open(paper: paper)
                            opening = nil
                        }
                    } label: { row(paper) }
                        .buttonStyle(Press(scale: 0.98))
                }
            }
            .background(Look.card, in: .rect(cornerRadius: 26))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if papers.isEmpty { empty } }
        .background(Look.page)
        .navigationTitle("Papper")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(Peeking(store: store, sheet: true))
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Figure(mode: .idle, size: 96)
            Text("Inga papper än").font(Look.serif(24, .medium, relativeTo: .title2)).foregroundStyle(Look.ink)
            Text("Skicka biljetter och bokningar i samtalet, så ligger de här även när nätet är borta.")
                .font(Look.sans(16, relativeTo: .callout))
                .foregroundStyle(Look.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 290)
        }
    }

    private func row(_ paper: SavedFile) -> some View {
        HStack(spacing: 14) {
            Group {
                if paper.isPicture { RemotePicture(path: paper.path) } else {
                    Image(systemName: paper.file.symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Look.accentText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Look.tint)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(.rect(cornerRadius: 13))
            .overlay { if opening == paper.id { ProgressView().controlSize(.small) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(paper.name).font(Look.sans(16.5, .medium)).foregroundStyle(Look.ink).lineLimit(1).truncationMode(.middle)
                Text(about(paper)).font(Look.sans(14, relativeTo: .footnote)).foregroundStyle(Look.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Öppnar filen")
    }

    private func about(_ paper: SavedFile) -> String {
        let thread = store.threads[paper.threadId].map { $0.main ? "" : ", " + $0.title } ?? ""
        return Clock.long(paper.at) + thread
    }
}

// MARK: Välja och skanna

enum FilePick {
    static let most = 4
    static let biggest = 15_000_000
    static let together = 20_000_000

    static let types: [UTType] = [.pdf, .plainText, .commaSeparatedText, .json, .xml, .html, .sourceCode, .image]
        + ["docx", "xlsx", "pptx", "md"].compactMap { UTType(filenameExtension: $0) }

    enum Problem: LocalizedError {
        case unreadable(String), big(String), empty(String), locked(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "\(name) går inte att läsa."
            case .big(let name): "\(name) är för stor. Högst 15 MB per fil."
            case .empty(let name): "\(name) är tom."
            case .locked(let name): "\(name) är lösenordsskyddad."
            }
        }
    }

    /// Läser en fil från Filer eller från Dela. Körs utanför gränssnittet.
    nonisolated static func read(_ url: URL, limit: Int = biggest) throws -> (name: String, data: Data) {
        let name = url.lastPathComponent
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit { throw Problem.big(name) }
        var found: Data?
        var trouble: NSError?
        // Filer i iCloud hämtas ner först.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &trouble) { local in
            guard let file = try? FileHandle(forReadingFrom: local) else { return }
            defer { try? file.close() }
            do {
                var data = Data()
                while data.count <= limit, let part = try file.read(upToCount: min(262_144, limit + 1 - data.count)), !part.isEmpty {
                    data.append(part)
                }
                found = data
            } catch { return }
        }
        guard let data = found else { throw Problem.unreadable(name) }
        guard !data.isEmpty else { throw Problem.empty(name) }
        guard data.count <= limit else { throw Problem.big(name) }
        if url.pathExtension.lowercased() == "pdf" {
            guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { throw Problem.unreadable(name) }
            guard doc.isUnlocked else { throw Problem.locked(name) }
        }
        return (name, data)
    }

    static func thumbnail(_ data: Data, size: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: size,
                                         kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

extension Store {
    /// Lägger en fil i utkastet. Bilder blir vanliga bilder.
    func attach(_ name: String, _ data: Data, to thread: String, photo: Bool = false) async {
        let current = session
        let kind = UTType(filenameExtension: (name as NSString).pathExtension)
        let image = photo || kind?.conforms(to: .image) == true
        guard !data.isEmpty, photo || data.count <= FilePick.biggest else { return say("Filen är tom eller större än 15 MB.") }
        let found = await Task.detached(priority: .userInitiated) { () -> Blob? in
            guard image else { return Blob(data) }
            guard let small = FilePick.thumbnail(data, size: 1600), let jpeg = Composer.shrink(small) else { return nil }
            return Blob(jpeg)
        }.value
        guard current == session else { return }
        guard let blob = found else { return say("Den bilden går inte att läsa.") }
        attach(blob, name: image ? nil : name, to: thread)
    }

    func attach(_ blob: Blob, name: String?, to thread: String) {
        guard paired, thread == ChatThread.mainID || threads[thread] != nil else { return }
        guard drafts[thread, default: Draft()].attached < FilePick.most else { return say("Högst fyra bilder och filer åt gången.") }
        let draft = drafts[thread] ?? Draft()
        let size = (draft.photos + draft.files.map(\.blob)).reduce(blob.data.count) { $0 + $1.data.count }
        guard size <= FilePick.together else { return say("Filerna är för stora tillsammans. Skicka dem var för sig.") }
        guard let name else {
            drafts[thread, default: Draft()].photos.append(blob)
            return
        }
        let file = PickedFile(name: name, blob: blob)
        guard !draft.files.contains(file) else { return }
        drafts[thread, default: Draft()].files.append(file)
    }

    func attach(_ urls: [URL], to thread: String) async {
        let current = session
        if urls.count > FilePick.most { say("Högst fyra bilder och filer åt gången.") }
        for url in urls.prefix(FilePick.most) {
            do {
                let file = try await Task.detached(priority: .userInitiated) { try FilePick.read(url) }.value
                guard current == session else { return }
                await attach(file.name, file.data, to: thread)
            } catch { say((error as? LocalizedError)?.errorDescription ?? "Filen går inte att läsa.") }
        }
    }
}

/// Telefonens egen skanner. Sidorna blir en PDF.
struct ScanView: UIViewControllerRepresentable {
    let done: (Data?) -> Void
    let problem: (String) -> Void

    static var works: Bool { VNDocumentCameraViewController.isSupported }

    func makeCoordinator() -> Coordinator { Coordinator(done, problem) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (Data?) -> Void
        let problem: (String) -> Void
        init(_ done: @escaping (Data?) -> Void, _ problem: @escaping (String) -> Void) {
            self.done = done
            self.problem = problem
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let paper = PDFDocument()
            guard scan.pageCount <= 30 else { return problem("Skanna högst 30 sidor åt gången.") }
            for index in 0..<scan.pageCount {
                autoreleasepool {
                    guard let small = Composer.shrink(scan.imageOfPage(at: index)), let image = UIImage(data: small), let page = PDFPage(image: image) else { return }
                    paper.insert(page, at: paper.pageCount)
                }
                guard paper.pageCount == index + 1 else { return problem("En sida gick inte att läsa. Skanna igen.") }
            }
            guard let data = paper.dataRepresentation() else { return problem("Det gick inte att göra en PDF.") }
            done(data)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { problem("Det gick inte att skanna.") }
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
        .modifier(Bright())
    }

    /// Raderna i ett dokument eller ett meddelande, utan tecken för rubriker och listor.
    static func lines(of text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { DocText.plain($0, limit: 400).trimmingCharacters(in: .whitespaces) }
            .filter { line in line.contains { $0.isLetter || $0.isNumber } }
    }
}
