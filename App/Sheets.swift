import SwiftUI
import UniformTypeIdentifiers

// MARK: Menyn

struct MenuView: View {
    let store: Store
    @State private var adding = false
    @State private var words = ""
    @State private var hits: [SearchHit]?
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Trådar").font(Look.serif(29, .medium, relativeTo: .title)).foregroundStyle(Look.ink)
                Spacer()
                RoundButton(symbol: "square.and.pencil", label: "Ny tråd") { add() }.disabled(adding)
            }
            .padding(.leading, 22)
            .padding(.trailing, 14)
            .padding(.vertical, 12)
            field
            ScrollView {
                VStack(spacing: 2) {
                    if clean.isEmpty {
                        if !pocket.isEmpty { PocketRow(store: store, docs: pocket) }
                        threads
                    } else { results }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            if !searching {
                foot("Rutiner", "clock", .routines)
                foot("Inställningar", "gearshape", .settings)
            }
        }
        .task(id: clean) {
            guard !clean.isEmpty else {
                hits = nil
                return
            }
            // Det som finns i telefonen visas direkt. Sedan kommer allt från servern.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            let near = store.searchHere(clean)
            if !near.isEmpty { hits = near }
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            let found = await store.search(clean)
            if !Task.isCancelled { hits = found ?? near }
        }
        .onChange(of: store.menuOpen) {
            guard !store.menuOpen else { return }
            searching = false
            words = ""
        }
        .onAppear { if store.isDemo, ProcessInfo.processInfo.arguments.contains("sok") { words = "Vera" } }
    }

    private var clean: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var pocket: [Doc] { store.pocket.compactMap { store.docs[$0] } }

    private var field: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Look.faint)
            TextField("Sök i alla trådar", text: $words)
                .font(Look.sans(16))
                .focused($searching)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .tint(Look.accent)
                .accessibilityIdentifier("sok")
            if !words.isEmpty {
                Button("Rensa", systemImage: "xmark.circle.fill") { words = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Look.faint)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
        .background(Look.selected, in: .capsule)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var threads: some View {
        ForEach(store.ordered) { thread in
            ThreadLine(thread: thread, here: thread.id == store.at) {
                Haptics.tap()
                store.go(thread.id)
            }
        }
    }

    @ViewBuilder private var results: some View {
        if let hits {
            ForEach(hits) { hit in
                HitLine(hit: hit, words: words) {
                    Haptics.tap()
                    Task { await store.open(hit) }
                }
            }
            if hits.isEmpty {
                Text("Inget hittades. Prova ett annat ord.")
                    .font(Look.sans(15, relativeTo: .subheadline))
                    .foregroundStyle(Look.muted)
                    .padding(.top, 24)
            }
        }
    }

    private func foot(_ title: String, _ symbol: String, _ sheet: Store.Sheet) -> some View {
        Button {
            store.menuOpen = false
            store.sheet = sheet
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18)).frame(width: 24)
                Text(title).font(Look.sans(16.5))
                Spacer()
            }
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 22)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func add() {
        adding = true
        Task {
            _ = await store.newThread()
            adding = false
        }
    }
}

/// Dokumenten man vill ha nära till, som resplanen. De ligger överst och öppnas även utan nät.
private struct PocketRow: View {
    let store: Store
    let docs: [Doc]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(docs) { doc in
                    Button {
                        Haptics.tap()
                        store.menuOpen = false
                        store.sheet = .doc(doc.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: doc.symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Look.accentText)
                            Text(doc.title).font(Look.sans(15, .medium, relativeTo: .subheadline)).foregroundStyle(Look.ink).lineLimit(1)
                        }
                        .frame(maxWidth: 190)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 42)
                        .background(Look.selected, in: .capsule)
                    }
                    .buttonStyle(Press())
                    .contextMenu { Button("Ta bort härifrån", systemImage: "pin.slash") { store.pin(doc.id, false) } }
                }
            }
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 8)
    }
}

private struct HitLine: View {
    let hit: SearchHit
    let words: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Look.faint).frame(width: 20).padding(.top, 3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(hit.thread).font(Look.sans(15.5, .semibold, relativeTo: .headline)).foregroundStyle(Look.ink)
                        Spacer(minLength: 0)
                        Text(Clock.day(hit.at)).font(Look.sans(12.5, relativeTo: .caption)).foregroundStyle(Look.faint)
                    }
                    .lineLimit(1)
                    if !hit.text.isEmpty {
                        Text(marked)
                            .font(Look.sans(14.5, relativeTo: .subheadline))
                            .foregroundStyle(Look.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.98))
        .accessibilityElement(children: .combine)
    }

    /// Det man sökte på syns i träffen.
    private var marked: AttributedString {
        var text = AttributedString(hit.text)
        let wanted = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wanted.isEmpty, let range = text.range(of: wanted, options: .caseInsensitive) {
            text[range].foregroundColor = Look.accentText
            text[range].font = Look.sans(14.5, .semibold, relativeTo: .subheadline)
        }
        return text
    }

    private var symbol: String {
        switch hit.kind {
        case "dokument": "doc.text"
        case "tråd": "bubble.left.and.bubble.right"
        case "jag": "person"
        default: "bubble.left"
        }
    }
}

private struct ThreadLine: View {
    let thread: ChatThread
    let here: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Ring(thread: thread)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(thread.title).font(Look.sans(16.5, .semibold, relativeTo: .headline)).foregroundStyle(Look.ink)
                        Spacer(minLength: 0)
                        if !thread.last.isEmpty {
                            Text(short).font(Look.sans(12.5, relativeTo: .caption)).foregroundStyle(Look.faint)
                        }
                    }
                    Text(line.text).font(Look.sans(14.5, relativeTo: .subheadline)).foregroundStyle(line.color)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(here ? Look.selected : Color.clear, in: .rect(cornerRadius: 19))
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.98))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(here ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(thread.unread > 0 ? "Har nytt" : "")
    }

    private var short: String {
        let day = Clock.day(thread.updatedAt)
        return day == "Idag" ? Clock.time(thread.updatedAt) : day
    }

    private var line: (text: String, color: Color) {
        if thread.needs { return (thread.ask, Look.amber) }
        if thread.busy { return (thread.status ?? "Tänker", Look.blue) }
        return (thread.last.isEmpty ? "Inget skrivet än" : thread.last, Look.muted)
    }
}

/// Märket vid varje tråd: snurrar när den jobbar, gult när något väntar på en, grönt när det finns nytt. Annars bara en svag punkt.
struct Ring: View {
    let thread: ChatThread
    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            if thread.needs {
                Circle().fill(Look.amber).frame(width: 9, height: 9)
            } else if thread.busy {
                Circle().strokeBorder(Look.ink.opacity(0.1), lineWidth: 2)
                Circle().trim(from: 0, to: 0.3)
                    .stroke(Look.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .padding(1)
                    .rotationEffect(.degrees(turning ? 360 : 0))
                    .animation(calm ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false), value: turning)
                    .onAppear { turning = true }
                    .onDisappear { turning = false }
            } else if thread.unread > 0 {
                Circle().fill(Look.green).frame(width: 9, height: 9)
            } else {
                Circle().fill(Look.ink.opacity(0.14)).frame(width: 5, height: 5)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

// MARK: Arken

struct SheetView: View {
    let store: Store
    let sheet: Store.Sheet

    var body: some View {
        switch sheet {
        case .doc(let id): DocSheet(store: store, id: id)
        case .settings: SettingsSheet(store: store)
        case .thread: ThreadSheet(store: store)
        case .routines: RoutineSheet(store: store)
        case .widgets: NavigationStack { WidgetPage() }
        case .devices: NavigationStack { DevicesPage(store: store) }
        case .watched: NavigationStack { WatchedPage(store: store) }
        case .account: NavigationStack { AccountPage(store: store) }
        case .calls: NavigationStack { CallPage(store: store) }
        case .renewal: NavigationStack { RenewalPage(store: store) }
        case .trip: NavigationStack { TripPage(store: store) }
        case .papers: NavigationStack { PapersPage(store: store) }
        case .purse: NavigationStack { PursePage(store: store) }
        case .flight(let id): NavigationStack { FlightPage(store: store, id: id).id(id) }
        }
    }
}

private struct SheetHead: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack {
            Text(title).font(Look.serif(25, .medium, relativeTo: .title2)).foregroundStyle(Look.ink)
            Spacer()
            RoundButton(symbol: "xmark", label: "Stäng", size: 42, action: close)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }
}

private struct DocSheet: View {
    let store: Store
    let id: String
    @State private var asking = false
    @State private var wish = ""
    @State private var sending = false
    @State private var big = false
    @State private var paper: SharedPaper?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private struct SharedPaper: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        let doc = store.docs[id]
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(doc?.title ?? "Dokumentet är borttaget")
                    .font(Look.serif(31, .medium, relativeTo: .largeTitle))
                    .foregroundStyle(Look.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let doc {
                    status(doc).padding(.bottom, 16)
                    DocBody(text: doc.text, live: doc.editing) { line in store.toggle(id, line: line, seen: doc.text) }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 6)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .top, spacing: 0) { bar(doc) }
        .safeAreaBar(edge: .bottom, spacing: 0) { if asking { ask } }
        .background(Look.page)
        .presentationBackground(Look.page)
        .presentationCornerRadius(34)
        .presentationDragIndicator(.visible)
        .animation(Look.spring, value: asking)
        .fullScreenCover(isPresented: $big) { BigText(lines: BigText.lines(of: doc?.text ?? "")) { big = false } }
        .sheet(item: $paper) { shared in
            ShareSheet(items: [shared.url]).presentationDetents([.medium, .large])
                .onDisappear { Peek.remove([shared.url]) }
        }
    }

    private func bar(_ doc: Doc?) -> some View {
        HStack(spacing: 10) {
            RoundButton(symbol: "xmark", label: "Stäng") { dismiss() }
            Spacer()
            if let doc {
                Menu {
                    Button(store.inPocket(id) ? "Ta bort från menyn" : "Lägg överst i menyn", systemImage: store.inPocket(id) ? "pin.slash" : "pin") {
                        Haptics.tap()
                        store.pin(id, !store.inPocket(id))
                    }
                    Button("Visa stort", systemImage: "textformat.size.larger") { big = true }
                    Button("Dela som PDF", systemImage: "doc.richtext") {
                        if let url = Paper.pdf(doc) { paper = SharedPaper(url: url) } else { store.say("Det gick inte att göra en PDF.") }
                    }
                    ShareLink(item: doc.title + "\n\n" + doc.text) { Label("Dela texten", systemImage: "square.and.arrow.up") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Look.ink)
                        .frame(width: 46, height: 46)
                        .contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Mer")
                .accessibilityIdentifier("mer")
                RoundButton(symbol: "pencil", label: "Be om en ändring") {
                    asking = true
                    focused = true
                }
                .accessibilityIdentifier("penna")
            }
        }
        .padding(.horizontal, 15)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private func status(_ doc: Doc) -> some View {
        HStack(spacing: 7) {
            if doc.editing { BeatDot() }
            Text(doc.editing ? "Duet skriver" : "Uppdaterad " + Clock.ago(doc.updatedAt))
        }
        .font(Look.sans(14, relativeTo: .footnote))
        .foregroundStyle(doc.editing ? Look.accentText : Look.faint)
        .animation(Look.spring, value: doc.editing)
    }

    private var ask: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Vad ska ändras?", text: $wish, axis: .vertical)
                .font(Look.sans(17))
                .lineLimit(1...4)
                .focused($focused)
                .tint(Look.accent)
                .padding(.leading, 14)
                .padding(.vertical, 11)
            Button { send() } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Look.onInk)
                    .frame(width: 44, height: 44)
                    .background(Look.ink.opacity(clean.isEmpty || sending ? 0.3 : 1), in: .circle)
            }
            .buttonStyle(Press())
            .disabled(clean.isEmpty || sending)
            .accessibilityLabel("Skicka")
        }
        .padding(5)
        .glassEffect(.regular, in: .rect(cornerRadius: 27))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var clean: String { wish.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        guard let doc = store.docs[id], !clean.isEmpty, !sending else { return }
        let text = clean
        sending = true
        Task {
            if await store.post(text, doc: id, to: doc.threadId) != nil {
                wish = ""
                asking = false
                focused = false
            }
            sending = false
        }
    }
}

private struct ThreadSheet: View {
    let store: Store
    @State private var name = ""
    @State private var original: ChatThread?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let thread = store.here
        let docs = store.docs.values.filter { $0.threadId == thread?.id }.sorted { $0.updatedAt > $1.updatedAt }
        VStack(spacing: 0) {
            SheetHead(title: thread?.main == true ? "Allt" : "Tråden") { dismiss() }
            List {
                Group {
                    if let thread, !thread.main {
                        Section("Namn") {
                            TextField("Namn", text: $name)
                                .submitLabel(.done)
                                .onSubmit { save() }
                        }
                    }
                    if let thread {
                        Section {
                            Button {
                                store.afterClosing = { if store.at == thread.id, store.sheet == nil { store.talking = true } }
                                store.sheet = nil
                            } label: { Label("Prata här", systemImage: "waveform").foregroundStyle(Look.ink) }
                            ThinkPicker(store: store, thread: thread, title: "Hur mycket den tänker")
                        }
                    }
                    Section("Skapat här") {
                        if docs.isEmpty { Text("Inget än").foregroundStyle(Look.muted) }
                        ForEach(docs) { doc in
                            Button { store.sheet = .doc(doc.id) } label: {
                                Label(doc.title, systemImage: doc.symbol).foregroundStyle(Look.ink)
                            }
                        }
                    }
                    if let thread, !thread.main {
                        Section {
                            Button("Ta bort tråden", role: .destructive) {
                                Haptics.warning()
                                store.removeThread(thread.id)
                            }
                        } footer: {
                            Text("Chatten och det som skapats här försvinner. Du kan ångra dig i några sekunder.")
                        }
                    }
                }
                .listRowBackground(Look.card)
            }
            .scrollContentBackground(.hidden)
        }
        .background(Look.page)
        .presentationBackground(Look.page)
        .presentationDetents([.medium, .large])
        .presentationCornerRadius(34)
        .onAppear { original = thread; name = thread?.title ?? "" }
        .onDisappear { save() }
    }

    private func save() {
        guard let original, original.title != name else { return }
        store.rename(name, in: original.id)
        self.original = store.threads[original.id]
    }
}

private struct SettingsSheet: View {
    let store: Store
    @State private var name = ""
    @State private var unpairing = false
    @State private var picking = false
    @State private var town = ""
    @State private var lost = false
    @AppStorage(Style.key) private var style = Style.light
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Group {
                    about
                    appearance
                    memories
                    claude
                    logins
                    awake
                    Section {
                        NavigationLink { TripPage(store: store) } label: { Label("Inför resan", systemImage: "airplane") }
                        if store.renewal?.finns == true {
                            NavigationLink { RenewalPage(store: store) } label: { Label("Appen på telefonen", systemImage: "iphone") }
                        }
                    }
                    Section {
                        NavigationLink { CallPage(store: store) } label: { Label("Samtal", systemImage: "phone") }
                        NavigationLink { WidgetPage() } label: { Label("Widgetar och genvägar", systemImage: "square.grid.2x2") }
                        NavigationLink { DevicesPage(store: store) } label: { Label("Fler enheter", systemImage: "laptopcomputer.and.iphone") }
                        NavigationLink { WatchPage() } label: { Label("Klockan", systemImage: "applewatch") }.disabled(store.isDemo)
                    }
                    quota
                    Section {
                        Button(store.isDemo ? "Avsluta provet" : "Koppla från servern", role: .destructive) { unpairing = true }
                    } footer: {
                        Text(store.isDemo ? "Allt du ser här är påhittat." : "Trådarna ligger kvar på servern." + signed)
                    }
                }
                .listRowBackground(Look.card)
            }
            .scrollContentBackground(.hidden)
            .background(Look.page)
            .navigationTitle("Inställningar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Stäng", systemImage: "xmark") { dismiss() } } }
        }
        .tint(Look.accentText)
        .presentationBackground(Look.page)
        .presentationCornerRadius(34)
        .onAppear {
            name = store.settings.name
            town = Self.place?.name ?? ""
        }
        .onDisappear {
            saveName()
            saveTown()
        }
        .confirmationDialog("Koppla från?", isPresented: $unpairing, titleVisibility: .visible) {
            Button("Koppla från", role: .destructive) {
                dismiss()
                store.unpair()
            }
        } message: { Text("Du behöver en ny kod för att koppla telefonen igen.") }
    }

    private var signed: String {
        guard let day = Signing.text else { return "" }
        return store.renewal?.ready == true ? " Appen går att öppna till " + day + ", och servern förnyar den innan dess."
            : " Appen behöver installeras om senast " + day + "."
    }

    private var appearance: some View {
        Section("Utseende") {
            Picker("Utseende", selection: $style) {
                ForEach(Style.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.vertical, 4)
            .accessibilityIdentifier("utseende")
        }
    }

    private static var place: Place? { Place(UserDefaults.standard.string(forKey: Place.key) ?? "") }

    /// Bara den senaste sökningen gäller, även om arket har stängts och öppnats.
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

    private func saveName() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.paired, clean != store.settings.name { store.change { $0.name = clean } }
    }

    private var about: some View {
        Section {
            HStack {
                Text("Namn")
                TextField("Vad ska jag kalla dig?", text: $name).multilineTextAlignment(.trailing).submitLabel(.done).onSubmit(saveName)
            }
            Toggle("Morgonrapport", isOn: Binding(get: { store.settings.brief.on }, set: { on in store.change { $0.brief.on = on } }))
            if store.settings.brief.on {
                DatePicker("Tid", selection: time, displayedComponents: .hourAndMinute)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack {
                        Text("Ort för solen")
                        TextField("Till exempel Stockholm", text: $town).multilineTextAlignment(.trailing).submitLabel(.done).onSubmit(saveTown)
                    }
                    if lost { Text("Jag hittar ingen sådan ort").font(Look.sans(13.5, relativeTo: .footnote)).foregroundStyle(Look.amber) }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Hur mycket den tänker")
                Picker("Hur mycket den tänker", selection: Binding(get: { store.settings.effort }, set: { new in store.change { $0.effort = new } })) {
                    Text("Snabb").tag("low")
                    Text("Lagom").tag("medium")
                    Text("Grundlig").tag("high")
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 4)
            if let main = store.threads[ChatThread.mainID] { ThinkPicker(store: store, thread: main, title: "I Allt och på klockan") }
            Toggle("Se min kalender", isOn: Binding(get: { store.sharesCalendar }, set: { on in Task { await store.shareCalendar(on) } }))
            Toggle("Arbeta på natten", isOn: Binding(get: { store.settings.night?.on ?? true }, set: { on in store.change { $0.night = .init(on: on) } }))
            Toggle("Kvällssidan", isOn: Binding(get: { store.settings.kvall?.on ?? true }, set: { on in store.change { $0.kvall = .init(on: on) } }))
            Picker("Hör av sig själv", selection: Binding(get: { store.settings.initiativ ?? "vanlig" }, set: { new in store.change { $0.initiativ = new } })) {
                Text("Aldrig").tag("av")
                Text("Ibland").tag("lugn")
                Text("När det behövs").tag("vanlig")
            }
            .pickerStyle(.menu)
            NavigationLink { WatchedPage(store: store) } label: { Text("Det här håller Duet koll på") }
        } footer: {
            Text("På natten förbereder jag morgonen och städar minnet, alltid på nivån Snabb. Kvällssidan gör teckningar av dagens bilder när du har tagit minst två. Från kalendern läser jag titel, tid och plats tre veckor framåt. Klockslagen följer tiden där telefonen är.")
        }
    }

    private var awake: some View {
        Section {
            LabeledContent("Bark", value: store.barkOn ? "Kopplad" : "Inte kopplad")
            Button(store.barkOn ? "Öppna guiden för Bark igen" : "Koppla Bark") { store.openBarkGuide { openURL($0) } }
            Toggle("Håll Duet vaken", isOn: Binding(get: { KeepAwake.shared.on }, set: { KeepAwake.shared.set($0) }))
                .disabled(store.isDemo)
            if KeepAwake.shared.on, let contact = KeepAwake.shared.contact {
                LabeledContent("Senaste kontakt i bakgrunden", value: Clock.time(contact.timeIntervalSince1970 * 1000))
            }
        } header: { Text("Notiser") } footer: {
            Text(store.barkOn
                ? "Notiserna kommer via appen Bark, även när Duet är stängd. Följ sista steget i guiden så väcks Duet och visar dem själv. Håll Duet vaken behövs då inte. Det spelar ett helt tyst ljud i bakgrunden och drar lite mer batteri."
                : "Med appen Bark kommer notiserna även när Duet är stängd. Håll Duet vaken spelar i stället ett helt tyst ljud i bakgrunden. Det drar lite mer batteri och slutar fungera om du sveper bort appen.")
        }
    }

    private var logins: some View {
        Section {
            Button("Glöm alla inloggningar", role: .destructive) { store.forgetLogins() }
        } header: { Text("Webbläsaren") } footer: {
            Text("Sajter du loggar in på i Duets webbläsare kommer ihåg dig till nästa gång. Inloggningarna ligger bara på din server.")
        }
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

    private var quota: some View {
        Section("Ditt Claude-konto") {
            if let part = store.usage?.fiveHour { bar("Kvoten för fem timmar", part) }
            if let part = store.usage?.week { bar("Kvoten för veckan", part) }
            NavigationLink { AccountPage(store: store) } label: { Text("Inloggningen i Claude") }
        }
    }

    private func bar(_ title: String, _ part: Double) -> some View {
        let used = min(1, max(0, part))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((used * 100).rounded())) %").foregroundStyle(Look.muted).monospacedDigit()
            }
            ProgressView(value: used).tint(used > 0.85 ? Look.red : Look.accent)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct ThinkPicker: View {
    let store: Store
    let thread: ChatThread
    let title: String

    var body: some View {
        Picker(title, selection: Binding(get: { thread.effort ?? "" }, set: { store.think($0.isEmpty ? nil : $0, in: thread.id) })) {
            Text("Som vanligt").tag("")
            Text("Snabb").tag("low")
            Text("Lagom").tag("medium")
            Text("Grundlig").tag("high")
        }
        .pickerStyle(.menu)
    }
}

// MARK: Rutiner

private struct RoutineSheet: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.routines.isEmpty { Text("Inga rutiner än").foregroundStyle(Look.muted) }
                    ForEach(store.routines) { row($0) }
                } footer: { Text(hint) }
                .listRowBackground(Look.card)
            }
            .scrollContentBackground(.hidden)
            .background(Look.page)
            .navigationTitle("Rutiner")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Stäng", systemImage: "xmark") { dismiss() } } }
        }
        .tint(Look.accentText)
        .presentationBackground(Look.page)
        .presentationCornerRadius(34)
    }

    private let hint = "Be om en ny i chatten, till exempel ”påminn mig i morgon kl. 15” eller ”kolla veckans matpriser varje söndag”."

    private func row(_ routine: Routine) -> some View {
        NavigationLink { RoutinePage(store: store, id: routine.id) } label: {
            HStack(spacing: 14) {
                Image(systemName: routine.symbol).font(.system(size: 17)).foregroundStyle(routine.on ? Look.accentText : Look.faint).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(routine.title).foregroundStyle(routine.on ? Look.ink : Look.faint)
                    Text(routine.on ? routine.when + (routine.ring == true ? ", ringer upp dig" : routine.quiet == true ? ", bara vid nyheter" : "") : "Avstängd").font(Look.sans(14.5, relativeTo: .subheadline)).foregroundStyle(Look.muted)
                }
            }
            .padding(.vertical, 3)
        }
    }
}

private struct RoutinePage: View {
    let store: Store
    let id: String
    @State private var draft: Routine?
    @Environment(\.dismiss) private var dismiss

    private var saved: Routine? { store.routines.first { $0.id == id } }

    var body: some View {
        List {
            if let routine = draft ?? saved {
                Group {
                    Section { Toggle("På", isOn: Binding(get: { routine.on }, set: { on in edit { $0.on = on } })) }
                    Section("När") {
                        DatePicker("Tid", selection: time(routine), displayedComponents: routine.date == nil ? [.hourAndMinute] : [.date, .hourAndMinute])
                        if let days = routine.days { week(days) }
                    }
                    Section {
                        Toggle("Ring upp mig", isOn: Binding(get: { routine.ring == true }, set: { on in edit { $0.ring = on } }))
                    } footer: { Text("Svarar du inte kommer det som ett meddelande.") }
                    Section(routine.isTask ? "Uppdraget" : "Påminnelsen") {
                        Text(routine.text).textSelection(.enabled)
                        if let thread = store.threads[routine.threadId] {
                            HStack {
                                Text("Tråd")
                                Spacer()
                                Text(thread.title).foregroundStyle(Look.muted)
                            }
                        }
                    }
                    Section {
                        Button("Ta bort", role: .destructive) {
                            draft = nil
                            store.remove(routine)
                            dismiss()
                        }
                    }
                }
                .listRowBackground(Look.card)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .navigationTitle(saved?.title ?? "Rutin")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if let draft { store.change(draft) } }
    }

    /// Sparas när man lämnar sidan, så att servern inte får varje steg på hjulet.
    private func edit(_ change: (inout Routine) -> Void) {
        guard var next = draft ?? saved else { return }
        change(&next)
        draft = next
    }

    private func time(_ routine: Routine) -> Binding<Date> {
        let form = DateFormatter()
        form.locale = Locale(identifier: "en_US_POSIX")
        form.dateFormat = "yyyy-MM-dd HH:mm"
        return Binding {
            form.date(from: (routine.date ?? "2026-01-01") + " " + routine.time) ?? Date()
        } set: { date in
            let parts = form.string(from: date).split(separator: " ").map(String.init)
            edit {
                $0.time = parts[1]
                if $0.date != nil { $0.date = parts[0] }
            }
        }
    }

    private func week(_ days: [Int]) -> some View {
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { day in
                let on = days.contains(day)
                Button {
                    Haptics.tap()
                    let next = on ? days.filter { $0 != day } : (days + [day]).sorted()
                    if !next.isEmpty { edit { $0.days = next } }
                } label: {
                    Text(Routine.short[day - 1].prefix(2).capitalized)
                        .font(Look.sans(14, .medium, relativeTo: .footnote))
                        .foregroundStyle(on ? Look.onInk : Look.ink)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(on ? Look.ink : Look.bubble, in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Routine.short[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: Koppla

struct PairView: View {
    let store: Store
    @Binding var incoming: PairLink?
    @State private var address = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Figure(mode: busy ? .think : .idle, size: 132).padding(.top, 56)
                Text("Hej!").font(Look.serif(37, .medium, relativeTo: .largeTitle)).padding(.top, 6)
                Text("Öppna kopplingslänken från din server, eller skriv in adressen och koden här.")
                    .font(Look.sans(16.5))
                    .foregroundStyle(Look.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                    .padding(.top, 8)
                VStack(spacing: 10) {
                    field("Adress", text: $address).keyboardType(.URL).textContentType(.URL)
                    field("Sexsiffrig kod", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    if let problem {
                        Text(problem).font(Look.sans(15, relativeTo: .subheadline)).foregroundStyle(Look.red).multilineTextAlignment(.center)
                    }
                    Pill(title: busy ? "Kopplar" : "Koppla", kind: .go) { pair(PairLink(link: address) ?? PairLink(address: address, code: code)) }
                        .disabled(busy)
                    Button("Titta runt med påhittat innehåll") { store.useDemo() }
                        .font(Look.sans(15.5, relativeTo: .subheadline))
                        .foregroundStyle(Look.muted)
                        .frame(minHeight: 48)
                }
                .frame(maxWidth: 330)
                .padding(.top, 28)
            }
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Look.page.ignoresSafeArea())
        .alert("Koppla till den här servern?", isPresented: asking, presenting: incoming) { link in
            Button("Koppla") { pair(link) }
            Button("Avbryt", role: .cancel) {}
        } message: { link in Text(link.base.host() ?? "") }
    }

    private var asking: Binding<Bool> { Binding(get: { incoming != nil }, set: { if !$0 { incoming = nil } }) }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .font(Look.sans(17))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .tint(Look.accent)
            .padding(.horizontal, 18)
            .frame(minHeight: 52)
            .background(Look.card, in: .capsule)
            .overlay { Capsule().strokeBorder(Look.line, lineWidth: 1) }
    }

    private func pair(_ link: PairLink?) {
        guard let link else {
            problem = "Adressen ska börja med https och koden ha sex siffror."
            return
        }
        busy = true
        problem = nil
        Task {
            do { try await store.pair(link) } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? "Det gick inte."
            }
            busy = false
        }
    }
}
