import SwiftUI

/// Hur det står till med appen på telefonen. Servern förnyar den själv, och här syns det.
struct Renewal: Codable, Equatable {
    var finns: Bool?
    var inloggad: Bool?
    var parkopplad: Bool?
    var till: Double?
    var arbetar: Bool?
    var steg: String?
    var fel: String?
    var sort: String?

    /// Servern klarar det utan datorn.
    var ready: Bool { inloggad == true && parkopplad == true }
    /// Något som inte löser sig av sig självt. Att telefonen inte är på wifi just nu gör det.
    var stuck: String? { sort == nil || sort == "borta" || sort == "upptagen" ? nil : fel }

    var doing: String {
        switch steg {
        case "telefonen": "Letar upp telefonen"
        case "apple": "Pratar med Apple"
        case "signerar": "Signerar appen"
        case "skickar": "Lägger in appen på telefonen"
        default: "Förnyar"
        }
    }

    enum Ask {
        case look, renew, signOut
        case signIn(mail: String, password: String)
        case code(String)
        case sms(Int)
    }

    /// Det Apple vill ha innan inloggningen är klar.
    struct Step: Decodable, Equatable {
        struct Number: Decodable, Equatable, Identifiable {
            let id: Int
            let slut: String
        }
        var steg: String?
        var sort: String?
        var nummer: [Number]?
        var text: String?
    }

    enum Reply: Equatable {
        case state(Renewal), step(Step), done
    }

    static func reply(_ data: Data) throws -> Reply {
        let step = try JSONDecoder().decode(Step.self, from: data)
        if step.steg == "kod" { return .step(step) }
        if step.steg == "klar" { return .done }
        return .state(try JSONDecoder().decode(Renewal.self, from: data))
    }

    /// Hela dagar kvar, uppåt, högst sju.
    static func days(to till: Double, now: Double = Clock.now) -> Int { max(0, min(7, Int(((till - now) / 86_400_000).rounded(.up)))) }

    static func left(_ till: Double, now: Double = Clock.now) -> String {
        let days = days(to: till, now: now)
        return days < 1 ? "" : days == 1 ? "1 dag kvar" : "\(days) dagar kvar"
    }
}

extension Renewal {
    /// Ett fält som ser annorlunda ut än väntat får inte stoppa hela läget från servern.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        finns = try? box.decode(Bool.self, forKey: .finns)
        inloggad = try? box.decode(Bool.self, forKey: .inloggad)
        parkopplad = try? box.decode(Bool.self, forKey: .parkopplad)
        till = try? box.decode(Double.self, forKey: .till)
        arbetar = try? box.decode(Bool.self, forKey: .arbetar)
        steg = try? box.decode(String.self, forKey: .steg)
        fel = try? box.decode(String.self, forKey: .fel)
        sort = try? box.decode(String.self, forKey: .sort)
    }
}

extension Server {
    func renewal(_ ask: Renewal.Ask) async throws -> Renewal.Reply {
        var asking: URLRequest
        switch ask {
        case .look: asking = request("GET", "/api/fornyelse")
        case .renew: asking = request("POST", "/api/fornyelse", [:])
        case .signOut: asking = request("DELETE", "/api/fornyelse")
        case .signIn(let mail, let password): asking = request("POST", "/api/fornyelse/inloggning", ["epost": mail, "losenord": password])
        case .code(let code): asking = request("POST", "/api/fornyelse/kod", ["kod": code])
        case .sms(let id): asking = request("POST", "/api/fornyelse/kod", ["sms": id])
        }
        // Apples inloggning får ta sin tid.
        asking.timeoutInterval = 150
        let data: Data
        let response: URLResponse
        do { (data, response) = try await Self.line.data(for: asking) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        try Self.check(response, data)
        return try Renewal.reply(data)
    }
}

/// Sju dagar, en prick för varje som är kvar.
struct WeekDots: View {
    let left: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { day in
                let on = day < left
                Circle()
                    .fill(on ? Look.accent : Look.edge)
                    .frame(width: 9, height: 9)
                    .scaleEffect(on ? 1 : 0.72)
                    .animation(.spring(response: 0.36, dampingFraction: 0.5).delay(Double(day) * 0.07), value: on)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Appen på telefonen: hur länge den går att öppna, och inloggningen som servern förnyar den med.
struct RenewalPage: View {
    let store: Store
    @State private var mail = ""
    @State private var password = ""
    @State private var code = ""
    @State private var step: Renewal.Step?
    @State private var busy = false
    @State private var note: String?
    @State private var leaving = false
    /// Prickarna fylls när sidan öppnas.
    @State private var lit = false
    @FocusState private var typing: Bool

    private var state: Renewal { store.renewal ?? Renewal() }
    private var till: Double? { store.isDemo ? state.till : Signing.expires.map { $0.timeIntervalSince1970 * 1000 } ?? state.till }

    var body: some View {
        List {
            Group {
                validity
                account
                if step != nil { confirm } else if state.inloggad == false { signIn }
                if state.ready, step == nil { renew }
                if state.inloggad == true, step == nil { signOut }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .tint(Look.accentText)
        .navigationTitle("Appen på telefonen")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            lit = true
            await ask(.look)
        }
        .onChange(of: state.arbetar == true) { was, now in
            if was, !now, state.fel == nil { Haptics.landed() }
        }
        .onDisappear {
            password = ""
            code = ""
        }
        .confirmationDialog("Logga ut Apple-ID?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Logga ut", role: .destructive) { Task { await ask(.signOut) } }
        } message: { Text("Då förnyas inte appen, och den slutar öppna när dagarna är slut.") }
    }

    private var validity: some View {
        Section {
            VStack(alignment: .leading, spacing: 11) {
                if let till {
                    HStack(alignment: .firstTextBaseline) {
                        Text(till > Clock.now ? "Öppnas till " + Clock.long(till).lowercased() : "Appen har slutat gälla")
                        Spacer(minLength: 8)
                        Text(Renewal.left(till)).font(Look.sans(14.5, relativeTo: .subheadline)).foregroundStyle(Look.muted)
                    }
                    WeekDots(left: lit ? Renewal.days(to: till) : 0)
                } else { Text("Jag vet inte hur länge appen gäller") }
            }
            .padding(.vertical, 5)
            .accessibilityElement(children: .combine)
            if let note = note ?? state.fel { Text(note).foregroundStyle(Look.amber) }
        } footer: {
            Text(state.ready
                ? "Jag förnyar appen själv ungefär varannan dag, när telefonen är på ett wifi med Tailscale på. Mobilnätet räcker inte."
                : "Appen slutar öppnas sju dagar efter att den lades in. När båda raderna här under är klara förnyar jag den från servern, utan datorn.")
        }
    }

    private var account: some View {
        Section {
            row(state.inloggad, "Inloggad med Apple-ID", "Inte inloggad med Apple-ID")
            row(state.parkopplad, "Telefonen är parkopplad", "Telefonen är inte parkopplad")
        } footer: {
            if state.parkopplad == false { Text("Parkopplingen görs en gång, hemma vid datorn.") }
        }
    }

    private func row(_ fine: Bool?, _ yes: String, _ no: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: fine == true ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(fine == true ? Look.accentText : Look.amber)
                .contentTransition(.symbolEffect(.replace))
            Text(fine == true ? yes : no)
        }
        .accessibilityElement(children: .combine)
    }

    private var renew: some View {
        Section {
            Button { Task { await ask(.renew) } } label: {
                HStack {
                    Text(state.arbetar == true ? state.doing : "Förnya nu").contentTransition(.opacity)
                    Spacer()
                    if state.arbetar == true { ProgressView() }
                }
                .animation(Look.spring, value: state.steg)
            }
            .disabled(busy || state.arbetar == true)
        }
    }

    private var signIn: some View {
        Section {
            TextField("E-post", text: $mail)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Lösenord", text: $password)
                .textContentType(.password)
                .submitLabel(.go)
                .onSubmit(enter)
            Button(busy ? "Loggar in, det kan ta en minut" : "Logga in", action: enter)
                .disabled(busy || mail.isEmpty || password.isEmpty)
        } header: { Text("Logga in") } footer: {
            Text("Använd samma Apple-ID som appen är inlagd med. Lösenordet används bara för att logga in hos Apple och sparas inte. På servern sparas nyckeln som Apple lämnar tillbaka.")
        }
    }

    private var confirm: some View {
        Section {
            TextField("Sex siffror", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .focused($typing)
                .onAppear { typing = true }
            Button(busy ? "Kollar koden" : "Fortsätt") {
                let sent = code
                code = ""
                Task { await ask(.code(sent)) }
            }
                .disabled(busy || code.filter(\.isNumber).count != 6)
            ForEach(step?.nummer ?? []) { number in
                Button("Skicka sms till numret som slutar på \(number.slut)") { Task { await ask(.sms(number.id)) } }.disabled(busy)
            }
        } header: { Text(step?.sort == "sms" ? "Koden i sms:et" : "Koden på en av dina enheter") }
    }

    private var signOut: some View {
        Section { Button("Logga ut Apple-ID", role: .destructive) { leaving = true }.disabled(busy || state.arbetar == true) }
    }

    private func enter() {
        guard !busy, !mail.isEmpty, !password.isEmpty else { return }
        let sent = password
        // Lösenordet ska inte ligga kvar på skärmen.
        password = ""
        Task { await ask(.signIn(mail: mail.trimmingCharacters(in: .whitespacesAndNewlines), password: sent)) }
    }

    private func ask(_ ask: Renewal.Ask) async {
        guard !busy else { return }
        busy = true
        note = nil
        defer { busy = false }
        do {
            switch try await store.arrange(ask) {
            case .state: break
            case .step(let next):
                step = next
                note = next.text
                code = ""
            case .done:
                step = nil
                code = ""
                Haptics.landed()
                _ = try? await store.arrange(.look)
            }
        } catch is CancellationError {} catch {
            note = (error as? LocalizedError)?.errorDescription ?? "Jag når inte servern just nu."
            // En kod gäller bara en gång.
            if step != nil { step = nil }
        }
    }
}
