import CoreLocation
import SwiftUI

/// Solens upp- och nedgång, uträknad ur datum och plats. Stämmer på några minuter när.
enum Sun {
    enum Day: Equatable {
        /// Timmar från dygnets början. Långt norrut kan nedgången komma efter midnatt.
        case normal(up: Double, down: Double)
        case dark, light
    }

    static func day(_ date: Date, lat: Double, lon: Double, zone: TimeZone = .current) -> Day {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start: Date = calendar.startOfDay(for: date)
        let noon: Date = start.addingTimeInterval(43_200)
        func rad(_ degrees: Double) -> Double { degrees * Double.pi / 180 }
        let since: Double = noon.timeIntervalSince1970 / 86_400 + 2_440_587.5 - 2_451_545
        let days: Double = (since + lon / 360).rounded() - lon / 360
        let mean: Double = (357.5291 + 0.98560028 * days).truncatingRemainder(dividingBy: 360)
        let center: Double = 1.9148 * sin(rad(mean)) + 0.02 * sin(rad(2 * mean)) + 0.0003 * sin(rad(3 * mean))
        let long: Double = rad(mean + center + 180 + 102.9372)
        let transit: Double = 2_451_545 + days + 0.0053 * sin(rad(mean)) - 0.0069 * sin(2 * long)
        let sine: Double = sin(long) * sin(rad(23.4397))
        let cosine: Double = (1 - sine * sine).squareRoot()
        let angle: Double = (sin(rad(-0.833)) - sin(rad(lat)) * sine) / (cos(rad(lat)) * cosine)
        if angle > 1 { return .dark }
        if angle < -1 { return .light }
        let half: Double = acos(angle) / (2 * Double.pi)
        // Klockan ställs om vissa nätter, så timmarna räknas från middagens tidszon.
        let shift = Double(zone.secondsFromGMT(for: noon) - zone.secondsFromGMT(for: start))
        func hours(_ julian: Double) -> Double {
            ((julian - 2_440_587.5) * 86_400 - start.timeIntervalSince1970 + shift) / 3600
        }
        return .normal(up: hours(transit - half), down: hours(transit + half))
    }

    static func clock(_ hours: Double) -> String {
        let minutes = (Int((hours * 60).rounded()) + 1440) % 1440
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// Hur mycket längre eller kortare dagen är om en vecka.
    static func change(_ now: Day, _ later: Day) -> String? {
        guard case .normal(let up, let down) = now, case .normal(let nextUp, let nextDown) = later else { return nil }
        let minutes = Int((((nextDown - nextUp) - (down - up)) * 60).rounded())
        if minutes == 0 { return "Lika lång dag om en vecka" }
        return "\(abs(minutes)) min \(minutes > 0 ? "längre" : "kortare") om en vecka"
    }
}

/// Orten som solen räknas för. Sparas bara i den här telefonen.
struct Place: Equatable {
    static let key = "ort"
    static let stockholm = Place(name: "Stockholm", lat: 59.33, lon: 18.07)
    let name: String
    let lat: Double
    let lon: Double

    var raw: String { "\(lat)|\(lon)|\(name)" }

    init(name: String, lat: Double, lon: Double) {
        self.name = name
        self.lat = lat
        self.lon = lon
    }

    init?(_ raw: String) {
        let parts = raw.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, let lat = Double(parts[0]), let lon = Double(parts[1]),
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        self.init(name: parts[2], lat: lat, lon: lon)
    }

    static func find(_ name: String) async -> Place? {
        guard let hit = try? await CLGeocoder().geocodeAddressString(name).first, let spot = hit.location?.coordinate else { return nil }
        return Place(name: hit.locality ?? name, lat: spot.latitude, lon: spot.longitude)
    }
}

/// Morgonrapporten som en egen sida, direkt på bakgrunden i stället för i bubblor.
struct MorningPage: View {
    let store: Store
    let message: Message
    @State private var out: Bool
    @State private var visible = false
    @Environment(\.scenePhase) private var phase
    private static let seenKey = "morgonsidan"
    @MainActor private static var seenDemo: String?

    /// Vecklas ut först när man verkligen ser den, och figuren har hälsat klart.
    private var ready: Bool {
        visible && phase == .active && !store.greeting && !store.menuOpen && !store.talking && !store.interpreting && !store.looking && store.sheet == nil && store.watching == nil
    }

    init(store: Store, message: Message) {
        self.store = store
        self.message = message
        // Den vecklar ut sig första gången man ser den, sedan står den bara där.
        let old = !Calendar.current.isDateInToday(Clock.date(message.at))
        let seen = store.isDemo ? Self.seenDemo : UserDefaults.standard.string(forKey: Self.seenKey)
        _out = State(initialValue: old || seen == message.id)
    }

    var body: some View {
        let points: [MessageData.Point] = message.data.points ?? []
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.date(message.at))
                    .font(Look.sans(14, relativeTo: .footnote))
                    .foregroundStyle(Look.muted)
                Text((message.data.hello ?? "God morgon") + ".")
                    .font(Look.serif(31, .medium, relativeTo: .largeTitle))
                    .tracking(-0.4)
                    .foregroundStyle(Look.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            .modifier(Rise(out: out, step: 0))
            if let lead = message.data.lead {
                Text(DocText.tight(lead))
                    .font(Look.sans(17))
                    .foregroundStyle(Look.muted)
                    .padding(.top, 10)
                    .modifier(Rise(out: out, step: 1))
            }
            SunLine(store: store, at: message.at, out: out)
                .padding(.top, 14)
                .modifier(Rise(out: out, step: 1))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    row(point).modifier(Rise(out: out, step: index + 2))
                }
                if let night = message.data.night {
                    Text(DocText.tight(night))
                        .font(Look.sans(14.5, relativeTo: .subheadline))
                        .foregroundStyle(Look.muted)
                        .padding(.top, 13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { rule }
                        .modifier(Rise(out: out, step: points.count + 2))
                }
            }
            .padding(.top, 14)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 9)
        .padding(.bottom, 10)
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .onChange(of: ready, initial: true) {
            guard ready, !out else { return }
            out = true
            if store.isDemo { Self.seenDemo = message.id } else { UserDefaults.standard.set(message.id, forKey: Self.seenKey) }
        }
    }

    private var rule: some View { Rectangle().fill(Look.line).frame(height: 1) }

    @ViewBuilder private func row(_ point: MessageData.Point) -> some View {
        if let thread = point.threadId.flatMap({ store.threads[$0] }) {
            Button {
                Haptics.tap()
                store.go(thread.id)
            } label: { line(point, waits: thread.needs, opens: true) }
                .buttonStyle(Press(scale: 0.985))
                .accessibilityElement(children: .combine)
                .accessibilityValue(thread.needs ? thread.ask : "")
        } else {
            line(point, waits: false, opens: false).accessibilityElement(children: .combine)
        }
    }

    private func line(_ point: MessageData.Point, waits: Bool, opens: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if waits { Circle().fill(Look.amber).frame(width: 7, height: 7) }
                    Text(point.title)
                        .font(Look.serif(19, .medium, relativeTo: .headline))
                        .foregroundStyle(Look.ink)
                }
                Text(DocText.tight(point.text))
                    .font(Look.sans(16, relativeTo: .callout))
                    .foregroundStyle(Look.muted)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            if opens {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Look.faint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
        .overlay(alignment: .top) { rule }
    }

    private static func date(_ ms: Double) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "sv_SE")
        format.dateFormat = "EEEE d MMMM"
        let text = format.string(from: Clock.date(ms))
        return text.prefix(1).uppercased() + String(text.dropFirst())
    }
}

/// Raderna kommer en i taget, uppifrån och ner.
private struct Rise: ViewModifier {
    let out: Bool
    let step: Int
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        content
            .opacity(out ? 1 : 0)
            .offset(y: out || calm ? 0 : 12)
            .animation(calm ? nil : Look.glide.delay(Double(step) * 0.07), value: out)
    }
}

/// Dagens ljusa timmar som en båge, med solen där den är just nu.
private struct SunLine: View {
    let store: Store
    let at: Double
    let out: Bool
    @AppStorage(Place.key) private var saved = ""
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        if let place = Place(saved) ?? (store.isDemo ? .stockholm : nil) {
            let date: Date = Clock.date(at)
            let day: Sun.Day = Sun.day(date, lat: place.lat, lon: place.lon)
            switch day {
            case .normal(let up, let down):
                let week: Date = Calendar.current.date(byAdding: .day, value: 7, to: date) ?? date
                let later: Sun.Day = Sun.day(week, lat: place.lat, lon: place.lon)
                VStack(spacing: 5) {
                    TimelineView(.everyMinute) { time in
                        SunCurve(up: up, down: down, now: Self.hour(time.date, on: date), travel: out ? 1 : 0)
                            .frame(height: 58)
                            .animation(calm ? nil : .easeInOut(duration: 1.1).delay(0.15), value: out)
                    }
                    times(up: "Upp " + Sun.clock(up), down: "Ner " + Sun.clock(down), change: Sun.change(day, later))
                }
                .accessibilityElement(children: .combine)
            case .dark: note("Solen går inte upp i dag.")
            case .light: note("Solen går inte ner i dag.")
            }
        } else {
            Button { store.sheet = .settings } label: {
                Text("Välj ort så visar jag solens gång")
                    .font(Look.sans(14.5, relativeTo: .subheadline))
                    .foregroundStyle(Look.accentText)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    /// På en rad när det får plats, annars med skillnaden under.
    private func times(up: String, down: String, change: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(up)
                Spacer(minLength: 4)
                if let change { Text(change) }
                Spacer(minLength: 4)
                Text(down)
            }
            .lineLimit(1)
            VStack(spacing: 4) {
                HStack {
                    Text(up)
                    Spacer(minLength: 4)
                    Text(down)
                }
                if let change { Text(change) }
            }
        }
        .font(Look.sans(13.5, relativeTo: .footnote))
        .monospacedDigit()
        .foregroundStyle(Look.muted)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Look.sans(14.5, relativeTo: .subheadline)).foregroundStyle(Look.muted)
    }

    /// Saknas när sidan är från en annan dag.
    private static func hour(_ now: Date, on day: Date) -> Double? {
        guard Calendar.current.isDate(now, inSameDayAs: day) else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}

private struct SunCurve: View, Animatable {
    let up: Double
    let down: Double
    let now: Double?
    /// 0 när solen står längst till vänster, 1 när den är där den ska.
    var travel: Double
    var animatableData: Double {
        get { travel }
        set { travel = newValue }
    }

    private var from: Double { up - 3.5 }
    private var to: Double { down + 3.5 }

    var body: some View {
        Canvas { context, area in
            let ground: Double = 42
            let floor = Path { path in
                path.move(to: CGPoint(x: 0, y: ground))
                path.addLine(to: CGPoint(x: area.width, y: ground))
            }
            context.stroke(floor, with: .color(Look.faint.opacity(0.7)), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 5]))
            context.stroke(arc(from, to, area.width), with: .color(Look.line), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            context.stroke(arc(up, down, area.width), with: .color(Look.accent.opacity(0.42)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            guard let now else { return }
            let goal: Double = min(to, max(from, now))
            let sun: Double = from + (goal - from) * travel
            if sun > up {
                context.stroke(arc(up, min(sun, down), area.width), with: .color(Look.accent), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            }
            let spot: CGPoint = point(sun, area.width)
            context.fill(Path(ellipseIn: CGRect(x: spot.x - 8, y: spot.y - 8, width: 16, height: 16)), with: .color(Look.page))
            context.fill(Path(ellipseIn: CGRect(x: spot.x - 6, y: spot.y - 6, width: 12, height: 12)), with: .color(Look.accent))
        }
        .accessibilityHidden(true)
    }

    private func point(_ hour: Double, _ width: Double) -> CGPoint {
        let middle: Double = (up + down) / 2
        let half: Double = max(0.1, (down - up) / 2)
        let angle: Double = min(Double.pi, max(-Double.pi, (hour - middle) / half * Double.pi / 2))
        let lift: Double = cos(angle) * 33
        let x: Double = 8 + (hour - from) / (to - from) * (width - 16)
        // Under horisonten är bågen flackare.
        return CGPoint(x: x, y: 42 - (lift > 0 ? lift : lift * 0.34))
    }

    private func arc(_ a: Double, _ b: Double, _ width: Double) -> Path {
        var path = Path()
        for i in 0...60 {
            let spot = point(a + (b - a) * Double(i) / 60, width)
            if i == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
        }
        return path
    }
}
