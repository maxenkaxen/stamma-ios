import SwiftUI
import UIKit

/// En stämpel i passet: en gång för varje plats man kommer fram till.
struct Arrived: Codable, Equatable, Identifiable {
    let city: String
    /// Landet, när staden inte räcker.
    let land: String
    let zone: String
    let at: Double
    var id: String { city + String(Int(at)) }
}

/// Det man behöver veta i ett land innan man har hunnit få nät. Numren är hämtade från ambassaden och UD.
struct Land {
    let name: String
    let zones: [String]
    let tongue: String
    let police: String
    let fire: String
    let ambulance: String
    /// Ordet där och vad det betyder.
    var phrases: [(own: String, mean: String)] = []
    var embassy: (name: String, number: String)?

    static let all: [Land] = [
        Land(name: "Vietnam", zones: ["Asia/Ho_Chi_Minh", "Asia/Saigon", "Asia/Hanoi"], tongue: "vi-VN", police: "113", fire: "114", ambulance: "115",
             phrases: [("Xin chào", "Hej"), ("Cảm ơn", "Tack"), ("Bao nhiêu tiền?", "Vad kostar det?"), ("Không cay", "Inte stark"), ("Cho tôi tính tiền", "Notan, tack")],
             embassy: ("Ambassaden i Hanoi", "+84 24 372 604 00")), // hemlighetskoll:ok ambassadens växel
        Land(name: "Thailand", zones: ["Asia/Bangkok"], tongue: "th-TH", police: "191", fire: "199", ambulance: "1669"),
    ]
    var alarm: String { police == ambulance ? "I \(name): \(police) till ambulans, polis och brandkår." : "I \(name): ambulans \(ambulance), polis \(police), brandkår \(fire)." }

    /// Det Duet kan svara med utan nät.
    var notes: [Recall.Note] {
        var list: [Recall.Note] = [.init("UD-jouren svarar svenskar dygnet runt på \(Self.duty).", weight: 1.2)]
        if let embassy { list.append(.init("\(embassy.name) har telefon \(embassy.number).", weight: 1.3)) }
        for phrase in phrases { list.append(.init(words(phrase), weight: 1.3)) }
        return list
    }

    func words(_ phrase: (own: String, mean: String)) -> String {
        let mean = phrase.mean.trimmingCharacters(in: .punctuationCharacters)
        return "\(mean) heter \(phrase.own) på språket i \(name)."
    }

    static let sweden = Land(name: "Sverige", zones: ["Europe/Stockholm"], tongue: "sv-SE", police: "112", fire: "112", ambulance: "112")

    static func of(_ zone: String) -> Land? { all.first { $0.zones.contains(zone) } }

    /// UD-jouren svarar dygnet runt när en svensk är i akut nöd utomlands.
    static let duty = "+46 8 405 50 05" // hemlighetskoll:ok UD:s jour
}

enum Arrival {
    static let home = "Europe/Stockholm"
    private static let key = "stamplar"

    static var stamps: [Arrived] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Arrived].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(Array(newValue.suffix(60))), forKey: key) }
    }

    /// Har man precis kommit fram? Flyget vet bäst. Annars räcker det att telefonen har bytt tidszon.
    static func due(zone: String, flights: [Flight], stamps: [Arrived], now: Double = Clock.now) -> Arrived? {
        let hour = 3_600_000.0
        if flights.contains(where: { $0.stage(at: now) == .air }) { return nil }
        let last = flights.filter { $0.landar <= now }.max { $0.landar < $1.landar }
        // Byter man plan är man inte framme än, hur långt bytet än är.
        if let last, flights.contains(where: { $0.lyfter > now && $0.lyfter - last.landar < 24 * hour }) { return nil }
        if let flight = last, now - flight.landar < 20 * hour {
            if flight.till.zon == home { return nil }
            if stamps.contains(where: { $0.at > flight.lyfter && ($0.city == flight.till.ort || $0.zone == flight.till.zon) }) { return nil }
            return Arrived(city: flight.till.ort, land: Land.of(flight.till.zon)?.name ?? "", zone: flight.till.zon, at: now)
        }
        guard zone != home, zone.contains("/"), !zone.hasPrefix("Etc/") else { return nil }
        if let last = stamps.last, last.zone == zone || (Land.of(zone) != nil && Land.of(zone)?.name == Land.of(last.zone)?.name), now - last.at < 60 * 24 * hour { return nil }
        let city = zone.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone
        return Arrived(city: Land.of(zone)?.name ?? city, land: "", zone: zone, at: now)
    }
}

// MARK: Stämpeln

/// Bläck på papper: samma form och samma fläckar varje gång för samma stad.
struct PassportStamp: View {
    let arrived: Arrived
    var size: CGFloat = 236

    private var seed: Int { arrived.city.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } }

    var body: some View {
        let unit: CGFloat = size / 236
        ZStack {
            edge(unit)
            VStack(spacing: 5 * unit) {
                Emblem().stroke(Look.accent, style: StrokeStyle(lineWidth: 4 * unit, lineCap: .round)).frame(width: 74 * unit, height: 30 * unit)
                Text(arrived.city.uppercased(with: Locale(identifier: "sv_SE")))
                    .font(.system(size: 34 * unit, weight: .bold, design: .serif))
                    .tracking(2.5 * unit)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .frame(maxWidth: 176 * unit)
                Text(Self.date(arrived))
                    .font(.system(size: 14.5 * unit, weight: .semibold, design: .monospaced))
                if !arrived.land.isEmpty, arrived.land != arrived.city {
                    Text(arrived.land).font(.system(size: 14 * unit, weight: .medium, design: .serif))
                }
            }
        }
        .foregroundStyle(Look.accent)
        .frame(width: size, height: size * 0.8)
        .compositingGroup()
        .mask { worn }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stämpel: " + arrived.city + ", " + Self.date(arrived))
    }

    private static func date(_ arrived: Arrived) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "sv_SE")
        format.timeZone = TimeZone(identifier: arrived.zone)
        format.dateFormat = "d MMM yyyy"
        return format.string(from: Clock.date(arrived.at)).replacingOccurrences(of: ".", with: "")
    }

    @ViewBuilder private func edge(_ unit: CGFloat) -> some View {
        switch seed % 3 {
        case 0:
            Ellipse().strokeBorder(Look.accent, lineWidth: 5 * unit)
            Ellipse().inset(by: 9 * unit).strokeBorder(Look.accent, lineWidth: 1.6 * unit)
        case 1:
            Cut().stroke(Look.accent, lineWidth: 5 * unit).padding(3 * unit)
            Cut().stroke(Look.accent, lineWidth: 1.6 * unit).padding(11 * unit)
        default:
            RoundedRectangle(cornerRadius: 20 * unit).strokeBorder(Look.accent, lineWidth: 5 * unit)
            RoundedRectangle(cornerRadius: 12 * unit).inset(by: 9 * unit).strokeBorder(Look.accent, lineWidth: 1.6 * unit)
        }
    }

    /// Färgen har inte tagit överallt.
    private var worn: some View {
        Canvas { context, area in
            context.fill(Path(CGRect(origin: .zero, size: area)), with: .color(.black))
            context.blendMode = .destinationOut
            var number = UInt64(seed) &+ 11
            func next() -> Double {
                number = number &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(number >> 33) / Double(1 << 31)
            }
            for _ in 0..<230 {
                let wide: Double = 0.6 + pow(next(), 4) * 7
                let spot = CGRect(x: next() * area.width, y: next() * area.height, width: wide, height: wide * (0.5 + next()))
                context.fill(Path(ellipseIn: spot), with: .color(.black.opacity(0.35 + next() * 0.6)))
            }
        }
    }

    /// Solen över vattnet, i ett enda drag.
    private struct Emblem: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                let r: CGFloat = rect.height * 0.46
                path.addArc(center: CGPoint(x: rect.midX, y: rect.maxY - 5), radius: r + 5, startAngle: .degrees(186), endAngle: .degrees(354), clockwise: false)
                for step in 0...40 {
                    let part = Double(step) / 40
                    let point = CGPoint(x: rect.minX + rect.width * part, y: rect.maxY - 3 + sin(part * .pi * 3) * 3.5)
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
        }
    }

    /// Rektangel med avskurna hörn.
    private struct Cut: Shape {
        func path(in rect: CGRect) -> Path {
            let cut: CGFloat = rect.height * 0.2
            return Path { path in
                path.addLines([
                    CGPoint(x: rect.minX + cut, y: rect.minY), CGPoint(x: rect.maxX - cut, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY + cut),
                    CGPoint(x: rect.maxX, y: rect.maxY - cut), CGPoint(x: rect.maxX - cut, y: rect.maxY), CGPoint(x: rect.minX + cut, y: rect.maxY),
                    CGPoint(x: rect.minX, y: rect.maxY - cut), CGPoint(x: rect.minX, y: rect.minY + cut),
                ])
                path.closeSubpath()
            }
        }
    }
}

// MARK: Sidan

/// Framme. Stämpeln slår i sidan, och under den ligger det man behöver den första timmen. Allt fungerar utan nät.
struct ArrivalPage: View {
    let store: Store
    let arrived: Arrived
    /// Första gången faller stämpeln. Sedan sitter den där.
    let fresh: Bool
    @State private var landed = false
    @State private var open = false
    @State private var ring = false
    @State private var mouth = Mouth()
    @State private var speaking: String?
    @State private var older: [Arrived] = []
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.openURL) private var openURL

    private var land: Land? { Land.of(arrived.zone) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                stamp
                VStack(spacing: 34) {
                    clocks
                    taxi
                    if let code = QuickSum.currency(in: arrived.zone) { notes(code) }
                    if let land, !land.phrases.isEmpty { phrases(land) }
                    if let land { help(land) }
                    if !older.isEmpty { passport }
                }
                .opacity(open ? 1 : 0)
                .offset(y: open || calm ? 0 : 22)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(Look.page)
        .overlay(alignment: .topTrailing) {
            RoundButton(symbol: "xmark", label: "Stäng") { store.extra = nil }.padding(.trailing, 16).padding(.top, 6)
        }
        .task { await fall() }
        .onDisappear { mouth.stop() }
    }

    private func fall() async {
        older = Arrival.stamps.filter { $0.id != arrived.id }.reversed()
        guard fresh, !calm else {
            landed = true
            open = true
            return
        }
        try? await Task.sleep(for: .milliseconds(420))
        withAnimation(.spring(duration: 0.34, bounce: 0.22)) { landed = true }
        try? await Task.sleep(for: .milliseconds(170))
        Haptics.yes()
        withAnimation(.easeOut(duration: 0.7)) { ring = true }
        try? await Task.sleep(for: .milliseconds(420))
        withAnimation(.spring(duration: 0.6, bounce: 0.12)) { open = true }
    }

    private var stamp: some View {
        ZStack {
            // Slaget sprider sig i pappret.
            Ellipse()
                .stroke(Look.accent.opacity(ring ? 0 : 0.35), lineWidth: 2)
                .frame(width: 236, height: 190)
                .scaleEffect(ring ? 1.75 : 0.9)
                .opacity(landed && fresh && !calm ? 1 : 0)
            PassportStamp(arrived: arrived)
                .rotationEffect(.degrees(landed ? -7 : -19))
                .scaleEffect(landed ? 1 : 2.5)
                .opacity(landed ? 1 : 0)
                .blur(radius: landed ? 0 : 5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 264)
        .padding(.top, 26)
    }

    // MARK: Klockorna

    private var clocks: some View {
        TimelineView(.everyMinute) { time in
            let now = time.date.timeIntervalSince1970 * 1000
            let here = Flight.Port(kod: "", ort: arrived.city, zon: arrived.zone)
            let there = Flight.Port(kod: "", ort: "Hemma", zon: Arrival.home)
            VStack(spacing: 6) {
                HStack(alignment: .top, spacing: 0) {
                    clock(now, here, Look.ink)
                    clock(now, there, Look.muted)
                }
                if let apart = Self.apart(arrived.zone, at: time.date) {
                    Text(apart).font(Look.sans(15.5, relativeTo: .callout)).foregroundStyle(Look.muted)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func clock(_ now: Double, _ port: Flight.Port, _ color: Color) -> some View {
        VStack(spacing: 0) {
            Text(Flight.clock(now, port))
                .font(Look.serif(44, .medium, relativeTo: .largeTitle))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(port.ort).font(Look.sans(16, relativeTo: .callout)).foregroundStyle(color)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity)
    }

    static func apart(_ zone: String, at date: Date) -> String? {
        guard let there = TimeZone(identifier: zone), let home = TimeZone(identifier: Arrival.home) else { return nil }
        let minutes = (there.secondsFromGMT(for: date) - home.secondsFromGMT(for: date)) / 60
        return minutes == 0 ? nil : "Du är " + Flight.apart(minutes) + " hemma"
    }

    // MARK: Till hotellet

    private var taxi: some View {
        let ready = store.cards.contains { $0.id == HandCard.hotel }
        return Pill(title: ready ? "Visa hotellet för chauffören" : "Gör ett kort till taxin", kind: .go) {
            if ready { return store.show(.cards(first: HandCard.hotel, from: nil)) }
            store.extra = nil
            if store.draft.empty { store.draft.text = "Gör ett kort till taxichauffören. Jag ska till " }
            store.write()
        }
    }

    // MARK: Pengarna

    private struct Note: Identifiable {
        let amount: Double
        let color: Color
        var id: Double { amount }
    }

    /// Färgerna är sedlarnas egna, så att man känner igen dem i handen.
    private static let money: [String: [Note]] = [
        "VND": [Note(amount: 20_000, color: Color(red: 0.62, green: 0.74, blue: 0.87)), Note(amount: 100_000, color: Color(red: 0.67, green: 0.8, blue: 0.63)),
                Note(amount: 200_000, color: Color(red: 0.88, green: 0.68, blue: 0.6)), Note(amount: 500_000, color: Color(red: 0.55, green: 0.76, blue: 0.83))],
        "THB": [Note(amount: 20, color: Color(red: 0.67, green: 0.8, blue: 0.63)), Note(amount: 100, color: Color(red: 0.88, green: 0.62, blue: 0.6)),
                Note(amount: 500, color: Color(red: 0.76, green: 0.68, blue: 0.86)), Note(amount: 1000, color: Color(red: 0.84, green: 0.76, blue: 0.62))],
    ]

    @ViewBuilder private func notes(_ code: String) -> some View {
        if let list = Self.money[code], let rate = store.rates?.rates[code], rate > 0 {
            section("Sedlarna i kronor") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(list) { note($0, rate) }
                }
                if code == "VND" {
                    Text("Den på 20 000 och den på 500 000 är båda blå. Räkna nollorna innan du betalar.")
                        .font(Look.sans(15, relativeTo: .callout))
                        .foregroundStyle(Look.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func note(_ note: Note, _ rate: Double) -> some View {
        let ink = Color(red: 0.12, green: 0.13, blue: 0.13)
        return HStack(alignment: .firstTextBaseline) {
            Text(note.amount >= 10_000 ? Money.text(note.amount / 1000) + "k" : Money.text(note.amount)).font(.system(size: 21, weight: .semibold, design: .serif))
            Spacer(minLength: 6)
            Text(Money.text(note.amount / rate) + " kr").font(.system(size: 16, weight: .medium))
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 14)
        .frame(height: 62)
        .background(note.color, in: .rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 5.5).strokeBorder(ink.opacity(0.22), lineWidth: 1).padding(4) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Money.text(note.amount) + " är " + Money.text(note.amount / rate) + " kronor")
    }

    // MARK: Orden

    private func phrases(_ land: Land) -> some View {
        section("Säg så här") {
            VStack(spacing: 0) {
                ForEach(Array(land.phrases.enumerated()), id: \.element.own) { index, phrase in
                    if index > 0 { Rectangle().fill(Look.line).frame(height: 1).padding(.leading, 18) }
                    Button { say(phrase.own, land.tongue) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(phrase.own).font(Look.serif(19, .medium, relativeTo: .headline)).foregroundStyle(Look.ink)
                                Text(phrase.mean).font(Look.sans(14.5, relativeTo: .footnote)).foregroundStyle(Look.muted)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "speaker.wave.2")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(speaking == phrase.own ? Look.accentText : Look.faint)
                                .symbolEffect(.variableColor.iterative, isActive: speaking == phrase.own)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .contentShape(.rect)
                    }
                    .buttonStyle(Press(scale: 0.98))
                    .accessibilityLabel(phrase.mean + ": " + phrase.own)
                    .accessibilityHint("Läser upp")
                }
            }
            .background(Look.card, in: .rect(cornerRadius: 24))
        }
    }

    private func say(_ text: String, _ language: String) {
        Haptics.tap()
        mouth.stop()
        speaking = text
        mouth.say(text, language: language)
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            while mouth.busy, speaking == text { try? await Task.sleep(for: .milliseconds(120)) }
            if speaking == text { speaking = nil }
        }
    }

    // MARK: Om något händer

    private func help(_ land: Land) -> some View {
        section("Om något händer") {
            HStack(spacing: 10) {
                number("Polis", land.police)
                number("Ambulans", land.ambulance)
                number("Brand", land.fire)
            }
            VStack(spacing: 0) {
                line("UD-jouren, dygnet runt", Land.duty)
                if let embassy = land.embassy {
                    Rectangle().fill(Look.line).frame(height: 1).padding(.leading, 18)
                    line(embassy.name, embassy.number)
                }
            }
            .background(Look.card, in: .rect(cornerRadius: 24))
        }
    }

    private func number(_ name: String, _ digits: String) -> some View {
        Button { call(digits) } label: {
            VStack(spacing: 0) {
                Text(digits).font(Look.serif(24, .medium, relativeTo: .title2)).foregroundStyle(Look.ink)
                Text(name).font(Look.sans(14, relativeTo: .footnote)).foregroundStyle(Look.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 70)
            .background(Look.card, in: .rect(cornerRadius: 22))
        }
        .buttonStyle(Press())
        .accessibilityLabel("Ring " + name.lowercased() + ", " + digits)
    }

    private func line(_ name: String, _ digits: String) -> some View {
        Button { call(digits) } label: {
            HStack {
                Text(name).foregroundStyle(Look.ink)
                Spacer(minLength: 8)
                Text(digits).monospacedDigit().foregroundStyle(Look.accentText)
            }
            .font(Look.sans(16, relativeTo: .callout))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.98))
        .accessibilityLabel("Ring " + name + ", " + digits)
    }

    /// iOS frågar alltid innan det ringer.
    private func call(_ digits: String) {
        Haptics.tap()
        if let url = URL(string: "tel:" + digits.filter { !$0.isWhitespace }) { openURL(url) }
    }

    // MARK: Passet

    private var passport: some View {
        section("Förut") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                ForEach(Array(older.prefix(8).enumerated()), id: \.element.id) { index, one in
                    PassportStamp(arrived: one, size: 140).rotationEffect(.degrees(index % 2 == 0 ? 5 : -6))
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Look.serif(22, .medium, relativeTo: .title3)).foregroundStyle(Look.ink).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
