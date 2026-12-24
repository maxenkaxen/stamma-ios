import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct HomeSpot: Codable, Equatable {
    var name: String
    var latitude: Double
    var longitude: Double
    var savedAt: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum HomeStore {
    private static let key = "hem-plats"

    static func load() -> HomeSpot? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(HomeSpot.self, from: data)
    }

    static func save(_ spot: HomeSpot?) {
        guard let spot else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        if let data = try? JSONEncoder().encode(spot) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

enum Way {
    private static let radian: Double = Double.pi / 180
    static let straight: Double = 12

    static func distance(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let a: Double = from.latitude * radian
        let b: Double = to.latitude * radian
        let north: Double = sin((b - a) / 2)
        let east: Double = sin((to.longitude - from.longitude) * radian / 2)
        let h: Double = north * north + cos(a) * cos(b) * east * east
        return 2 * 6_371_000 * asin(sqrt(min(1, max(0, h))))
    }

    static func bearing(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let a: Double = from.latitude * radian
        let b: Double = to.latitude * radian
        let delta: Double = (to.longitude - from.longitude) * radian
        let east: Double = sin(delta) * cos(b)
        let north: Double = cos(a) * sin(b) - sin(a) * cos(b) * cos(delta)
        let degrees: Double = atan2(east, north) / radian
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    static func turn(_ from: Double, to: Double) -> Double {
        let delta: Double = (to - from).truncatingRemainder(dividingBy: 360)
        if delta > 180 { return delta - 360 }
        if delta < -180 { return delta + 360 }
        return delta
    }

    static func minutes(_ meters: Double) -> Int {
        max(1, Int((meters * 1.3 / 80).rounded()))
    }

    static func text(_ meters: Double) -> String {
        let tens = Int((meters / 10).rounded())
        if tens < 100 { return "\(tens * 10) m" }
        let tenths = Int((meters / 100).rounded())
        if tenths < 100 { return "\(tenths / 10),\(tenths % 10) km" }
        return "\(Int((meters / 1000).rounded())) km"
    }

    static func words(_ turn: Double) -> String {
        let angle = abs(turn)
        if angle <= straight { return "Rakt fram" }
        if angle < 67.5 { return turn > 0 ? "Snett åt höger" : "Snett åt vänster" }
        if angle < 112.5 { return turn > 0 ? "Åt höger" : "Åt vänster" }
        if angle < 157.5 { return turn > 0 ? "Snett bakåt åt höger" : "Snett bakåt åt vänster" }
        return "Bakom dig"
    }
}

@MainActor @Observable
final class Compass: NSObject, CLLocationManagerDelegate {
    private(set) var home: HomeSpot?
    private(set) var here: CLLocation?
    private(set) var heading: Double?
    private(set) var steady = true
    private(set) var problem: String?

    private let demo: Bool
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var updating = false
    private static let denied = "Tillåt plats för Duet i Inställningar."
    private static let missing = "Jag ser inte var du är just nu."

    init(demo: Bool) {
        self.demo = demo
        super.init()
        if demo {
            home = HomeSpot(name: "Hotellet", latitude: 0.005756, longitude: 0, savedAt: Clock.now)
        } else {
            home = HomeStore.load()
        }
    }

    func save(_ spot: HomeSpot?) {
        home = spot
        if !demo { HomeStore.save(spot) }
    }

    func saveHere() {
        guard let here else { return }
        let point = here.coordinate
        save(HomeSpot(name: home?.name ?? "Hotellet", latitude: point.latitude,
                      longitude: point.longitude, savedAt: Clock.now))
    }

    func start() {
        guard manager == nil else { return }
        if demo {
            here = CLLocation(latitude: 0, longitude: 0)
            heading = 325
            return
        }
        let source = CLLocationManager()
        manager = source
        source.desiredAccuracy = kCLLocationAccuracyBest
        source.distanceFilter = 5
        source.headingFilter = 1
        source.delegate = self
        if source.authorizationStatus == .notDetermined {
            source.requestWhenInUseAuthorization()
        } else {
            authorized(source)
        }
    }

    func stop() {
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager?.stopUpdatingHeading()
        manager = nil
        updating = false
        here = nil
        heading = nil
        steady = true
        problem = nil
    }

    private func authorized(_ source: CLLocationManager) {
        guard source === manager else { return }
        switch source.authorizationStatus {
        case .notDetermined: return
        case .authorizedAlways, .authorizedWhenInUse:
            guard !updating else { return }
            updating = true
            problem = nil
            source.startUpdatingLocation()
            if CLLocationManager.headingAvailable() { source.startUpdatingHeading() }
        default:
            stop()
            problem = Self.denied
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in authorized(manager) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard self.manager === manager else { return }
            // Första svaret kan vara en gammal position från förra gången telefonen letade.
            guard let last = locations.last, last.horizontalAccuracy >= 0,
                  abs(last.timestamp.timeIntervalSinceNow) < 30 else {
                if here == nil { problem = Self.missing }
                return
            }
            here = last
            problem = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading value: CLHeading) {
        Task { @MainActor in
            guard self.manager === manager else { return }
            steady = (0...35).contains(value.headingAccuracy)
            let degrees: Double = value.trueHeading >= 0 ? value.trueHeading : value.magneticHeading
            heading = degrees >= 0 ? degrees : nil
        }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        true
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.manager === manager else { return }
            let code = (error as? CLError)?.code
            if code == .headingFailure {
                steady = false
            } else if code == .denied {
                stop()
                problem = Self.denied
            } else {
                here = nil
                problem = Self.missing
            }
        }
    }
}

/// Vågen ligger längs x-axeln. Formen går från ögla via vila till utsträckt nål.
struct NeedleMotion {
    var angle: Double = 90
    var form: Double = 0
    var lap: Double = 0
    var speed: Double = 0
    var last: Double? = nil

    func still(at target: Double, form goal: Double) -> Bool {
        angle == target && speed == 0 && form == goal && (goal >= 0 || lap == 1)
    }

    mutating func advance(to now: Double, target: Double, goal: Double) {
        let dt: Double = min(0.05, max(0, now - (last ?? now)))
        last = now
        let step: Double = dt * 2.4
        form += min(step, max(-step, goal - form))
        if form == -1 {
            lap = min(1, lap + dt / 1.3)
        } else if form >= 0 {
            lap = 0
        }

        // Korta steg håller fjädern likadan även när en bildruta dröjer.
        let steps = max(1, Int(ceil(dt * 120)))
        let h: Double = dt / Double(steps)
        for _ in 0..<steps {
            let pull: Double = Way.turn(angle, to: target) * 320
            speed += (pull - 21 * speed) * h
            angle += speed * h
        }
        if abs(Way.turn(angle, to: target)) < 0.04, abs(speed) < 0.4 {
            angle = target
            speed = 0
        }
        if still(at: target, form: goal) { last = nil }
    }
}

private struct HomeNeedle: View {
    let turn: Double?
    let arrived: Bool
    let steady: Bool
    let demo: Bool
    @State private var motion = NeedleMotion()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let target: Double = turn ?? 90
        let goal: Double = arrived ? -1 : (turn == nil ? 0 : 1)
        let still = motion.still(at: target, form: goal)
        let drift = turn != nil && (demo || !steady)
        let pose = calm ? NeedleMotion(angle: target, form: goal, lap: 1) : motion
        TimelineView(.animation(paused: calm || (still && !drift))) { time in
            let now: Double = time.date.timeIntervalSinceReferenceDate
            let sway: Double = drift && !calm ? sin(now * 1.5) * 3 : 0
            Canvas { context, area in
                draw(in: &context, area: area, pose: pose, sway: sway)
            }
            .onChange(of: time.date) {
                if !calm && !still { motion.advance(to: now, target: target, goal: goal) }
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, area: CGSize, pose: NeedleMotion, sway: Double) {
        let r: CGFloat = min(area.width, area.height) * 0.28
        let disc = Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        context.translateBy(x: area.width / 2, y: area.height / 2)
        context.fill(disc, with: .color(Look.accent))
        context.rotate(by: .degrees(pose.angle - 90 + sway))

        let out: Double = smooth(max(0, pose.form))
        let loop: Double = smooth(max(0, -pose.form))
        let lap: Double = 0.5 + smooth(pose.lap)
        let tip: CGFloat = r * (0.88 + 0.8 * CGFloat(out))
        let width: CGFloat = r * (0.24 - 0.17 * CGFloat(out))
        let stroke = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        let path = line(radius: Double(r), tip: Double(tip), out: out, loop: loop, lap: lap)
        context.stroke(path, with: .color(Look.ink), style: stroke)
        var inside = context
        inside.clip(to: disc)
        inside.stroke(path, with: .color(Look.shade), style: stroke)

        let spread: CGFloat = CGFloat(smooth((out - 0.55) / 0.45)) * r
        if spread > 0 {
            let head = arrow(tip: tip, spread: spread)
            let aligned = abs(turn ?? 180) <= Way.straight
            context.stroke(head, with: .color(aligned ? Look.accent : Look.ink), style: stroke)
        }
    }

    private func smooth(_ value: Double) -> Double {
        let t: Double = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    /// Samma punkter som i CurlLine får följa med ut i nålen.
    private func line(radius: Double, tip: Double, out: Double, loop: Double, lap: Double) -> Path {
        let r: Double = radius * (1 + 0.5 * loop)
        let box = CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
        if loop == 1 { return CurlLine(turn: lap).path(in: box) }
        if loop == 0 && out == 0 { return CurlLine(turn: nil).path(in: box) }

        let half: Double = r * 0.88
        let tail: Double = -half + out * radius * 0.23
        let straighten: Double = smooth(out / 0.55)
        var path = Path()
        for i in 0...90 {
            let t: Double = Double(i) / 90
            let u: Double = half * (2 * t - 1)
            let wave: Double = r * 0.13 * sin(u / r * 4)
            let x: Double
            let y: Double
            if loop > 0 {
                let point = Curl.point(u, r: r * 1.2, half: half, turn: lap)
                x = u + (Double(point.x) - u) * loop
                y = wave + (Double(point.y) - wave) * loop
            } else {
                x = tail + (tip - tail) * t
                let inside: Double = 1 - smooth(x / radius)
                let bend: Double = radius * 0.05 * sin(x / radius * 5) * inside
                y = wave + (bend - wave) * straighten
            }
            let point = CGPoint(x: x, y: y)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func arrow(tip: CGFloat, spread: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: tip - spread * 0.24, y: -spread * 0.15))
        path.addQuadCurve(to: CGPoint(x: tip, y: 0),
                          control: CGPoint(x: tip - spread * 0.1, y: -spread * 0.09))
        path.addQuadCurve(to: CGPoint(x: tip - spread * 0.23, y: spread * 0.16),
                          control: CGPoint(x: tip - spread * 0.12, y: spread * 0.1))
        return path
    }
}

struct HomewardView: View {
    let demo: Bool
    let onCard: (() -> Void)?
    let close: () -> Void

    @State private var compass: Compass
    @State private var visible = false
    @State private var idle: Bool?
    @State private var armed = true
    @State private var name = ""
    @State private var editing = false
    @State private var removing = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var calm

    init(demo: Bool, onCard: (() -> Void)? = nil, close: @escaping () -> Void) {
        self.demo = demo
        self.onCard = onCard
        self.close = close
        _compass = State(initialValue: Compass(demo: demo))
    }

    private var meters: Double? {
        guard let here = compass.here, let home = compass.home else { return nil }
        return Way.distance(from: here.coordinate, to: home.coordinate)
    }

    private var arrived: Bool {
        guard let meters else { return false }
        return meters < 40
    }

    private var turn: Double? {
        guard !arrived, let here = compass.here, let home = compass.home,
              let heading = compass.heading else { return nil }
        let bearing = Way.bearing(from: here.coordinate, to: home.coordinate)
        return Way.turn(heading, to: bearing)
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            middle
            actions
        }
        .foregroundStyle(Look.ink)
        .background(Look.page.ignoresSafeArea())
        .onAppear {
            visible = true
            watch(phase == .active)
        }
        .onDisappear {
            visible = false
            watch(false)
        }
        .onChange(of: phase) { if visible { watch(phase == .active) } }
        .onChange(of: turn, initial: true) { land() }
        .alert("Vad heter platsen?", isPresented: $editing) {
            TextField("Namn", text: $name)
            Button("Spara") { rename() }.disabled(trimmed.isEmpty)
            Button("Avbryt", role: .cancel) {}
        }
        .alert("Ta bort platsen?", isPresented: $removing) {
            Button("Ta bort", role: .destructive) { compass.save(nil) }
            Button("Avbryt", role: .cancel) {}
        }
    }

    private var bar: some View {
        HStack {
            RoundButton(symbol: "xmark", label: "Stäng", action: close)
            Spacer()
            if compass.home != nil {
                Menu {
                    Button("Spara platsen här igen") { compass.saveHere() }
                        .disabled(compass.here == nil)
                    Button("Ta bort", role: .destructive) { removing = true }
                } label: {
                    Circle()
                        .fill(Look.ink.opacity(0))
                        .frame(width: 46, height: 46)
                        .contentShape(.circle)
                }
                .background {
                    RoundButton(symbol: "ellipsis", label: "Fler val") {}
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .accessibilityLabel("Fler val")
            }
        }
        .padding(.horizontal, 15)
        .padding(.top, 10)
    }

    private var middle: some View {
        GeometryReader { area in
            let width: CGFloat = max(0, area.size.width - 48)
            let size: CGFloat = min(width, 300, max(210, area.size.height - 185))
            ScrollView {
                VStack(spacing: 8) {
                    HomeNeedle(turn: turn, arrived: arrived, steady: compass.steady, demo: demo)
                        .frame(width: size, height: size)
                    if let home = compass.home {
                        destination(home)
                    } else {
                        welcome
                    }
                    Text(hint ?? " ")
                        .font(Look.sans(14, relativeTo: .footnote))
                        .foregroundStyle(Look.faint)
                        .frame(minHeight: 40, alignment: .top)
                        .accessibilityHidden(hint == nil)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var hint: String? {
        if let problem = compass.problem { return problem }
        if compass.here == nil { return "Letar efter din plats…" }
        guard compass.home != nil, !arrived else { return nil }
        if !compass.steady { return "Rör telefonen i en åtta, så hittar den norr." }
        if compass.heading == nil { return "Väntar på kompassen…" }
        return nil
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Text("Var bor du?")
                .font(Look.serif(40, .medium, relativeTo: .largeTitle))
                .accessibilityAddTraits(.isHeader)
            Text("Tryck här när du står vid hotellet, så hittar jag dit igen. Även utan nät.")
                .font(Look.sans(17))
                .foregroundStyle(Look.muted)
                .frame(maxWidth: 310)
        }
    }

    private func destination(_ home: HomeSpot) -> some View {
        let title: String = arrived ? "Framme" : (meters.map(Way.text) ?? "Hitta hem")
        return VStack(spacing: 2) {
            Text(title)
                .font(Look.serif(54, .medium, relativeTo: .largeTitle))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .contentTransition(.numericText())
                .animation(calm ? nil : Look.glide, value: title)
                .accessibilityHidden(true)
            Button {
                name = home.name
                editing = true
            } label: {
                Text(subtitle(home))
                    .font(Look.sans(17))
                    .foregroundStyle(Look.muted)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken(home))
            .accessibilityValue(walkingTime)
            .accessibilityHint("Tryck två gånger för att byta namn.")
            if let turn {
                Text(Way.words(turn))
                    .font(Look.sans(18, .medium))
                    .accessibilityHidden(true)
            }
        }
    }

    private var walkingTime: String {
        guard let meters, !arrived else { return "" }
        let minutes = Way.minutes(meters)
        return minutes == 1 ? "1 minut" : "\(minutes) minuter"
    }

    private func subtitle(_ home: HomeSpot) -> String {
        if meters == nil { return home.name }
        if arrived { return "\(home.name) är precis här." }
        return "\(walkingTime) till \(home.name)"
    }

    private func spoken(_ home: HomeSpot) -> String {
        guard let meters else { return home.name }
        if arrived { return "Framme. \(home.name) är precis här." }
        let distance = Way.text(meters)
            .replacingOccurrences(of: " km", with: " kilometer")
            .replacingOccurrences(of: " m", with: " meter")
        var label = "\(home.name), \(distance)"
        if let turn { label += ", " + Way.words(turn).lowercased() }
        return label
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if let home = compass.home {
                Pill(title: "Gå dit", kind: .go) { walk(to: home) }
                if let onCard {
                    Pill(title: "Visa för en taxi", action: onCard)
                }
            } else {
                Pill(title: "Jag bor här", kind: .go) { compass.saveHere() }
                    .disabled(compass.here == nil)
                    .opacity(compass.here == nil ? 0.5 : 1)
            }
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func walk(to home: HomeSpot) {
        let location = CLLocation(latitude: home.latitude, longitude: home.longitude)
        let item = MKMapItem(location: location, address: nil)
        item.name = home.name
        _ = item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func rename() {
        guard !trimmed.isEmpty, var home = compass.home else { return }
        home.name = trimmed
        compass.save(home)
    }

    private func land() {
        guard let turn else { return }
        if abs(turn) > 25 { armed = true }
        if armed && abs(turn) <= Way.straight {
            armed = false
            Haptics.landed()
        }
    }

    private func watch(_ active: Bool) {
        if active, idle == nil {
            idle = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            compass.start()
        } else if !active, let idle {
            compass.stop()
            UIApplication.shared.isIdleTimerDisabled = idle
            self.idle = nil
        }
    }
}
