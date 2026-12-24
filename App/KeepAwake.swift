import AVFoundation
import Network
import os
import SwiftUI
import UIKit

/// Håller appen igång i bakgrunden med ett ljud som bara är tystnad, så att nyheter från servern kommer direkt.
/// Behövs eftersom riktig push kräver ett betalt utvecklarkonto. Mikrofonen används aldrig här.
@MainActor @Observable
final class KeepAwake {
    static let shared = KeepAwake()
    /// Servern går att nå, så det som väntar i utkorgen kan skickas.
    @ObservationIgnored var onContact: (() -> Void)?
    /// Nätet kom tillbaka eller bytte väg.
    @ObservationIgnored var onNetwork: (() -> Void)?
    private static let key = "vaken"

    /// Med Bark behövs det bara för klockan, så då är det av tills man själv slår på det.
    private(set) var on = UserDefaults.standard.object(forKey: KeepAwake.key) as? Bool ?? !LocalAlerts.viaBark
    /// När servern senast svarade medan appen låg i bakgrunden.
    private(set) var contact: Date?

    @ObservationIgnored private let sound = SilentSound()
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// De som använder ljudet på riktigt just nu. Svaga, så att en som försvinner inte blockerar för alltid.
    @ObservationIgnored private let borrowers = NSHashTable<AnyObject>.weakObjects()
    /// De som behöver tystnaden även när valet är av, till exempel ett tal från klockan.
    @ObservationIgnored private let holders = NSHashTable<AnyObject>.weakObjects()
    @ObservationIgnored private var interrupted: Errand?
    /// Ett samtal, ett alarm eller Siri har ljudet just nu.
    @ObservationIgnored private var silenced = false
    @ObservationIgnored private var lostLogin = false
    @ObservationIgnored private var handing = false
    @ObservationIgnored private let paths = NWPathMonitor()
    @ObservationIgnored private var way: String?
    @ObservationIgnored private var everConnected = false
    var canFetchAhead: Bool {
        let path = paths.currentPath
        // Trådarna är bara text, så mobilnätet duger. Lågdataläge respekteras.
        return path.status == .satisfied && !path.isConstrained
    }

    /// Filer är större, så de hämtas bara i förväg på wifi.
    var canFetchFiles: Bool { canFetchAhead && !paths.currentPath.isExpensive }

    /// Linjen till servern lever. Då behöver klockan inte väcka telefonen.
    var alive: Bool {
        guard listening != nil, !silenced, let contact else { return false }
        return Date().timeIntervalSince(contact) < 130
    }

    private init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) else { return }
            MainActor.assumeIsolated { KeepAwake.shared.interruption(began: type == .began) }
        }
        _ = center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                KeepAwake.shared.sound.forget()
                KeepAwake.shared.settle()
            }
        }
        paths.pathUpdateHandler = { path in
            let way = path.availableInterfaces.first { path.usesInterfaceType($0.type) && ($0.type == .wifi || $0.type == .cellular) }?.name
            let works = path.status == .satisfied
            Task { @MainActor in KeepAwake.shared.moved(to: works ? way : nil) }
        }
        paths.start(queue: .main)
    }

    /// Telefonen bytte mellan wifi och mobilnät. Den gamla linjen är död, även om ingen har sagt det än.
    private func moved(to way: String?) {
        guard let way else { return self.way = nil }
        guard way != self.way else { return }
        let first = !everConnected
        everConnected = true
        self.way = way
        if !first { onNetwork?() }
        guard !first, listening != nil else { return }
        listening?.cancel()
        listen()
    }

    func set(_ on: Bool) {
        guard on != self.on else { return }
        self.on = on
        UserDefaults.standard.set(on, forKey: Self.key)
        if on {
            LocalAlerts.prepare()
            settle()
        } else { rest() }
    }

    func barkChanged() {
        guard UserDefaults.standard.object(forKey: Self.key) == nil else { return }
        on = !LocalAlerts.viaBark
        if on { settle() } else { rest() }
    }

    /// Appen syns. Ljudet startas redan här, för iOS är strängare när appen ligger i bakgrunden.
    func front() {
        listening?.cancel()
        listening = nil
        silenced = false
        lostLogin = false
        if on, Keychain.load() != nil { LocalAlerts.prepare() }
        settle()
    }

    /// Man lämnar appen. Det som redan har synts i den ska inte komma som notis.
    func leave(_ threads: [String: ChatThread], _ messages: [String: [Message]]) {
        NewsLog.shared.saw(Array(threads.values), messages)
        nudge()
    }

    /// Klockan eller iOS har väckt appen. Startar det som eventuellt har stannat.
    func nudge() {
        guard on, UIApplication.shared.applicationState != .active else { return }
        // iOS säger inte alltid till när ett samtal är slut.
        silenced = false
        settle()
        if listening == nil { listen() }
    }

    /// Stannar helt, till exempel när telefonen kopplas från servern.
    func rest() {
        listening?.cancel()
        listening = nil
        contact = nil
        settle()
    }

    // MARK: Ljudet

    /// Mikrofonen eller uppläsningen tar över ljudet.
    func borrow(_ owner: AnyObject) {
        borrowers.add(owner)
        sound.pause()
    }

    /// Bara tystnad, men den behövs oavsett vad som är valt.
    func hold(_ owner: AnyObject) {
        borrowers.remove(owner)
        holders.add(owner)
        settle()
    }

    func giveBack(_ owner: AnyObject) {
        guard borrowers.contains(owner) || holders.contains(owner) else { return }
        borrowers.remove(owner)
        holders.remove(owner)
        settle()
    }

    func taken(byOtherThan owner: AnyObject) -> Bool { borrowers.allObjects.contains { $0 !== owner } }

    /// Enda stället som bestämmer om tystnaden ska spela.
    private func settle() {
        guard borrowers.allObjects.isEmpty, !silenced else { return }
        // Så att iOS inte pausar appen medan ljudet byter ägare.
        if UIApplication.shared.applicationState != .active {
            let cover = Errand("ljud")
            Task {
                try? await Task.sleep(for: .seconds(3))
                cover.end()
            }
        }
        let demo = ProcessInfo.processInfo.arguments.contains("-demo")
        if !holders.allObjects.isEmpty || (on && !demo && !lostLogin && Keychain.load() != nil) { sound.play() } else { sound.stop() }
    }

    /// Samtal, alarm och Siri stoppar ljudet. Korta avbrott klarar appen på vanlig bakgrundstid.
    private func interruption(began: Bool) {
        silenced = began
        if began {
            // Stoppa även ett väntande omförsök på ljudkön.
            sound.pause()
            interrupted?.end()
            interrupted = Errand("avbrott")
            WatchLink.shared.hush()
        } else {
            settle()
            let held = interrupted
            interrupted = nil
            Task {
                // Ljudet kan behöva några försök direkt efter ett samtal.
                try? await Task.sleep(for: .seconds(6))
                held?.end()
            }
        }
    }

    // MARK: Linjen till servern

    private func listen() {
        guard !lostLogin, !ProcessInfo.processInfo.arguments.contains("-demo"), Keychain.load() != nil else { return }
        contact = nil
        listening = Task {
            var pause = 2.0
            while !Task.isCancelled, on, let server = Keychain.load() {
                do {
                    let news = try await server.awaitNotices(seen: WatchLink.shared.seenNews) {
                        guard !Task.isCancelled else { return }
                        self.contact = Date()
                        self.onContact?()
                    }
                    try Task.checkCancellation()
                    pause = 2
                    // Ett avbrott som aldrig fick något slut ska inte hålla ljudet tyst för alltid.
                    silenced = false
                    if let call = news.samtal { await Phone.shared.ring(call) }
                    // Klockan kan ta tid på sig. Under tiden ska ett samtal ändå komma fram.
                    if !handing, !news.notiser.isEmpty {
                        handing = true
                        Task {
                            await WatchLink.shared.deliver(news.notiser)
                            handing = false
                        }
                    }
                    // Skulle samma nyhet komma igen får det inte bli en snurra.
                    try await Task.sleep(for: .seconds(2))
                } catch is CancellationError {
                    return
                } catch ServerError.login {
                    // Kopplingen gäller inte längre. Appen säger till när den öppnas.
                    guard !Task.isCancelled else { return }
                    lostLogin = true
                    return rest()
                } catch {
                    guard !Task.isCancelled else { return }
                    contact = nil
                    do { try await Task.sleep(for: .seconds(pause)) } catch { return }
                    pause = min(60, pause * 2)
                }
                settle()
            }
            if !Task.isCancelled { listening = nil }
        }
    }
}

/// Minns vilka meddelanden som redan har visats. Efter id, för telefonens klocka går inte som serverns.
@MainActor
final class NewsLog {
    static let shared = NewsLog()
    enum Place: String, CaseIterable { case phone = "visat.telefon", watch = "visat.klocka" }

    private let box: UserDefaults
    private var shown: [Place: [String]] = [:]
    /// Serverns tid för det senaste som har synts i appen, per tråd.
    private var until: [String: Double]
    private var failures: [String: Int] = [:]

    init(box: UserDefaults = .standard) {
        self.box = box
        until = box.dictionary(forKey: "visat.till") as? [String: Double] ?? [:]
        for place in Place.allCases { shown[place] = box.stringArray(forKey: place.rawValue) ?? [] }
    }

    func has(_ id: String, _ place: Place) -> Bool { shown[place]?.contains(id) == true }

    func add(_ id: String, _ places: Place...) {
        for place in places where !has(id, place) {
            shown[place] = Array(((shown[place] ?? []) + [id]).suffix(300))
            box.set(shown[place], forKey: place.rawValue)
        }
    }

    /// Den kom inte fram. Efter tre försök får det vara.
    func failed(_ id: String, _ place: Place) {
        let key = place.rawValue + id
        failures[key, default: 0] += 1
        guard failures[key, default: 0] < 3 else { return }
        shown[place]?.removeAll { $0 == id }
        box.set(shown[place], forKey: place.rawValue)
    }

    /// Det som varken telefonen eller klockan ska få igen.
    func finished(withWatch: Bool) -> [String] {
        let phone = shown[.phone] ?? []
        return withWatch ? phone.filter { has($0, .watch) } : phone
    }

    /// Det som syns i appen när man lämnar den. I en tråd som arbetar gäller det bara fram till ens egen fråga.
    func saw(_ threads: [ChatThread], _ messages: [String: [Message]]) {
        for thread in threads {
            let at = !thread.busy || thread.needs ? thread.updatedAt : messages[thread.id]?.last { $0.mine && $0.id != $0.clientId }?.at ?? 0
            until[thread.id] = max(until[thread.id] ?? 0, at)
        }
        box.set(until, forKey: "visat.till")
    }

    func isOld(_ thread: String, _ at: Double) -> Bool { at <= until[thread] ?? 0 }

    func clear() {
        until = [:]
        failures = [:]
        box.removeObject(forKey: "visat.till")
        for place in Place.allCases {
            shown[place] = []
            box.removeObject(forKey: place.rawValue)
        }
    }
}

/// Ljudfilen med tystnad. Allt sker på samma kö som mikrofonen, så att de aldrig ändrar ljudet samtidigt.
final class SilentSound: @unchecked Sendable {
    private let wanted = OSAllocatedUnfairLock(initialState: false)
    /// Rörs bara på ljudkön.
    private var player: AVAudioPlayer?

    func play() {
        wanted.withLock { $0 = true }
        Ear.audioQueue.async { [self] in start(tries: 5) }
    }

    private func start(tries: Int) {
        guard wanted.withLock({ $0 }) else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            let options = session.categoryOptions
            if session.category != .playback || session.mode != .default || !options.contains(.mixWithOthers) || options.contains(.duckOthers) {
                // Musik som sänktes eller pausades får komma tillbaka.
                player?.pause()
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            }
            try session.setActive(true)
            let player = try self.player ?? AVAudioPlayer(data: Self.data)
            player.numberOfLoops = -1
            self.player = player
            if player.isPlaying || player.play() { return }
        } catch {}
        // Strax efter ett samtal eller mikrofonen säger iOS ibland nej första gången.
        if tries > 1 { Ear.audioQueue.asyncAfter(deadline: .now() + 1) { [self] in start(tries: tries - 1) } }
    }

    func pause() {
        wanted.withLock { $0 = false }
        Ear.audioQueue.async { [self] in
            if !wanted.withLock({ $0 }) { player?.pause() }
        }
    }

    func stop() {
        wanted.withLock { $0 = false }
        Ear.audioQueue.async { [self] in
            guard !wanted.withLock({ $0 }) else { return }
            player?.stop()
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// iOS har startat om sitt ljud. Den gamla spelaren går inte att använda igen.
    func forget() { Ear.audioQueue.async { [self] in player = nil } }

    /// Tio sekunder tystnad som WAV (8 kHz, 16 bit, mono).
    static let data: Data = {
        let size = 160_000
        func le32(_ value: Int) -> [UInt8] {
            var out: [UInt8] = []
            for shift in [0, 8, 16, 24] { out.append(UInt8((value >> shift) & 0xFF)) }
            return out
        }
        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(contentsOf: le32(36 + size))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        data.append(contentsOf: le32(16))
        data.append(contentsOf: [UInt8(1), 0, 1, 0])
        data.append(contentsOf: le32(8_000))
        data.append(contentsOf: le32(16_000))
        data.append(contentsOf: [UInt8(2), 0, 16, 0])
        data.append(contentsOf: Array("data".utf8))
        data.append(contentsOf: le32(size))
        data.append(Data(count: size))
        return data
    }()
}
