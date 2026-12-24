import SwiftUI

/// Bågen mellan två städer. Figuren flyger, och strecket genom den är spåret den lämnar efter sig.
struct FlightArc: View, Animatable {
    let flight: Flight
    /// 0 medan den står kvar där den lyfte, 1 när den är där planet är.
    var travel: Double
    /// Så mycket av vägen som är ritad.
    var drawn: Double
    var size: CGFloat = 80
    @State private var motion = FigureMotion()
    @Environment(\.accessibilityReduceMotion) private var calm

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(travel, drawn) }
        set {
            travel = newValue.first
            drawn = newValue.second
        }
    }

    static let height: CGFloat = 168

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: calm)) { time in
            let now = time.date
            Canvas { context, area in paint(&context, area, now) }
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }

    // MARK: Vägen

    /// `part` går från 0 där man lyfter till 1 där man landar.
    static func point(_ part: Double, _ width: Double) -> CGPoint {
        let edge = 40.0, floor = 128.0, top = 84.0
        return CGPoint(x: edge + part * (width - 2 * edge), y: floor - sin(part * Double.pi) * top)
    }

    /// Lutningen i en punkt, i radianer.
    static func slope(_ part: Double, _ width: Double) -> Double {
        let a = point(max(0, part - 0.004), width), b = point(min(1, part + 0.004), width)
        return atan2(b.y - a.y, b.x - a.x)
    }

    private func paint(_ context: inout GraphicsContext, _ area: CGSize, _ now: Date) {
        let width = Double(area.width)
        let place: Double = flight.progress(at: now.timeIntervalSince1970 * 1000) * travel
        let flying = place > 0.001 && place < 0.999
        motion.advance(to: now.timeIntervalSinceReferenceDate, mode: flying ? .think : .idle, level: 0.2, calm: calm)
        ahead(context, width, place)
        night(context, width)
        for end in [0.0, 1.0] where drawn >= end {
            let spot = Self.point(end, width)
            context.fill(Path(ellipseIn: CGRect(x: spot.x - 3, y: spot.y - 3, width: 6, height: 6)), with: .color(Look.muted))
        }
        // Figuren tippar mjukt upp när den lyfter och rätar ut sig när den landar.
        let r = Double(size) / 2
        let lift: Double = min(1, min(place, 1 - place) / 0.05)
        let lean: Double = Self.slope(place, width) * max(0, lift)
        let spot = Self.point(place, width)
        // Strecket ligger lite under mitten av skivan. Det är det som ska följa bågen.
        let low: Double = r * 0.17 * motion.energy
        let center = CGPoint(x: spot.x + sin(lean) * low, y: spot.y - cos(lean) * low)
        trail(context, width, place, center, lean, r)
        var figure = context
        figure.translateBy(x: center.x, y: center.y)
        figure.rotate(by: .radians(lean))
        figure.translateBy(x: -r, y: -r)
        FigurePainter.paint(in: &figure, size: size, motion: motion)
    }

    /// Prickarna fram till målet.
    private func ahead(_ context: GraphicsContext, _ width: Double, _ place: Double) {
        guard drawn > place else { return }
        var path = Path()
        for i in 0...70 {
            let spot = Self.point(place + (drawn - place) * Double(i) / 70, width)
            if i == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
        }
        context.stroke(path, with: .color(Look.faint), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [0.1, 7]))
    }

    /// Spåret: bågen fram till strax bakom figuren, och sedan mjukt in i dess eget streck.
    private func trail(_ context: GraphicsContext, _ width: Double, _ place: Double, _ center: CGPoint, _ lean: Double, _ r: Double) {
        guard place > 0.004 else { return }
        let tail = FigurePainter.end(r: r, s: motion)
        let end = CGPoint(x: center.x + cos(lean) * Double(tail.x) - sin(lean) * Double(tail.y),
                          y: center.y + sin(lean) * Double(tail.x) + cos(lean) * Double(tail.y))
        let start = Self.point(0, width)
        guard end.x > start.x + 3 else { return }
        let inner = width - 80
        let reach: Double = min(64, (end.x - start.x) * 0.6)
        let from: Double = max(0, (end.x - reach - 40) / inner)
        var spots: [CGPoint] = []
        let steps = 60
        for i in 0...steps { spots.append(Self.point(from * Double(i) / Double(steps), width)) }
        let a = Self.point(from, width), turnA = Self.slope(from, width)
        let pull: Double = hypot(end.x - a.x, end.y - a.y) * 0.4
        let one = CGPoint(x: a.x + cos(turnA) * pull, y: a.y + sin(turnA) * pull)
        let two = CGPoint(x: end.x - cos(lean) * pull, y: end.y - sin(lean) * pull)
        for i in 1...24 {
            let t = Double(i) / 24, u = 1 - t
            let x: Double = u * u * u * a.x + 3 * u * u * t * one.x + 3 * u * t * t * two.x + t * t * t * end.x
            let y: Double = u * u * u * a.y + 3 * u * u * t * one.y + 3 * u * t * t * two.y + t * t * t * end.y
            spots.append(CGPoint(x: x, y: y))
        }
        let thick: Double = r * 0.08 * 0.76
        for i in 1..<spots.count {
            let part = Double(i) / Double(spots.count - 1)
            // Tunt där det började, som en penna som just har satts ner.
            let press: Double = 0.42 + 0.58 * min(1, part * 1.6) + 0.1 * sin(part * 21)
            var piece = Path()
            piece.move(to: spots[i - 1])
            piece.addLine(to: spots[i])
            context.stroke(piece, with: .color(Look.ink), style: StrokeStyle(lineWidth: thick * press, lineCap: .round))
        }
    }

    /// Där det är natt i landet man landar i lyser några stjärnor över vägen.
    private func night(_ context: GraphicsContext, _ width: Double) {
        guard let night = flight.night else { return }
        let from = flight.progress(at: night.lowerBound), to = flight.progress(at: night.upperBound)
        let spots: [(Double, Double, Double)] = [(0.04, 25, 2.6), (0.2, 40, 3.8), (0.36, 22, 2.2), (0.68, 26, 3.2), (0.84, 41, 2.4), (0.97, 23, 3.4)]
        for (along, above, reach) in spots {
            let part: Double = from + (to - from) * along
            guard part < drawn else { continue }
            let lean = Self.slope(part, width), spot = Self.point(part, width)
            context.fill(Self.star(CGPoint(x: spot.x + sin(lean) * above, y: spot.y - cos(lean) * above), reach), with: .color(Look.faint))
        }
        let middle: Double = from + (to - from) * 0.52
        guard middle < drawn else { return }
        let lean = Self.slope(middle, width), spot = Self.point(middle, width)
        context.fill(Self.moon(CGPoint(x: spot.x + sin(lean) * 34, y: spot.y - cos(lean) * 34), 8), with: .color(Look.faint))
    }

    private static func star(_ center: CGPoint, _ reach: Double) -> Path {
        var path = Path()
        for i in 0..<8 {
            let angle = Double(i) / 8 * 2 * Double.pi
            let far: Double = i % 2 == 0 ? reach : reach * 0.34
            let point = CGPoint(x: center.x + cos(angle) * far, y: center.y + sin(angle) * far)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    private static func moon(_ center: CGPoint, _ r: Double) -> Path {
        var path = Path()
        path.addArc(center: center, radius: r, startAngle: .degrees(-60), endAngle: .degrees(120), clockwise: true)
        path.addQuadCurve(to: CGPoint(x: center.x + r * 0.5, y: center.y - r * 0.866), control: CGPoint(x: center.x - r * 0.78, y: center.y - r * 0.45))
        path.closeSubpath()
        return path
    }
}

/// En flygning, så som den är just nu. Allt räknas ut i telefonen, så sidan lever även i flygläge.
struct FlightPage: View {
    let store: Store
    @State var id: String
    @State private var travel = 0.0
    @State private var drawn = 0.0
    @State private var opening = false
    @State private var removing = false
    /// Om flyget nyss lades på låsskärmen, och om det gick.
    @State private var placed: Bool?
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let flight = store.flights.first(where: { $0.id == id }) { page(flight) } else { gone }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.page)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(Peeking(store: store, sheet: true))
    }

    private var gone: some View {
        VStack(spacing: 10) {
            Figure(mode: .sleep, size: 96)
            Text("Flyget är borttaget").font(Look.serif(24, .medium, relativeTo: .title2)).foregroundStyle(Look.ink)
        }
    }

    private func page(_ flight: Flight) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                TimelineView(.periodic(from: .now, by: 20)) { time in head(flight, time.date.timeIntervalSince1970 * 1000) }
                    .padding(.top, 14)
                    .padding(.horizontal, 24)
                FlightArc(flight: flight, travel: travel, drawn: drawn).padding(.top, 10)
                ends(flight).padding(.horizontal, 24)
                facts(flight).padding(.top, 22)
                TimelineView(.periodic(from: .now, by: 20)) { time in words(flight, time.date.timeIntervalSince1970 * 1000) }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                buttons(flight).padding(.horizontal, 24).padding(.top, 22)
                if store.flights.count > 1 { journey(flight).padding(.top, 30) }
            }
            .padding(.bottom, 34)
        }
        .scrollIndicators(.hidden)
        .navigationTitle(flight.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Mer", systemImage: "ellipsis") {
                    Button("Ta bort flyget", systemImage: "trash", role: .destructive) { removing = true }
                }
            }
        }
        .confirmationDialog("Ta bort \(flight.name)?", isPresented: $removing, titleVisibility: .visible) {
            Button("Ta bort", role: .destructive) {
                store.remove(flight: flight.id)
                dismiss()
            }
        }
        .task(id: flight.id) { await fly(flight) }
    }

    /// Vägen ritas, och sedan flyger figuren dit planet är.
    private func fly(_ flight: Flight) async {
        placed = nil
        guard !calm else {
            travel = 1
            drawn = 1
            return
        }
        travel = 0
        drawn = 0
        do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
        withAnimation(.easeInOut(duration: 0.85)) { drawn = 1 }
        let part = flight.progress(at: Clock.now)
        guard part > 0 else { return travel = 1 }
        do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
        let time: Double = 0.9 + 1.1 * part
        withAnimation(.timingCurve(0.45, 0.02, 0.2, 1, duration: time)) { travel = 1 }
        do { try await Task.sleep(for: .seconds(time * 0.94)) } catch { return }
        Haptics.landed()
    }

    private func head(_ flight: Flight, _ now: Double) -> some View {
        let stage = flight.stage(at: now)
        return Text(flight.headline(at: now))
            .font(Look.serif(32, .medium, relativeTo: .largeTitle))
            .foregroundStyle(Look.ink)
            .multilineTextAlignment(.center)
            .contentTransition(.numericText())
            .animation(Look.spring, value: flight.headline(at: now))
            .sensoryFeedback(.success, trigger: stage) { old, new in old == .air && new == .landed }
            .accessibilityAddTraits(.isHeader)
    }

    private func ends(_ flight: Flight) -> some View {
        HStack(alignment: .top) {
            end(flight.fran, flight.lyfter, .leading)
            Spacer(minLength: 12)
            end(flight.till, flight.landar, .trailing)
        }
    }

    private func end(_ port: Flight.Port, _ at: Double, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 1) {
            Text(port.kod).font(Look.serif(34, .medium, relativeTo: .title)).foregroundStyle(Look.ink)
            Text(port.ort).font(Look.sans(15.5, relativeTo: .subheadline)).foregroundStyle(Look.muted).lineLimit(1).minimumScaleFactor(0.8)
            Text(Flight.clock(at, port)).font(Look.sans(18, .medium, relativeTo: .title3)).monospacedDigit().foregroundStyle(Look.ink).padding(.top, 7)
            Text(Flight.shortDay(at, port)).font(Look.sans(14, relativeTo: .footnote)).foregroundStyle(Look.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private struct Fact: Identifiable {
        let name: String, value: String
        var id: String { name }
    }

    @ViewBuilder private func facts(_ flight: Flight) -> some View {
        let known: [Fact] = [Fact(name: "Terminal", value: flight.terminal), Fact(name: "Gate", value: flight.gate), Fact(name: "Plats", value: flight.plats),
                             Fact(name: "Restid", value: Flight.span(flight.landar - flight.lyfter))].filter { !$0.value.isEmpty }
        // Restiden är längst, så varje kolumn får den plats den behöver.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(known) { fact in
                    if fact.id != known.first?.id { Spacer(minLength: 14) }
                    cell(fact).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(known) { cell($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
        .background(Look.card, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 16)
    }

    private func cell(_ fact: Fact) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fact.name).font(Look.sans(13.5, relativeTo: .footnote)).foregroundStyle(Look.muted)
            Text(fact.value).font(Look.sans(18, .medium, relativeTo: .title3)).foregroundStyle(Look.ink).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func words(_ flight: Flight, _ now: Double) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(flight.advice(at: now), id: \.self) { line in Text(line) }
            if !flight.text.isEmpty { Text(flight.text) }
        }
        .font(Look.sans(16, relativeTo: .callout))
        .foregroundStyle(Look.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func buttons(_ flight: Flight) -> some View {
        let tickets = store.tickets(of: flight)
        HStack(spacing: 10) {
            if !tickets.isEmpty {
                Pill(title: opening ? "Öppnar" : "Visa biljetten", kind: .go) {
                    guard !opening else { return }
                    opening = true
                    Task {
                        await store.open(tickets: tickets)
                        opening = false
                    }
                }
            }
            if placed == true {
                Label("På låsskärmen", systemImage: "checkmark").font(Look.sans(16, .medium, relativeTo: .callout)).foregroundStyle(Look.accentText)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if FlightWatch.shared.canShow(flight) {
                Pill(title: "På låsskärmen") {
                    let fine = FlightWatch.shared.show(flight, among: store.flights)
                    withAnimation(Look.spring) { placed = fine }
                }
            }
        }
        if placed == false {
            Text("Slå på Realtidsaktiviteter för Duet i telefonens inställningar.")
                .font(Look.sans(14.5, relativeTo: .subheadline))
                .foregroundStyle(Look.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
        }
    }

    // MARK: Hela resan

    private func journey(_ flight: Flight) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Resan").font(Look.serif(21, .medium, relativeTo: .title3)).foregroundStyle(Look.ink).padding(.leading, 24).padding(.bottom, 6)
            ForEach(Array(store.flights.enumerated()), id: \.element.id) { index, one in
                Button {
                    guard one.id != id else { return }
                    Haptics.tap()
                    withAnimation(Look.glide) { id = one.id }
                } label: { leg(one, index, chosen: one.id == flight.id) }
                    .buttonStyle(Press(scale: 0.98))
                    .accessibilityAddTraits(one.id == flight.id ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func leg(_ one: Flight, _ index: Int, chosen: Bool) -> some View {
        let before = index > 0 ? store.flights[index - 1] : nil
        let change = before.flatMap { one.change(after: $0) }
        return HStack(alignment: .center, spacing: 14) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(index > 0 ? Look.edge : .clear).frame(width: 1.5)
                    Rectangle().fill(index < store.flights.count - 1 ? Look.edge : .clear).frame(width: 1.5)
                }
                Circle().fill(chosen ? Look.accent : Look.page).frame(width: 13, height: 13)
                Circle().strokeBorder(chosen ? Look.accent : Look.faint, lineWidth: 1.8).frame(width: 13, height: 13)
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(one.fran.ort) till \(one.till.ort)").font(Look.sans(16.5, .medium)).foregroundStyle(Look.ink).lineLimit(1).minimumScaleFactor(0.85)
                Text(Flight.shortDay(one.lyfter, one.fran) + " " + Flight.clock(one.lyfter, one.fran) + (change.map { ", efter " + $0 + " på flygplatsen" } ?? ""))
                    .font(Look.sans(14.5, relativeTo: .subheadline))
                    .foregroundStyle(Look.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.vertical, 10)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(minHeight: 58)
        .contentShape(.rect)
    }
}

// MARK: I samtalet

/// Flygningarna som lästes ur en biljett. Ett tryck öppnar sidan.
struct FlightRow: View {
    let store: Store
    let message: Message
    @State private var out: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    init(store: Store, message: Message) {
        self.store = store
        self.message = message
        _out = State(initialValue: !store.fresh.contains(message.row))
    }

    var body: some View {
        let flights = (message.data.flyg ?? []).compactMap { id in store.flights.first { $0.id == id } }
        if flights.isEmpty {
            Text("Flyget är borttaget.").font(Look.sans(15, relativeTo: .subheadline)).foregroundStyle(Look.faint).padding(.vertical, 6)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(flights.enumerated()), id: \.element.id) { index, flight in
                    if index > 0 { Rectangle().fill(Look.line).frame(height: 1).padding(.horizontal, 18) }
                    Button {
                        Haptics.tap()
                        store.sheet = .flight(flight.id)
                    } label: { row(flight, index) }
                        .buttonStyle(Press(scale: 0.98))
                        .accessibilityHint("Visar flyget")
                }
            }
            .cardSurface()
            .onAppear { out = true }
        }
    }

    private func row(_ flight: Flight, _ index: Int) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(flight.nr.isEmpty ? "Flyg" : flight.nr)
                Spacer()
                Text(Flight.shortDay(flight.lyfter, flight.fran))
            }
            .font(Look.sans(13.5, relativeTo: .footnote))
            .foregroundStyle(Look.muted)
            HStack(alignment: .center, spacing: 12) {
                end(flight.fran, flight.lyfter, .leading)
                SmallArc(drawn: out || calm ? 1 : 0)
                    .animation(.easeInOut(duration: 1.1).delay(0.25 + Double(index) * 0.3), value: out)
                    .frame(height: 34)
                end(flight.till, flight.landar, .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func end(_ port: Flight.Port, _ at: Double, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 0) {
            Text(port.kod).font(Look.serif(24, .medium, relativeTo: .title2)).foregroundStyle(Look.ink)
            Text(Flight.clock(at, port)).font(Look.sans(14.5, relativeTo: .subheadline)).monospacedDigit().foregroundStyle(Look.muted)
        }
        .fixedSize()
    }
}

/// Vägen i liten storlek. Solen flyger fram till målet medan strecket ritas.
private struct SmallArc: View, Animatable {
    var drawn: Double
    var animatableData: Double {
        get { drawn }
        set { drawn = newValue }
    }

    var body: some View {
        Canvas { context, area in
            let width = Double(area.width), floor = Double(area.height) - 7
            func point(_ part: Double) -> CGPoint { CGPoint(x: 7 + part * (width - 14), y: floor - sin(part * Double.pi) * (floor - 7)) }
            func path(_ from: Double, _ to: Double) -> Path {
                var path = Path()
                for i in 0...40 {
                    let spot = point(from + (to - from) * Double(i) / 40)
                    if i == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
                }
                return path
            }
            context.stroke(path(0, 1), with: .color(Look.edge), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.1, 5]))
            if drawn > 0.01 { context.stroke(path(0, drawn), with: .color(Look.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round)) }
            let sun = point(drawn)
            context.fill(Path(ellipseIn: CGRect(x: sun.x - 6, y: sun.y - 6, width: 12, height: 12)), with: .color(Look.accent))
        }
        .accessibilityHidden(true)
    }
}
