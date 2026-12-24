import SwiftUI
import UniformTypeIdentifiers

/// Inställningarna på en enda sida. Varje rad säger hur det är nu, och resten ligger ett tryck in.
struct SettingsSheet: View {
    let store: Store
    @State private var name = ""
    @AppStorage(Style.key) private var style = Style.light
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    person
                    habits
                    reach
                    behind
                    if store.isDemo { Section { LeaveRow(store: store) } footer: { Text("Allt du ser här är påhittat.") } }
                }
                .listRowBackground(Look.card)
            }
            .paged("Inställningar")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Stäng", systemImage: "xmark") { dismiss() } } }
        }
        .tint(Look.accentText)
        .presentationBackground(Look.page)
        .presentationCornerRadius(34)
        .onAppear { name = store.settings.name }
        .onDisappear(perform: saveName)
    }

    private func saveName() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.paired, clean != store.settings.name { store.change { $0.name = clean } }
    }

    private var person: some View {
        Section {
            HStack {
                Text("Namn")
                TextField("Vad ska jag kalla dig?", text: $name).multilineTextAlignment(.trailing).submitLabel(.done).onSubmit(saveName)
            }
            choice("Hur mycket den tänker") {
                Picker("Hur mycket den tänker", selection: Binding(get: { store.settings.effort }, set: { new in store.change { $0.effort = new } })) {
                    Text("Snabb").tag("low")
                    Text("Lagom").tag("medium")
                    Text("Grundlig").tag("high")
                }
            }
            choice("Utseende") {
                Picker("Utseende", selection: $style) {
                    ForEach(Style.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .accessibilityIdentifier("utseende")
            }
        }
    }

    private func choice(_ title: String, @ViewBuilder _ picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).accessibilityHidden(true)
            picker().pickerStyle(.segmented).labelsHidden()
        }
        .padding(.vertical, 4)
    }

    private var habits: some View {
        Section {
            row("Morgon och kväll", "sun.horizon", store.settings.brief.on ? store.settings.brief.time : "") { DayPage(store: store) }
            row("Egna initiativ", "hand.wave", InitiativePage.name(store.settings.initiativ)) { InitiativePage(store: store) }
            row("Minnet", "brain", store.memory.isEmpty ? "Tomt" : store.memory.count == 1 ? "1 sak" : "\(store.memory.count) saker") { MemoryPage(store: store) }
        }
    }

    private var reach: some View {
        Section {
            row("Notiser", "bell", store.barkOn ? "Kopplade" : KeepAwake.shared.on ? "Hålls vaken" : "Inte kopplade") { NoticePage(store: store) }
            row("Samtal", "phone", "") { CallPage(store: store) }
            row("Widgetar och genvägar", "square.grid.2x2", "") { WidgetPage() }
            row("Fler enheter", "laptopcomputer.and.iphone", "") { DevicesPage(store: store) }
        }
    }

    private var behind: some View {
        Section {
            if store.renewal?.finns == true {
                row("Appen på telefonen", "iphone", lease) { RenewalPage(store: store) }
            }
            row("Claude och servern", "server.rack", store.usage?.week.map { ServerPage.percent($0) + " av veckan" } ?? "") { ServerPage(store: store) }
        }
    }

    private var lease: String {
        let till: Double? = store.isDemo ? store.renewal?.till : Signing.expires.map { $0.timeIntervalSince1970 * 1000 }
        return till.map { Renewal.left($0) } ?? ""
    }

    private func row(_ title: String, _ symbol: String, _ value: String, @ViewBuilder _ page: @escaping () -> some View) -> some View {
        NavigationLink { page() } label: {
            LabeledContent { Text(value).foregroundStyle(Look.muted) } label: { Label(title, systemImage: symbol) }
        }
    }
}

private extension View {
    /// Samma yta på alla sidor.
    func paged(_ title: String) -> some View {
        scrollContentBackground(.hidden)
            .background(Look.page)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Morgon och kväll

/// Det Duet gör på egna tider: morgonrapporten, kvällssidan och arbetet på natten.
private struct DayPage: View {
    let store: Store
    @State private var town = ""
    @State private var lost = false

    var body: some View {
        List {
            Group {
                Section {
                    Toggle("Morgonrapport", isOn: Binding(get: { store.settings.brief.on }, set: { on in store.change { $0.brief.on = on } }))
                    if store.settings.brief.on {
                        DatePicker("Tid", selection: time, displayedComponents: .hourAndMinute)
                        sun
                    }
                } footer: { Text("Klockslagen följer tiden där telefonen är.") }
                Section {
                    Toggle("Kvällssidan", isOn: Binding(get: { store.settings.kvall?.on ?? true }, set: { on in store.change { $0.kvall = .init(on: on) } }))
                } footer: { Text("Teckningar av dagens bilder, när du har tagit minst två.") }
                Section {
                    Toggle("Arbeta på natten", isOn: Binding(get: { store.settings.night?.on ?? true }, set: { on in store.change { $0.night = .init(on: on) } }))
                } footer: { Text("Då förbereder jag morgonen och städar minnet, alltid på nivån Snabb.") }
            }
            .listRowBackground(Look.card)
        }
        .paged("Morgon och kväll")
        .onAppear { town = Self.place?.name ?? "" }
        .onDisappear(perform: saveTown)
    }

    private var sun: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack {
                Text("Ort för solen")
                TextField("Till exempel Stockholm", text: $town).multilineTextAlignment(.trailing).submitLabel(.done).onSubmit(saveTown)
            }
            if lost { Text("Jag hittar ingen sådan ort").font(Look.sans(13.5, relativeTo: .footnote)).foregroundStyle(Look.amber) }
        }
    }

    private var time: Binding<Date> {
        Binding {
            let parts = store.settings.brief.time.split(separator: ":").compactMap { Int($0) }
            let hour = parts.first ?? 7
            let minute = parts.count > 1 ? parts[1] : 30
            return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        } set: { date in
            store.change { $0.brief.time = Clock.time(date.timeIntervalSince1970 * 1000) }
        }
    }

    private static var place: Place? { Place(UserDefaults.standard.string(forKey: Place.key) ?? "") }

    /// Bara den senaste sökningen gäller, även om sidan har stängts och öppnats.
    @MainActor private static var search: Task<Void, Never>?

    /// Orten stannar i telefonen. Bara namnet slås upp hos Apple.
    private func saveTown() {
        Self.search?.cancel()
        let clean = town.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean != Self.place?.name ?? "" else { return }
        lost = false
        if clean.isEmpty { return UserDefaults.standard.removeObject(forKey: Place.key) }
        Self.search = Task { @MainActor in
            let result = await Place.find(clean)
            guard !Task.isCancelled else { return }
            guard let found = result else {
                lost = true
                store.say("Jag hittar ingen ort som heter så")
                return
            }
            UserDefaults.standard.set(found.raw, forKey: Place.key)
            town = found.name
        }
    }
}

// MARK: Egna initiativ

private struct InitiativePage: View {
    let store: Store

    static func name(_ level: String?) -> String {
        switch level {
        case "av": "Aldrig"
        case "lugn": "Ibland"
        default: "När det behövs"
        }
    }

    var body: some View {
        List {
            Group {
                Section {
                    Picker("Hör av sig själv", selection: Binding(get: { store.settings.initiativ ?? "vanlig" }, set: { new in store.change { $0.initiativ = new } })) {
                        ForEach(["vanlig", "lugn", "av"], id: \.self) { Text(Self.name($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Hör av sig själv") } footer: {
                    Text("När det behövs är högst två gånger om dagen, och Ibland högst en. På kvällen och natten är jag tyst om det inte är bråttom.")
                }
                Section {
                    Toggle("Se min kalender", isOn: Binding(get: { store.sharesCalendar }, set: { on in Task { await store.shareCalendar(on) } }))
                } footer: { Text("Jag läser titel, tid och plats tre veckor framåt.") }
                Section {
                    NavigationLink { WatchedPage(store: store) } label: { Text("Det här håller Duet koll på") }
                }
            }
            .listRowBackground(Look.card)
        }
        .paged("Egna initiativ")
    }
}

// MARK: Minnet

private struct MemoryPage: View {
    let store: Store
    @State private var picking = false

    var body: some View {
        List {
            Group {
                memories
                claude
            }
            .listRowBackground(Look.card)
        }
        .paged("Minnet")
    }

    private var memories: some View {
        Section {
            if store.memory.isEmpty { Text("Inget än").foregroundStyle(Look.muted) }
            ForEach(store.memory) { item in
                HStack {
                    Text(item.text).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Glöm", systemImage: "xmark") { store.forget(item) }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Look.faint)
                        .buttonStyle(.borderless)
                }
            }
        } header: { Text("Det här minns jag") }
    }

    private var claude: some View {
        Section {
            if let found = store.claude {
                HStack {
                    Text(found.files.count == 1 ? "1 ämne" : "\(found.files.count) ämnen")
                    Spacer()
                    Text("Hämtat " + Clock.day(found.at).lowercased()).foregroundStyle(Look.muted)
                }
                Button("Ta bort det hämtade", role: .destructive) { store.dropClaude() }
            }
            Button(store.claude == nil ? "Välj filen från Claude" : "Hämta på nytt", systemImage: "square.and.arrow.down") { picking = true }
        } header: { Text("Minnet från Claude") } footer: {
            Text("Öppna Claude på datorn: Settings, Your Claude, Export memory. Spara filen i iCloud Drive och välj den här.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, .plainText, UTType(filenameExtension: "md") ?? .text]) { result in
            if case .success(let url) = result { Task { await store.fetchClaude(url) } }
        }
    }
}

// MARK: Notiser

private struct NoticePage: View {
    let store: Store
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Group {
                Section {
                    LabeledContent("Bark", value: store.barkOn ? "Kopplad" : "Inte kopplad")
                    Button(store.barkOn ? "Öppna guiden för Bark igen" : "Koppla Bark") { store.openBarkGuide { openURL($0) } }
                } footer: {
                    Text(store.barkOn
                        ? "Notiserna kommer via appen Bark, även när Duet är stängd. Följ sista steget i guiden, så väcks Duet och visar dem själv."
                        : "Med appen Bark kommer notiserna även när Duet är stängd.")
                }
                Section {
                    Toggle("Håll Duet vaken", isOn: Binding(get: { KeepAwake.shared.on }, set: { KeepAwake.shared.set($0) }))
                        .disabled(store.isDemo)
                    if KeepAwake.shared.on, let contact = KeepAwake.shared.contact {
                        LabeledContent("Senaste kontakt i bakgrunden", value: Clock.time(contact.timeIntervalSince1970 * 1000))
                    }
                } footer: {
                    Text(store.barkOn
                        ? "Behövs inte när Bark är kopplad. Spelar ett helt tyst ljud i bakgrunden och drar lite mer batteri."
                        : "Spelar ett helt tyst ljud i bakgrunden i stället för Bark. Det drar lite mer batteri och slutar fungera om du sveper bort appen.")
                }
            }
            .listRowBackground(Look.card)
        }
        .paged("Notiser")
    }
}

// MARK: Claude och servern

private struct ServerPage: View {
    let store: Store

    static func percent(_ part: Double) -> String { "\(Int((min(1, max(0, part)) * 100).rounded())) %" }

    var body: some View {
        List {
            Group {
                Section("Ditt Claude-konto") {
                    if let part = store.usage?.fiveHour { bar("Kvoten för fem timmar", part) }
                    if let part = store.usage?.week { bar("Kvoten för veckan", part) }
                    NavigationLink { AccountPage(store: store) } label: { Text("Inloggningen i Claude") }
                }
                Section {
                    Button("Glöm alla inloggningar", role: .destructive) { store.forgetLogins() }
                } header: { Text("Webbläsaren") } footer: {
                    Text("Sajter du loggar in på i Duets webbläsare kommer ihåg dig till nästa gång. Inloggningarna ligger bara på din server.")
                }
                if !store.isDemo {
                    Section { LeaveRow(store: store) } footer: { Text("Trådarna ligger kvar på servern." + signed) }
                }
            }
            .listRowBackground(Look.card)
        }
        .paged("Claude och servern")
    }

    /// Bara när ingen server kan förnya appen. Annars står det på sidan om appen.
    private var signed: String {
        guard store.renewal?.finns != true, let day = Signing.text else { return "" }
        return " Appen behöver installeras om senast " + day + "."
    }

    private func bar(_ title: String, _ part: Double) -> some View {
        let used = min(1, max(0, part))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(Self.percent(part)).foregroundStyle(Look.muted).monospacedDigit()
            }
            ProgressView(value: used).tint(used > 0.85 ? Look.red : Look.accent)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct LeaveRow: View {
    let store: Store
    @State private var sure = false

    var body: some View {
        Button(store.isDemo ? "Avsluta provet" : "Koppla från servern", role: .destructive) { sure = true }
            .confirmationDialog("Koppla från?", isPresented: $sure, titleVisibility: .visible) {
                Button("Koppla från", role: .destructive) {
                    store.sheet = nil
                    store.unpair()
                }
            } message: { Text("Du behöver en ny kod för att koppla telefonen igen.") }
    }
}
