import SwiftUI
import UIKit

/// En utgift på resan. Kronorna räknas en gång, med kursen den dagen.
struct Spend: Codable, Equatable, Identifiable {
    var id: String
    var belopp: Double
    var valuta: String
    var sek: Double?
    var text: String
    var sort: String
    var at: Double
    /// Dagen där köpet gjordes, "2026-12-26". Den ändras inte när man kommer till en annan tidszon.
    var dag: String?

    var day: String { dag ?? TripNow.day(Clock.date(at)) }

    var body: [String: Any] {
        var all: [String: Any] = ["id": id, "belopp": belopp, "valuta": valuta, "text": text, "sort": sort, "at": at, "dag": day]
        if let sek { all["sek"] = sek }
        return all
    }

    /// Ändrar man bara orden är det samma köp, med den kurs som gällde då.
    func replacing(_ old: Spend) -> Spend {
        var new = self
        new.id = old.id
        new.at = old.at
        new.dag = old.dag
        if belopp == old.belopp, valuta == old.valuta { new.sek = old.sek }
        return new
    }

    var name: String { text.isEmpty ? "Utgift" : text }
    var crowns: String { sek.map { Money.text($0) + "\u{A0}kr" } ?? "?" }
    /// Det man betalade, när det inte var i kronor.
    var foreign: String? { valuta == "SEK" ? nil : QuickSum.shown(belopp, valuta) }
    /// Raden som den skrevs, för att kunna ändra den.
    var line: String { (QuickSum.exact(belopp, valuta) + " " + text).trimmingCharacters(in: .whitespaces) }

    var symbol: String {
        switch sort {
        case "mat": "fork.knife"
        case "resa": "car.side"
        case "boende": "bed.double"
        case "kul": "ticket"
        case "köp": "bag"
        default: "circle.dotted"
        }
    }

    /// Början på orden som säger vad det gäller.
    private static let hints: [(sort: String, words: [String])] = [
        ("mat", ["mat", "middag", "lunch", "frukost", "kaffe", "öl", "fika", "glass", "pho", "phở", "bun", "bún", "banh", "bánh", "bia", "rest", "vatten", "juice", "dric", "bar", "snack", "frukt", "nudl", "vin", "te", "café", "cafe"]),
        ("resa", ["taxi", "grab", "buss", "tåg", "flyg", "båt", "färj", "cykel", "moped", "moto", "bensin", "skoter", "transport", "bil"]),
        ("boende", ["hotel", "hostel", "rum", "boende", "natt", "nätter", "airbnb"]),
        ("kul", ["muse", "entr", "inträde", "tur", "utflykt", "bio", "massage", "spa", "dyk", "show", "guide", "tempel"]),
        ("köp", ["tröj", "sko", "souvenir", "present", "kläd", "väsk", "marknad", "köp", "sim", "apotek", "medicin", "skjort"]),
    ]

    static func sort(of text: String) -> String {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        for word in words {
            // Korta ord måste stämma helt, annars blir en tekanna mat och en bilaga resa.
            for (sort, starts) in hints where starts.contains(where: { $0.count < 4 ? word == $0 : word.hasPrefix($0) }) { return sort }
        }
        return "annat"
    }

    /// "450k middag" blir en utgift. Nil när det inte finns något belopp i raden.
    static func read(_ line: String, rates: Rates?, local: String?, id: String = "u" + UUID().uuidString.lowercased(), at: Double = Clock.now) -> Spend? {
        guard let cost = QuickSum.cost(line, local: local) else { return nil }
        let sek = cost.code == "SEK" ? cost.amount : rates?.rates[cost.code].flatMap { $0 > 0 ? cost.amount / $0 : nil }
        let text = String(cost.words.prefix(1).uppercased() + cost.words.dropFirst().prefix(79))
        return Spend(id: id, belopp: cost.amount, valuta: cost.code, sek: sek.map { ($0 * 100).rounded() / 100 }, text: text, sort: sort(of: text), at: at, dag: TripNow.day(Clock.date(at)))
    }
}

/// Något som servern inte har fått än. Utan `spend` är posten borttagen.
struct PurseChange: Codable, Equatable {
    let id: String
    var spend: Spend?
    /// Servern gör varje ändring en gång, även om svaret försvann och den skickas om.
    var key = UUID().uuidString.lowercased()

    /// Har servern fått den här? Då kan det den skickade nyss vara nyare än svaret.
    func done(in list: [Spend]) -> Bool {
        let there = list.first { $0.id == id }
        return there?.belopp == spend?.belopp && there?.valuta == spend?.valuta && there?.text == spend?.text
    }
}

extension PurseChange {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        spend = try box.decodeIfPresent(Spend.self, forKey: .spend)
        key = try box.decodeIfPresent(String.self, forKey: .key) ?? UUID().uuidString.lowercased()
    }
}

/// Utgifterna uppdelade på dagar, den senaste först.
struct Purse {
    struct Day: Identifiable {
        /// "2026-12-26"
        let id: String
        let spends: [Spend]
        var at: Double { Purse.noon(id) }
        var total: Double { spends.reduce(0) { $0 + ($1.sek ?? 0) } }
    }
    /// Efter ett så långt uppehåll är det en ny resa.
    private static let pause = 21 * 86_400_000.0

    let days: [Day]
    /// Den senaste resan.
    let total: Double
    private let start: String?

    init(_ spends: [Spend]) {
        let sorted = spends.sorted { $0.at > $1.at }
        days = Dictionary(grouping: sorted, by: \.day).map { Day(id: $0.key, spends: $0.value) }.sorted { $0.id > $1.id }
        var sum = 0.0
        var first: Spend?
        for spend in sorted {
            if let first, first.at - spend.at >= Self.pause { break }
            sum += spend.sek ?? 0
            first = spend
        }
        total = sum
        start = first?.day
    }

    /// Mitt på dagen, så att den heter likadant var man än är.
    static func noon(_ day: String) -> Double {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
        return (date?.timeIntervalSince1970 ?? 0) * 1000
    }

    /// Kronor per dag, den sista är i dag. Dagarna före resan är inte med.
    func bars(_ most: Int, now: Double = Clock.now) -> [(at: Double, sum: Double)] {
        guard let start else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = Clock.date(Self.noon(TripNow.day(Clock.date(now))))
        return (0..<most).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            let id = TripNow.day(day)
            guard id >= start || back == 0 else { return nil }
            return (at: Self.noon(id), sum: days.first { $0.id == id }?.total ?? 0)
        }
    }
}

// MARK: Sidan

/// Reskassan. Raden man skriver kommer ut ur springan som ett kvitto.
struct PursePage: View {
    let store: Store
    @State private var line = ""
    @State private var changing: Spend?
    @State private var printed = 0
    @State private var risen = false
    @FocusState private var writing: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let purse = Purse(store.purse)
        ScrollView {
            VStack(spacing: 0) {
                if purse.days.isEmpty { empty } else {
                    top(purse)
                    receipt(purse)
                }
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Look.page)
        .safeAreaInset(edge: .bottom, spacing: 0) { field }
        .navigationTitle("Reskassan")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: printed)
        .task {
            if purse.days.isEmpty { writing = true }
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(calm ? nil : .spring(duration: 0.7, bounce: 0.3)) { risen = true }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Figure(mode: .idle, size: 104)
            Text("Vad kostade det?").font(Look.serif(28, .medium, relativeTo: .title)).foregroundStyle(Look.ink)
            Text("Skriv till exempel 450k middag, så räknar jag om till kronor och håller koll. Det fungerar utan nät.")
                .font(Look.sans(16.5))
                .foregroundStyle(Look.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(.top, 56)
    }

    private func top(_ purse: Purse) -> some View {
        let bars = purse.bars(7)
        let today: Double = bars.last?.sum ?? 0
        return VStack(spacing: 0) {
            Text(Money.text(today) + "\u{A0}kr")
                .font(Look.serif(54, .medium, relativeTo: .largeTitle))
                .foregroundStyle(Look.ink)
                .contentTransition(.numericText(value: today))
                .animation(Look.glide, value: today)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(bars.count > 1 ? "i dag, och " + Money.text(purse.total) + "\u{A0}kr hittills på resan" : "i dag")
                .font(Look.sans(16, relativeTo: .callout))
                .foregroundStyle(Look.muted)
            if bars.count > 1 { DayBars(bars: bars, risen: risen).padding(.top, 22) }
        }
        .padding(.top, 10)
        .padding(.horizontal, 28)
        .accessibilityElement(children: .combine)
    }

    // MARK: Kvittot

    private func receipt(_ purse: Purse) -> some View {
        VStack(spacing: 0) {
            // Springan som kvittot kommer ut ur.
            Capsule().fill(Look.ink.opacity(0.85)).frame(height: 5).padding(.horizontal, 14).zIndex(1)
            VStack(spacing: 0) {
                ForEach(Array(purse.days.enumerated()), id: \.element.id) { index, day in
                    if index > 0 { Dots().padding(.horizontal, 18).padding(.top, 10) }
                    heading(day)
                    ForEach(day.spends) { spend in
                        row(spend)
                            .transition(calm ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 26)
            .background(Look.card)
            .clipShape(TornEdge())
            .shadow(color: Look.shade.opacity(0.08), radius: 12, y: 5)
            .padding(.horizontal, 26)
            .padding(.top, -2.5)
        }
        .padding(.top, 26)
        .animation(calm ? nil : .spring(duration: 0.55, bounce: 0.18), value: store.purse)
    }

    private func heading(_ day: Purse.Day) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title(day.at)).font(Look.serif(18, .medium, relativeTo: .headline)).foregroundStyle(Look.ink)
            Spacer(minLength: 12)
            Text(Money.text(day.total) + "\u{A0}kr")
                .font(Look.serif(17, .regular, relativeTo: .callout))
                .foregroundStyle(Look.muted)
                .contentTransition(.numericText(value: day.total))
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func title(_ at: Double) -> String {
        let name = Clock.day(at)
        return name == "Idag" ? "I dag" : name == "Igår" ? "I går" : name.prefix(1).uppercased() + name.dropFirst()
    }

    private func row(_ spend: Spend) -> some View {
        Button {
            Haptics.tap()
            changing = spend
            line = spend.line
            writing = true
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: spend.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Look.accentText)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(spend.name).font(Look.sans(16.5)).foregroundStyle(Look.ink).multilineTextAlignment(.leading)
                    Text(under(spend)).font(Look.sans(13.5, relativeTo: .footnote)).foregroundStyle(Look.muted)
                }
                Spacer(minLength: 10)
                Text(spend.crowns).font(Look.serif(17, .regular, relativeTo: .body)).monospacedDigit().foregroundStyle(Look.ink)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .background(changing?.id == spend.id ? Look.tint : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.985))
        .contextMenu {
            Button("Ta bort", systemImage: "trash", role: .destructive) { drop(spend) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ändrar raden")
        .accessibilityAction(named: "Ta bort") { drop(spend) }
    }

    private func under(_ spend: Spend) -> String {
        var parts = [spend.foreign, Clock.time(spend.at)].compactMap { $0 }
        if store.offline, store.waits(spend.id) { parts.append("bara i telefonen än") }
        return parts.joined(separator: ", ")
    }

    private func drop(_ spend: Spend) {
        if changing?.id == spend.id { stop() }
        store.refund(spend.id)
    }

    private func stop() {
        changing = nil
        line = ""
    }

    // MARK: Fältet

    private var read: Spend? {
        let spend = Spend.read(line, rates: store.rates, local: store.currency)
        return changing.flatMap { spend?.replacing($0) } ?? spend
    }

    private var field: some View {
        let found = read
        return VStack(alignment: .leading, spacing: 0) {
            if let found {
                Text(preview(found))
                    .font(Look.sans(15.5, relativeTo: .callout))
                    .foregroundStyle(Look.accentText)
                    .contentTransition(.numericText())
                    .padding(.leading, 15)
                    .padding(.top, 9)
                    .transition(.opacity)
            }
            HStack(spacing: 0) {
                TextField("450k middag", text: $line, prompt: Text("450k middag").foregroundStyle(Look.muted))
                    .font(Look.sans(17))
                    .foregroundStyle(Look.ink)
                    .tint(Look.accent)
                    .focused($writing)
                    .submitLabel(.done)
                    .onSubmit { add() }
                    .padding(.leading, 15)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("utgift")
                if changing != nil {
                    Button("Avbryt") { stop() }
                        .font(Look.sans(15.5, relativeTo: .callout))
                        .foregroundStyle(Look.muted)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                }
                Button(action: add) {
                    MorphKey(role: .send, listening: false)
                }
                .buttonStyle(Press(scale: 0.88))
                .opacity(found == nil ? 0.35 : 1)
                .disabled(found == nil)
                .accessibilityLabel(changing == nil ? "Lägg till" : "Spara")
                .accessibilityIdentifier("lagg-till")
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .animation(Look.glide, value: found?.belopp)
        .animation(Look.glide, value: changing?.id)
    }

    /// Hur raden har lästs. Kronor syns också, annars märks det inte om en dong har blivit en krona.
    private func preview(_ spend: Spend) -> String {
        guard let foreign = spend.foreign else { return QuickSum.exact(spend.belopp, spend.valuta) }
        return spend.sek == nil ? foreign : foreign + " ≈ " + spend.crowns
    }

    private func add() {
        guard let spend = read else { return }
        store.pay(spend)
        stop()
        print()
    }

    /// Skrivaren hackar till tre gånger när raden matas ut.
    private func print() {
        Task {
            for _ in 0..<3 {
                printed += 1
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }
}

// MARK: Delarna

/// Dagarna som staplar, med figurens svarta linje som snittet.
private struct DayBars: View {
    let bars: [(at: Double, sum: Double)]
    let risen: Bool

    var body: some View {
        let top: Double = max(1, bars.map(\.sum).max() ?? 1)
        let mean: Double = bars.reduce(0) { $0 + $1.sum } / Double(max(1, bars.count))
        VStack(spacing: 7) {
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(Array(bars.enumerated()), id: \.element.at) { index, bar in
                    let tall: CGFloat = risen ? max(6, 84 * bar.sum / top) : 6
                    Capsule()
                        .fill(index == bars.count - 1 ? Look.accent : Look.accent.opacity(0.32))
                        .frame(maxWidth: 30)
                        .frame(height: tall)
                        .frame(maxWidth: .infinity)
                        .animation(.spring(duration: 0.6, bounce: 0.35).delay(Double(index) * 0.05), value: risen)
                        .animation(Look.spring, value: bar.sum)
                }
            }
            .frame(height: 84, alignment: .bottom)
            .overlay(alignment: .bottom) {
                Wave()
                    .trim(from: 0, to: risen ? 1 : 0)
                    .stroke(Look.ink, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .frame(height: 8)
                    .offset(y: -(84 * mean / top) + 4)
                    .animation(.easeInOut(duration: 0.8).delay(0.25), value: risen)
            }
            HStack(spacing: 12) {
                ForEach(bars, id: \.at) { bar in
                    Text(Self.letter(bar.at)).font(Look.sans(12.5, relativeTo: .caption)).foregroundStyle(Look.muted).frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: CGFloat(bars.count) * 46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("I snitt " + Money.text(mean) + " kronor om dagen")
    }

    private static func letter(_ at: Double) -> String { String(Clock.long(at).prefix(2)) }
}

private struct Wave: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            for step in 0...60 {
                let part = Double(step) / 60
                let point = CGPoint(x: rect.minX + rect.width * part, y: rect.midY + sin(part * .pi * 4) * rect.height * 0.3)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }
}

private struct Dots: View {
    var body: some View {
        Line().stroke(Look.faint.opacity(0.7), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.1, 6])).frame(height: 2)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

/// Avrivet nertill, som ett riktigt kvitto.
struct TornEdge: Shape {
    func path(in rect: CGRect) -> Path {
        let teeth = max(6, Int((rect.width / 13).rounded()))
        let wide: CGFloat = rect.width / CGFloat(teeth)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 7))
            for tooth in 0..<teeth {
                let right: CGFloat = rect.maxX - CGFloat(tooth) * wide
                path.addLine(to: CGPoint(x: right - wide / 2, y: rect.maxY))
                path.addLine(to: CGPoint(x: right - wide, y: rect.maxY - 7))
            }
            path.closeSubpath()
        }
    }
}

// MARK: I samtalet

/// Kvittot när Duet har skrivit upp något. Ett tryck öppnar kassan.
struct SlipRow: View {
    let store: Store
    let message: Message

    var body: some View {
        let ids = message.data.kassa ?? []
        let list = store.purse.filter { ids.contains($0.id) }
        if list.isEmpty {
            Text(message.text).font(Look.sans(15.5, relativeTo: .callout)).foregroundStyle(Look.muted)
        } else {
            Button { store.sheet = .purse } label: { slip(list) }
                .buttonStyle(Press(scale: 0.97))
                .accessibilityElement(children: .combine)
                .accessibilityHint("Öppnar reskassan")
        }
    }

    private func slip(_ list: [Spend]) -> some View {
        let day = Purse(store.purse).days.first { $0.spends.contains { $0.id == list[0].id } }
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(list) { spend in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(spend.name).font(Look.sans(16.5)).foregroundStyle(Look.ink)
                        if let foreign = spend.foreign { Text(foreign).font(Look.sans(13.5, relativeTo: .footnote)).foregroundStyle(Look.muted) }
                    }
                    Spacer(minLength: 24)
                    Text(spend.crowns).font(Look.serif(17, .regular, relativeTo: .body)).monospacedDigit().foregroundStyle(Look.ink)
                }
            }
            if let day, day.spends.count > list.count {
                Dots()
                HStack {
                    Text("Hela dagen").foregroundStyle(Look.muted)
                    Spacer(minLength: 24)
                    Text(Money.text(day.total) + "\u{A0}kr").font(Look.serif(17, .medium, relativeTo: .body)).monospacedDigit().foregroundStyle(Look.ink)
                }
                .font(Look.sans(15.5, relativeTo: .callout))
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 18)
        .padding(.top, 15)
        .padding(.bottom, 23)
        .frame(maxWidth: 300)
        .background(Look.card)
        .clipShape(TornEdge())
        .shadow(color: Look.shade.opacity(0.07), radius: 8, y: 3)
    }
}
