import CoreMotion
import Foundation
import Network
import Observation
import UIKit

/// Datorn och tv:n hemma, som servern känner till dem.
struct HomeState: Codable, Equatable {
    enum Place: String, Codable, CaseIterable { case dator, tv }
    struct Device: Codable, Equatable {
        var ip: String?
        var mac: String?
        var vaken = false
    }

    var dator = Device()
    var tv = Device()
    /// Vad datorn visas på. Tomt när den sover.
    var visar: Place?
    /// Programmet på datorn är inlagt.
    var finns = false

    func device(_ place: Place) -> Device { place == .dator ? dator : tv }
    /// En tv som datorn aldrig har sett på nätverket kan ändå ta emot bilden.
    func ready(_ place: Place) -> Bool { place == .dator ? dator.vaken : dator.vaken && (tv.vaken || tv.mac == nil) }
}

/// Det ön visar och gör. Frågar servern bara så länge ön är framme.
@MainActor @Observable
final class HomeLink {
    private static let key = "hem"

    private(set) var state = HomeState()
    /// Det som syns på datorns skärm. Finns bara i minnet.
    private(set) var picture: UIImage?
    private(set) var waking: Set<HomeState.Place> = []
    private(set) var news: RightNow.Card?
    private(set) var note: String?
    private(set) var lost = false
    /// Servern har svarat sedan ön öppnades.
    private(set) var known = false

    @ObservationIgnored private let backend: Backend
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    @ObservationIgnored private var moving = false
    private var real: Bool { !(backend is Demo) }

    init(_ backend: Backend) {
        self.backend = backend
        guard real, let data = UserDefaults.standard.data(forKey: Self.key), var old = try? JSONDecoder().decode(HomeState.self, from: data) else { return }
        // Adresserna gäller fortfarande, men om de är vakna vet vi inte än.
        old.dator.vaken = false
        old.tv.vaken = false
        old.visar = nil
        state = old
    }

    func start() {
        polling?.cancel()
        polling = Task { [weak self] in
            Task { [weak self] in
                let news = try? await self?.backend.rightNow()
                self?.news = news?.kort
            }
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .milliseconds(1200))
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    private func refresh() async {
        guard !moving else { return }
        do {
            let next = try await backend.home()
            lost = false
            known = true
            if !moving { take(next) }
        } catch {
            if !Task.isCancelled { lost = true }
        }
    }

    private func take(_ next: HomeState) {
        let look = next.dator.vaken && (picture == nil || !state.dator.vaken)
        if next != state {
            for place in HomeState.Place.allCases where waking.contains(place) && next.device(place).vaken {
                waking.remove(place)
                Haptics.yes()
            }
            state = next
            if real, let data = try? JSONEncoder().encode(next) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
        if !next.dator.vaken { picture = nil }
        if look { Task { await photograph() } }
    }

    private func photograph() async {
        guard let data = try? await backend.homePicture(), let image = await UIImage(data: data)?.byPreparingForDisplay() else { return }
        if state.dator.vaken { picture = image }
    }

    func wake(_ place: HomeState.Place) {
        guard !waking.contains(place) else { return }
        let device = state.device(place)
        guard device.mac != nil else {
            return say(place == .dator ? "Lägg in Duets program på datorn först." : "Slå på tv:n en gång, så lär jag mig den.")
        }
        waking.insert(place)
        Task {
            if real, let mac = device.mac, let ip = device.ip { WakeSignal.send(mac: mac, ip: ip) }
            // Är datorn vaken hjälper den till, och ser när tv:n svarar.
            if place == .tv, state.dator.vaken {
                var text = "Tv:n vaknade inte."
                do { take(try await backend.home(do: "tv-pa")) } catch { text = (error as? ServerError)?.errorDescription ?? text }
                stopWaking(place, text)
                return
            }
            for _ in 0..<45 where waking.contains(place) { try? await Task.sleep(for: .seconds(1)) }
            stopWaking(place, place == .dator ? "Inget svar från datorn. Är du på ditt wifi?" : "Skickat. Jag ser inte tv:n när datorn sover.")
        }
    }

    private func stopWaking(_ place: HomeState.Place, _ text: String) {
        guard waking.remove(place) != nil else { return }
        say(text)
    }

    /// Flyttar bilden. Svarar med om det gick.
    func move(to place: HomeState.Place) async -> Bool {
        moving = true
        defer { moving = false }
        do {
            state = try await backend.home(do: place == .tv ? "till-tv" : "till-dator")
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                await photograph()
            }
            return state.visar == place
        } catch {
            say((error as? ServerError)?.errorDescription ?? "Det gick inte att byta.")
            return false
        }
    }

    func say(_ text: String) {
        note = text
        noteTimer?.cancel()
        noteTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.note = nil
        }
    }
}

/// Wake-on-LAN: ett litet paket med mottagarens egen adress sexton gånger. Skickas direkt till den, eftersom iOS bara låter
/// särskilt godkända appar ropa till hela nätverket.
enum WakeSignal {
    static func packet(_ mac: String) -> Data? {
        let bytes = mac.split(separator: ":").compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard bytes.count == 6 else { return nil }
        var data = Data(repeating: 255, count: 6)
        for _ in 0..<16 { data.append(contentsOf: bytes) }
        return data
    }

    static func send(mac: String, ip: String) {
        guard let packet = packet(mac), IPv4Address(ip) != nil else { return }
        let link = NWConnection(host: NWEndpoint.Host(ip), port: 9, using: .udp)
        link.start(queue: .global(qos: .userInitiated))
        Task {
            for _ in 0..<10 {
                link.send(content: packet, completion: .idempotent)
                try? await Task.sleep(for: .milliseconds(500))
            }
            link.cancel()
        }
    }
}

/// Telefonens rörelse medan bubblan svävar: lutningen får den att glida, en knyck kastar iväg den.
@MainActor
final class Tilt {
    private let sensor = CMMotionManager()
    /// Mjukad lutning, -1 till 1.
    private(set) var x = 0.0
    private(set) var y = 0.0
    private var rest: Double?
    private var strong = 0

    func start(flick: @escaping @MainActor () -> Void) {
        guard sensor.isDeviceMotionAvailable, !sensor.isDeviceMotionActive else { return }
        strong = 0
        rest = nil
        let began = Date()
        sensor.deviceMotionUpdateInterval = 1.0 / 60.0
        sensor.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            let a = motion.userAcceleration
            let force = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            let gx = motion.gravity.x
            let gy = motion.gravity.y
            MainActor.assumeIsolated {
                // Själva greppet och trycket skakar också, så den första stunden räknas inte.
                self?.feel(force, gx, gy, ready: Date().timeIntervalSince(began) > 0.5, flick)
            }
        }
    }

    private func feel(_ force: Double, _ gx: Double, _ gy: Double, ready: Bool, _ flick: @MainActor () -> Void) {
        let level = rest ?? gy
        rest = level
        x += (gx - x) * 0.12
        y += (level - gy - y) * 0.12
        strong = Self.isStrong(force) ? strong + 1 : 0
        guard strong >= 2, ready else { return }
        stop()
        flick()
    }

    /// I g, utan tyngdkraften. Att gå eller vrida handen ligger under, en knyck långt över.
    nonisolated static func isStrong(_ force: Double) -> Bool { force > 1.15 }

    func stop() { sensor.stopDeviceMotionUpdates() }
}
