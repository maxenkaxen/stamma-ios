import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Så ser widgetarna ut, och så kommer de på plats.
struct WidgetPage: View {
    private let board = Board.demo
    private static let flying: TripNow = {
        let now = Date().timeIntervalSince1970 * 1000, hour = 3_600_000.0
        return TripNow(flights: [Flight(id: "exempel", fran: .init(kod: "ARN", ort: "Stockholm", zon: "Europe/Stockholm"), till: .init(kod: "HAN", ort: "Hanoi", zon: "Asia/Ho_Chi_Minh"),
                                        lyfter: now - 4 * hour, landar: now + 7 * hour)])
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon.aspectRatio(1, contentMode: .fit)
                    tile { NowFace(board: board) }.aspectRatio(1, contentMode: .fit)
                }
                HStack(spacing: 14) {
                    tile { ListFace(list: board.list) }.aspectRatio(1, contentMode: .fit)
                    horizon.aspectRatio(1, contentMode: .fit)
                }
                tile { NowFace(board: board, wide: true) }.aspectRatio(2.12, contentMode: .fit)
                HStack(spacing: 14) {
                    tile { TripFace(trip: Self.flying, date: Date()) }.aspectRatio(1, contentMode: .fit)
                    tile { TripFace(trip: .demo, date: Date()) }.aspectRatio(1, contentMode: .fit)
                }
                tile { TripFace(trip: .demo, date: Date(), wide: true) }.aspectRatio(2.12, contentMode: .fit)
                step("Hemskärmen", "Håll fingret på en tom yta, tryck på Redigera, Lägg till widget och sök på Duet. Svara och bocka av utan att öppna appen. Håll på Horisont och tryck på Redigera för att välja material. Resan visar flyget, och på plats klockan hemma och vad dagen har kostat.", "square.grid.2x2").padding(.top, 14)
                step("Låsskärmen", "Håll fingret på låsskärmen och tryck på Anpassa. Ta bort knappen i hörnet, tryck på plus och välj Duets kamera. Där går det också att ha Duet bredvid klockan.", "lock.iphone")
                step("Kontrollcenter", "Svep ner från högra hörnet, håll på en tom yta och lägg till Kamera, Prata, Tolken, Räck över, Hitta hem, Skriv eller Ön. De går också att välja till åtgärdsknappen.", "switch.2")
                step("Dela till Duet", "Tryck på Dela i en annan app och välj Duet. Sidan, bilden eller filen hamnar i tråden du väljer.", "square.and.arrow.up")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Look.page)
        .navigationTitle("Widgetar och genvägar")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Samma vy som på hemskärmen, med påhittat innehåll.
    private func tile(@ViewBuilder _ face: () -> some View) -> some View {
        face()
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Look.card, in: .rect(cornerRadius: 26))
            .shadow(color: Look.shade.opacity(0.08), radius: 14, y: 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var icon: some View {
        DuetIcon()
            .background(DuetIcon.paper)
            .clipShape(.rect(cornerRadius: 26))
            .shadow(color: Look.shade.opacity(0.08), radius: 14, y: 5)
            .accessibilityHidden(true)
    }

    private var horizon: some View {
        HorizonText(board: board, date: Date(), size: .small)
            .padding(16)
            .background { HorizonPicture(material: Horizon.shifting.material(on: Date()), size: .small) }
            .clipShape(.rect(cornerRadius: 26))
            .accessibilityHidden(true)
    }

    private func step(_ title: String, _ text: String, _ symbol: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(Look.accentText).frame(width: 28).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Look.sans(17, .medium)).foregroundStyle(Look.ink)
                Text(text).font(Look.sans(15.5, relativeTo: .subheadline)).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// Duet på en platta, en dator eller en lånad telefon. Koden byts så fort den har använts.
struct DevicesPage: View {
    let store: Store
    @State private var link: URL?
    @State private var code = ""
    @State private var lost = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Group {
                Section {
                    VStack(spacing: 14) {
                        if let link {
                            Image(uiImage: Self.square(link.absoluteString))
                                .interpolation(.none).resizable().scaledToFit().frame(width: 190, height: 190)
                                .padding(12)
                                .background(.white, in: .rect(cornerRadius: 20))
                                .accessibilityLabel("Kod att läsa av med kameran")
                            Text(code.prefix(3) + " " + code.suffix(3))
                                .font(Look.serif(30, .semibold).monospacedDigit())
                                .textSelection(.enabled)
                                .accessibilityLabel(code.map(String.init).joined(separator: " "))
                        } else if lost {
                            Text("Jag når inte servern just nu.").foregroundStyle(Look.muted)
                            Button("Försök igen") { Task { await load() } }
                        } else { ProgressView().frame(height: 214) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                } footer: {
                    Text("Rikta kameran på den andra enheten mot rutan. Den behöver ha Tailscale på med samma konto.")
                }
                if let link {
                    Section {
                        Button("Öppna i Safari här", systemImage: "safari") { openURL(link) }.tint(Look.accentText)
                    } footer: {
                        Text("Bra som reserv på resan. Tryck på Dela i Safari och välj Lägg till på hemskärmen. Öppna den sedan därifrån en gång och skriv koden som står här då.")
                    }
                }
                Section {
                    NavigationLink { WatchPage() } label: { Label("Klockan", systemImage: "applewatch") }.disabled(store.isDemo)
                }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .navigationTitle("Fler enheter")
        .navigationBarTitleDisplayMode(.inline)
        // Varje kod gäller en gång. Kommer man tillbaka ska det stå en ny.
        .task(id: phase) { if phase == .active { await load() } }
    }

    private func load() async {
        lost = false
        if store.isDemo { return show("482915", URL(string: "https://exempel.ts.net:10000")!) }
        struct Reply: Decodable { let kod: String }
        guard let server = store.backend as? Server, let data = try? await server.load("GET", "/api/kod"),
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return lost = true }
        show(reply.kod, server.base)
    }

    private func show(_ code: String, _ base: URL) {
        self.code = code
        link = URL(string: "/#kod=\(code)", relativeTo: base)?.absoluteURL
    }

    private static func square(_ text: String) -> UIImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage, let ready = CIContext().createCGImage(image, from: image.extent) else { return UIImage() }
        return UIImage(cgImage: ready)
    }
}

/// En lapp som Duet har lagt till sig själv, för att följa upp något senare.
struct Watched: Decodable, Identifiable, Equatable {
    let id: String
    let text: String
    let at: Double
    let trad: String
}

struct WatchedPage: View {
    let store: Store
    @State private var notes: [Watched]?
    @State private var lost = false
    @State private var revision = 0
    @State private var failedDelete = false

    var body: some View {
        List {
            Section {
                if failedDelete { Text("Det gick inte att ta bort den just nu.").foregroundStyle(Look.muted) }
                if let notes {
                    if notes.isEmpty { Text("Inget just nu").foregroundStyle(Look.muted) }
                    ForEach(notes) { row($0) }
                        .onDelete { places in places.map { notes[$0] }.forEach(drop) }
                } else if lost {
                    Button("Jag når inte servern. Försök igen.") { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity) }
            } footer: {
                Text("När du berättar om något som ska hända lägger Duet en lapp till sig själv och hör av sig efteråt. Svep åt vänster för att ta bort en.")
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .navigationTitle("Det här håller Duet koll på")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func row(_ note: Watched) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.text).foregroundStyle(Look.ink)
            Text([Self.when(note.at), note.trad].filter { !$0.isEmpty }.joined(separator: ", "))
                .font(Look.sans(14.5, relativeTo: .subheadline))
                .foregroundStyle(Look.muted)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    static func when(_ ms: Double) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "sv_SE")
        format.dateFormat = "EEEE d MMMM 'kl.' HH:mm"
        let text = format.string(from: Clock.date(ms))
        return text.prefix(1).uppercased() + String(text.dropFirst())
    }

    private func load() async {
        revision += 1
        let current = revision
        lost = false
        guard let backend = store.backend else { return lost = true }
        do {
            let result = try await backend.watched()
            guard !Task.isCancelled, current == revision else { return }
            notes = result
        } catch {
            if !Task.isCancelled, current == revision, notes == nil { lost = true }
        }
    }

    private func drop(_ note: Watched) {
        guard let backend = store.backend else { return }
        revision += 1
        failedDelete = false
        notes?.removeAll { $0.id == note.id }
        Task {
            do { try await backend.forget(watched: note.id) } catch {
                failedDelete = true
                if notes?.contains(where: { $0.id == note.id }) == false {
                    notes?.append(note)
                    notes?.sort { $0.at < $1.at }
                }
            }
        }
    }
}

/// Serverns inloggning i Claude, som går ut efter några veckor.
struct ClaudeAccount: Decodable, Equatable {
    var inloggad: Bool?
    var till: Double?
    var url: String?

    /// Hela koden har två delar med # emellan.
    static func code(in text: String) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.range(of: "^[A-Za-z0-9_-]{8,400}#[A-Za-z0-9_-]{8,400}$", options: .regularExpression) == nil ? nil : clean
    }
}

/// Förnyar inloggningen från telefonen: en länk till claude.ai, och koden som visas där.
struct AccountPage: View {
    let store: Store
    @State private var account: ClaudeAccount?
    @State private var link: URL?
    @State private var code = ""
    @State private var busy = false
    @State private var note: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Group {
                Section { status } footer: {
                    Text("Duet svarar med ditt Claude-konto på servern. Inloggningen går ut efter några veckor, och då säger jag till i god tid.")
                }
                if link == nil { begin } else { finish }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .tint(Look.accentText)
        .navigationTitle("Inloggningen i Claude")
        .navigationBarTitleDisplayMode(.inline)
        .task { await ask(nil) }
    }

    @ViewBuilder private var status: some View {
        if let account {
            HStack(spacing: 12) {
                Image(systemName: account.inloggad == true ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(account.inloggad == true ? Look.accentText : Look.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.inloggad == true ? "Inloggad" : account.inloggad == false ? "Utloggad" : "Jag får inget svar från Claude")
                    if let till = account.till { Text("Till " + Self.day(till)).font(Look.sans(14.5, relativeTo: .subheadline)).foregroundStyle(Look.muted) }
                }
            }
            .accessibilityElement(children: .combine)
        } else if note == nil { ProgressView().frame(maxWidth: .infinity) }
        if let note { Text(note).foregroundStyle(Look.amber) }
    }

    private var begin: some View {
        Section {
            Button("Logga in igen") { Task { await ask([:]) } }.disabled(busy)
        } footer: {
            Text("Claude öppnas i Safari. Logga in där och kopiera koden som visas. Den gamla inloggningen gäller tills den nya är klar.")
        }
    }

    private var finish: some View {
        Section {
            HStack {
                TextField("Koden från Claude", text: $code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(send)
                PasteButton(payloadType: String.self) { words in
                    Task { @MainActor in
                        code = words.first ?? ""
                        if ClaudeAccount.code(in: code) != nil { send() }
                    }
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
                .tint(Look.accentText)
            }
            Button(busy ? "Loggar in" : "Klar", action: send).disabled(busy || code.isEmpty)
            if let link { Button("Öppna Claude igen") { openURL(link) }.disabled(busy) }
        } footer: {
            Text("Kom tillbaka hit med koden inom 15 minuter.")
        }
    }

    private func send() {
        guard !busy, !code.isEmpty else { return }
        guard let clean = ClaudeAccount.code(in: code) else { return note = "Kopiera hela koden, också det som står efter #." }
        Task { await ask(["kod": clean]) }
    }

    private func ask(_ body: [String: Any]?) async {
        guard !busy, let backend = store.backend else { return }
        busy = true
        note = nil
        defer { busy = false }
        do {
            let reply = try await backend.account(body)
            if let url = reply.url.flatMap(URL.init(string:)) {
                link = url
                code = ""
                if !store.isDemo { openURL(url) }
                return
            }
            account = reply
            if body != nil {
                link = nil
                Haptics.landed()
            }
        } catch is CancellationError {} catch {
            note = (error as? LocalizedError)?.errorDescription ?? "Jag når inte servern just nu."
            // En kod gäller bara en gång.
            if body?["kod"] != nil { link = nil }
        }
    }

    static func day(_ ms: Double) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "sv_SE")
        format.dateFormat = "EEEE d MMMM"
        return format.string(from: Clock.date(ms))
    }
}
