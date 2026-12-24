import SwiftUI

/// Det widgeten om resan behöver veta. Appen lägger det i den delade mappen, så den fungerar i luften och utan nät.
struct TripNow: Codable, Equatable {
    struct Cost: Codable, Equatable { let at: Double, sek: Double }
    struct Spot: Codable, Equatable { let city: String, zone: String, at: Double }

    static let file = "resan.json"
    static let home = "Europe/Stockholm"
    private static let hour = 3_600_000.0

    var flights: [Flight] = []
    var costs: [Cost] = []
    /// Dit man kom sist, från stämpeln i passet.
    var spot: Spot?

    enum Phase: Equatable {
        case none, before(Flight), air(Flight)
        case there(Spot, next: Flight?)
    }

    func phase(at now: Double) -> Phase {
        let trip = flights.sorted { $0.lyfter < $1.lyfter }
        if let flight = trip.first(where: { $0.stage(at: now) == .air }) { return .air(flight) }
        let next = trip.first { $0.lyfter > now }
        if let next, next.lyfter - now < 24 * Self.hour { return .before(next) }
        let last = trip.last { $0.landar <= now }
        if let spot, spot.at > (last?.landar ?? 0) - 2 * Self.hour, now - spot.at < 90 * 24 * Self.hour { return .there(spot, next: next) }
        if let last, last.till.zon != Self.home, now - last.landar < 60 * 24 * Self.hour {
            return .there(Spot(city: last.till.ort, zone: last.till.zon, at: last.landar), next: next)
        }
        return next.map { .before($0) } ?? .none
    }

    func spent(on date: Date, calendar: Calendar = .current) -> Double {
        costs.filter { calendar.isDate(Date(timeIntervalSince1970: $0.at / 1000), inSameDayAs: date) }.reduce(0) { $0 + $1.sek }
    }

    /// När bilden behöver ritas om. Klockor och nedräkningar går av sig själva.
    func moments(from now: Date) -> [Date] {
        let calendar = Calendar.current, end = now.addingTimeInterval(36 * 3600)
        var dates = [now]
        for flight in flights {
            dates += [flight.takeoff.addingTimeInterval(-24 * 3600), flight.takeoff]
            var at = flight.takeoff
            while at < flight.landing {
                at += 600
                dates.append(min(at, flight.landing))
            }
        }
        for day in 1...2 { if let midnight = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now)) { dates.append(midnight) } }
        return Array(Set(dates.filter { $0 >= now && $0 <= end }).sorted().prefix(150))
    }

    static let demo: TripNow = {
        let now = Date().timeIntervalSince1970 * 1000
        return TripNow(costs: [Cost(at: now, sek: 182), Cost(at: now, sek: 34), Cost(at: now, sek: 18)], spot: Spot(city: "Hanoi", zone: "Asia/Ho_Chi_Minh", at: now - hour))
    }()
}

/// Resan i en widget: nedräkningen före, vägen i luften, och på plats klockan hemma och dagens summa.
struct TripFace: View {
    let trip: TripNow
    let date: Date
    var wide = false

    private var now: Double { date.timeIntervalSince1970 * 1000 }

    var body: some View {
        Group {
            switch trip.phase(at: now) {
            case .none: empty
            case .before(let flight): journey(flight, 0)
            case .air(let flight): journey(flight, flight.progress(at: now))
            case .there(let spot, _): if wide { broad(spot) } else { narrow(spot) }
            }
        }
        .foregroundStyle(Look.ink)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .environment(\.locale, Locale(identifier: "sv_SE"))
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 0) {
            Mark(size: 52).padding(.leading, -8).padding(.top, -6)
            Spacer(minLength: 4)
            Text("Ingen resa på gång").font(Look.serif(17, .semibold))
            Text("Skicka biljetten till Duet").font(Look.sans(13)).foregroundStyle(Look.muted).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Flyget

    private func journey(_ flight: Flight, _ part: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TripArc(part: part, figure: wide ? 40 : 34)
            Spacer(minLength: 4)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(part > 0 ? "Landar" : "Lyfter").font(Look.sans(13)).foregroundStyle(Look.muted)
                    left(part > 0 ? flight.landing : flight.takeoff, part > 0 ? flight.landar : flight.lyfter, part > 0 ? flight.till : flight.fran)
                        .font(Look.serif(wide ? 24 : 21, .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                if wide {
                    Spacer(minLength: 10)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(flight.fran.ort + " till " + flight.till.ort).font(Look.sans(14, .medium))
                        Text(facts(flight)).font(Look.sans(13)).foregroundStyle(Look.muted)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
            if !wide {
                Text(flight.fran.kod + " " + Flight.clock(flight.lyfter, flight.fran) + "  " + flight.till.kod + " " + Flight.clock(flight.landar, flight.till))
                    .font(Look.sans(12.5)).monospacedDigit().foregroundStyle(Look.muted).lineLimit(1).minimumScaleFactor(0.8).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .privacySensitive()
    }

    /// Räknar ner av sig själv det sista dygnet. Innan dess räcker dagen.
    private func left(_ moment: Date, _ at: Double, _ port: Flight.Port) -> Text {
        moment.timeIntervalSince(date) < 24 * 3600 ? Text("om \(moment, style: .relative)") : Text(Flight.shortDay(at, port))
    }

    private func facts(_ flight: Flight) -> String {
        let door = [flight.terminal.isEmpty ? "" : "Terminal " + flight.terminal, flight.gate.isEmpty ? "" : "gate " + flight.gate].filter { !$0.isEmpty }
        return Flight.clock(flight.lyfter, flight.fran) + " till " + Flight.clock(flight.landar, flight.till) + (door.isEmpty ? "" : ", " + door.joined(separator: ", ").lowercased())
    }

    // MARK: På plats

    private func narrow(_ spot: TripNow.Spot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(spot.city).font(Look.serif(20, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Mark(size: 34).padding(.top, -6).padding(.trailing, -5)
            }
            Text("Hemma \(Text(date, style: .time))").environment(\.timeZone, Self.home)
                .font(Look.sans(14)).monospacedDigit().foregroundStyle(Look.muted).lineLimit(1)
            Spacer(minLength: 4)
            sum
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .privacySensitive()
    }

    private static let home = TimeZone(identifier: TripNow.home) ?? .current

    private var sum: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(trip.spent(on: date).formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "sv_SE"))) + " kr")
                .font(Look.serif(wide ? 30 : 27, .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("i dag").font(Look.sans(13)).foregroundStyle(Look.muted)
        }
    }

    private func broad(_ spot: TripNow.Spot) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Mark(size: 34).padding(.leading, -6)
                    Text(spot.city).font(Look.serif(20, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.top, -5)
                Text("Hemma \(Text(date, style: .time))").environment(\.timeZone, Self.home)
                    .font(Look.sans(14)).monospacedDigit().foregroundStyle(Look.muted).lineLimit(1)
                Spacer(minLength: 4)
                Link(destination: Self.link("kassan")) { sum }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            VStack(spacing: 7) {
                row("Räck över", "rectangle.portrait.on.rectangle.portrait", "kort")
                row("Tolken", "character.bubble", "tolken")
                row("Hitta hem", "house", "hem")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .privacySensitive()
    }

    private static func link(_ page: String) -> URL { URL(string: "stamma://" + page) ?? URL(fileURLWithPath: "/") }

    private func row(_ title: String, _ symbol: String, _ page: String) -> some View {
        Link(destination: Self.link(page)) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Look.accentText).frame(width: 18)
                Text(title).font(Look.sans(14, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .frame(maxHeight: .infinity)
            .background(Look.ink.opacity(0.055), in: .rect(cornerRadius: 13))
        }
    }
}

/// Bågen från flygsidan, stilla. Heldragen dit planet har kommit.
struct TripArc: View {
    let part: Double
    var figure: CGFloat = 34

    var body: some View {
        GeometryReader { area in
            let size = area.size
            ZStack {
                ArcLine(inset: figure / 2).stroke(Look.muted, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.1, 5]))
                ArcLine(inset: figure / 2).trim(from: 0, to: part).stroke(Look.ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                Mark(size: figure).position(ArcLine.point(part, size, figure / 2))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

private struct ArcLine: Shape {
    let inset: CGFloat

    static func point(_ part: Double, _ size: CGSize, _ inset: CGFloat) -> CGPoint {
        let width = Double(size.width - inset * 2), height = Double(size.height - inset * 1.7)
        return CGPoint(x: Double(inset) + part * width, y: Double(size.height) - Double(inset) * 0.7 - sin(part * Double.pi) * max(0, height))
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            for step in 0...48 {
                let point = Self.point(Double(step) / 48, rect.size, inset)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }
}
