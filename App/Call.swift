import AVFoundation
import CallKit
import SwiftUI
import UIKit

// Duet i telefonen, åt båda hållen. iOS visar samtalet som vilket som helst, även på låsskärmen, och håller appen
// igång så länge det pågår. Allt här fungerar utan att appen har varit öppen: bara servern, mikrofonen och rösten.

// MARK: Det servern säger

struct CallInfo: Codable, Equatable {
    let id: String
    let trad: String
    var namn: String?
    var lage: String
    /// Det Duet ringer om. Tomt när man ringer själv.
    var text: String?
    /// Duet talar med rösten från servern.
    var rost: Bool?

    var rings: Bool { lage == "ringer" }
}

/// Nyheter till en telefon som sover: notiser, och ett samtal som väntar på svar.
struct News: Decodable {
    let notiser: [Notice]
    var samtal: CallInfo?
}

struct CallRow: Decodable {
    var d: String?
    var status: String?
    var lagg_pa: Bool?
    var fel: String?
    var klar: Bool?
}

extension Server {
    private struct CallReply: Decodable { let samtal: CallInfo }

    /// Den som ringer eller svarar ska inte vänta en minut på ett besked.
    private func quickly(_ path: String, _ body: [String: Any]) async throws -> CallInfo {
        var asking = request("POST", path, body)
        asking.timeoutInterval = 8
        let data: Data
        let response: URLResponse
        do { (data, response) = try await Server.line.data(for: asking) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        try Self.check(response, data)
        return try JSONDecoder().decode(CallReply.self, from: data).samtal
    }

    func startCall(_ thread: String) async throws -> CallInfo { try await quickly("/api/samtal", ["trad": thread]) }
    @discardableResult
    func call(_ id: String, _ action: String, nr: Int? = nil) async throws -> CallInfo {
        var body: [String: Any] = ["gor": action]
        if let nr { body["nr"] = nr }
        return try await quickly("/api/samtal/" + id, body)
    }
    /// Duet ringer om en liten stund.
    func callMe() async throws { try await load("POST", "/api/samtal/prov", [:]) }
}

/// Ett svar i samtalet, bit för bit medan det skrivs.
@MainActor
final class CallLine {
    private(set) var text = ""
    private(set) var status: String?
    private(set) var done = false
    private(set) var hangUp = false
    /// Samtalet är slut hos servern, eller så går den inte att nå.
    private(set) var lost = false

    init() {}
    init(saying text: String) {
        self.text = text
        done = true
    }

    func take(_ row: CallRow) {
        if let bit = row.d {
            text += bit
            status = nil
        }
        if let status = row.status { self.status = status }
        if row.lagg_pa == true { hangUp = true }
        if let problem = row.fel { text += (text.isEmpty ? "" : "\n") + problem }
        if row.klar == true { done = true }
    }

    /// Bryts linjen mitt i hämtas resten av samma svar, med hjälp av numret och hur många rader som har kommit.
    func read(_ server: Server, _ id: String, _ said: String?, cut: Bool, nr: Int) async {
        var body: [String: Any] = ["nr": nr]
        var rows = 0
        if let said { body["text"] = said }
        if cut { body["avbrot"] = true }
        for attempt in 1...4 {
            body["fran"] = rows
            do {
                let bytes = try await server.stream("POST", "/api/samtal/\(id)/sagt", body)
                for try await line in bytes.lines {
                    guard !Task.isCancelled else { return }
                    // Tomma rader håller bara linjen öppen.
                    guard line != "{}", let row = try? JSONDecoder().decode(CallRow.self, from: Data(line.utf8)) else { continue }
                    rows += 1
                    take(row)
                    if done { return }
                }
                throw ServerError.unreachable
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? ServerError {
                case .refused(let code, let problem)?:
                    if code == 410 { lost = true } else { text += problem }
                case .login?:
                    lost = true
                default:
                    if attempt < 4 {
                        try? await Task.sleep(for: .seconds(attempt == 1 ? 0.5 : 2))
                        guard !Task.isCancelled else { return }
                        continue
                    }
                    lost = true
                }
                done = true
                return
            }
        }
    }
}

// MARK: Telefonen

@MainActor @Observable
final class Phone: NSObject {
    static let shared = Phone()
    enum Stage { case none, ringing, connecting, talking, ended }

    private(set) var stage = Stage.none
    private(set) var info: CallInfo?
    private(set) var since: Date?
    private(set) var speaking = false
    private(set) var muted = false
    private(set) var loud = false
    /// Det Duet säger och det man själv säger just nu.
    private(set) var caption = ""
    private(set) var mine = ""
    private(set) var status: String?
    private(set) var note: String?
    /// Fyller skärmen. Annars är samtalet en knapp i toppen av chatten.
    var big = false
    /// Det som gick fel innan samtalet ens började. Visas i chatten.
    var trouble: String?

    var live: Bool { stage != .none && stage != .ringing }

    @ObservationIgnored private let audio: CallAudio
    @ObservationIgnored private let ear: CallEar
    @ObservationIgnored private let mouth: CallMouth
    @ObservationIgnored private var echo = Echo()
    /// Så många av orden hördes medan Duet själv pratade, och tills när de kan fortsätta komma.
    @ObservationIgnored private var overlap = 0
    @ObservationIgnored private var settles = 0.0
    /// Ord från en igenkänning som tog slut innan personen hade pratat klart.
    @ObservationIgnored private var kept: [String] = []
    /// Repliken i ordning, så att servern känner igen den efter ett linjebrott.
    @ObservationIgnored private var number = 0
    /// När personens sista ord kom, tills Duet svarar.
    @ObservationIgnored private var asked: Date?
    @ObservationIgnored private var uuid: UUID?
    @ObservationIgnored private var talk: Task<Void, Never>?
    @ObservationIgnored private var ringing: Task<Void, Never>?
    @ObservationIgnored private var pending: (@MainActor (Server) async throws -> CallInfo)?
    @ObservationIgnored private var audioOn = false
    /// Samtalet som har lånat ljudet från det som håller Duet vaken.
    @ObservationIgnored private var loan: UUID?
    @ObservationIgnored private var pretending = false
    /// Samtal som telefonen redan har visat. Samma samtal kan komma från flera håll.
    @ObservationIgnored private var handled: [String] = []
    @ObservationIgnored private var routes: NSObjectProtocol?
    @ObservationIgnored private let controller = CXCallController()
    @ObservationIgnored private lazy var provider: CXProvider = {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.iconTemplateImageData = Phone.icon
        let provider = CXProvider(configuration: config)
        provider.setDelegate(self, queue: nil)
        return provider
    }()

    var level: Double {
        if pretending { return 0.35 + 0.3 * abs(sin(Date().timeIntervalSinceReferenceDate * 3.1)) }
        return speaking ? mouth.level : stage == .talking ? max(0.06, audio.ear.value) : 0.12
    }

    override init() {
        let audio = CallAudio()
        self.audio = audio
        ear = CallEar(audio)
        mouth = CallMouth(audio)
        super.init()
        // Rösten på servern säger ”sju noll fem” där texten har 7.05, och mikrofonen kan höra båda.
        mouth.heardAs = { [weak self] in self?.echo.spoke($0) }
        audio.changed = { works in
            Task { @MainActor in Phone.shared.soundChanged(works) }
        }
    }

    // MARK: Ringa

    func dial(_ thread: String = ChatThread.mainID, demo: Bool = false) {
        if stage == .ringing { return answerHere() }
        guard !live else {
            big = true
            return
        }
        if demo { return pretend() }
        guard Keychain.load() != nil else { return }
        Task {
            guard await Ear.allowed() else {
                trouble = Ear.Problem.notAllowed.errorDescription
                return
            }
            guard stage == .none else { return }
            place { try await $0.startCall(thread) }
        }
    }

    /// Från Barks notis: samtalet ringer hos servern men inte här. En länk som inte stämmer startar aldrig mikrofonen.
    func pickUp(_ id: String, otherwise: @escaping @MainActor () -> Void) {
        if stage == .ringing, info?.id == id { return answerHere() }
        guard stage == .none, let server = Keychain.load() else { return }
        Task {
            guard let waiting = try? await server.call(id, "ringer"), waiting.rings else { return otherwise() }
            guard stage == .none else { return }
            handled.append(id)
            place(waiting) { try await $0.call(id, "svara") }
        }
    }

    private func place(_ waiting: CallInfo? = nil, _ connect: @escaping @MainActor (Server) async throws -> CallInfo) {
        fresh()
        info = waiting
        let id = UUID()
        uuid = id
        pending = connect
        stage = .connecting
        big = true
        _ = provider
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: "Duet"))
        controller.request(CXTransaction(action: action)) { error in
            guard error != nil else { return }
            Task { @MainActor in
                guard self.uuid == id else { return }
                self.note = "Det gick inte att ringa. Avsluta andra samtal och försök igen."
                self.over(nil)
            }
        }
    }

    // MARK: Det ringer

    /// Händelsen från servern när appen är öppen.
    func heard(_ news: CallInfo?) {
        if let news, news.rings {
            Task { await ring(news) }
            return
        }
        if stage == .ringing {
            if news == nil { over(.remoteEnded, tell: false) }
            else if news?.id == info?.id { over(.answeredElsewhere, tell: false) }
        } else if stage == .talking, !pretending, news?.id != info?.id {
            // Servern har avslutat samtalet, eller så pågår ett nytt på en annan enhet.
            over(.remoteEnded, tell: false)
        }
    }

    func ring(_ news: CallInfo) async {
        guard news.rings, stage == .none, !handled.contains(news.id), let server = Keychain.load() else { return }
        // Från låsskärmen kan iOS inte fråga om mikrofonen. Då ringer Bark, som öppnar appen.
        guard Ear.permitted || UIApplication.shared.applicationState == .active else { return }
        handled = Array((handled + [news.id]).suffix(20))
        fresh()
        let id = UUID()
        uuid = id
        info = news
        stage = .ringing
        // I bakgrunden får appen ungefär en halv minut. Det ska sluta ringa innan den är slut.
        let time = Errand("samtal") { [weak self] in
            if self?.uuid == id, self?.stage == .ringing { self?.over(.unanswered, tell: false) }
        }
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "Duet")
        update.localizedCallerName = "Duet"
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        do { try await provider.reportNewIncomingCall(with: id, update: update) } catch {
            // Stör ej: samtalet blir ett vanligt meddelande. Annars får Bark ringa i stället.
            let code = (error as? CXErrorCodeIncomingCallError)?.code
            if uuid == id {
                uuid = nil
                stage = .none
            }
            if code == .filteredByDoNotDisturb || code == .filteredByBlockList { _ = try? await server.call(news.id, "missat") }
            return time.end()
        }
        guard uuid == id, stage == .ringing else { return time.end() }
        ringing = Task {
            defer { time.end() }
            do { try await server.call(news.id, "ringer") } catch ServerError.refused(410, _) {
                guard !Task.isCancelled, uuid == id else { return }
                return over(.remoteEnded, tell: false)
            } catch {}
            do { try await Task.sleep(for: .seconds(38)) } catch { return }
            guard !Task.isCancelled, uuid == id, stage == .ringing else { return }
            over(.unanswered, tell: false)
            // Avslutet ovan avbröt den här uppgiften, så beskedet skickas i en egen.
            await Task { _ = try? await server.call(news.id, "missat") }.value
        }
    }

    private func answerHere() {
        guard let uuid else { return }
        controller.request(CXTransaction(action: CXAnswerCallAction(call: uuid))) { _ in }
    }

    // MARK: Knapparna

    func hangUp() {
        guard let id = uuid else { return }
        if pretending { return over(nil) }
        controller.request(CXTransaction(action: CXEndCallAction(call: id))) { error in
            guard error != nil else { return }
            Task { @MainActor in if self.uuid == id { self.over(.failed) } }
        }
    }

    func mute(_ on: Bool) {
        guard let uuid else { return }
        if pretending {
            muted = on
            return
        }
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: uuid, muted: on))) { _ in }
    }

    func speaker(_ on: Bool) {
        loud = on
        guard !pretending else { return }
        Ear.audioQueue.async {
            try? AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none)
            Task { @MainActor in Phone.shared.look() }
        }
    }

    // MARK: Samtalet

    private func fresh() {
        since = nil
        info = nil
        caption = ""
        mine = ""
        status = nil
        note = nil
        speaking = false
        muted = false
        loud = false
        pending = nil
        number = 0
        asked = nil
        echo = Echo()
        overlap = 0
        kept = []
        audio.mute(false)
        mouth.reset()
    }

    /// CallKit får sitt ja först när servern är med, så att telefonen aldrig visar ett samtal som inte finns.
    private func connect(_ id: UUID, _ action: CXCallAction, outgoing: Bool) {
        guard uuid == id, let start = pending else { return action.fail() }
        pending = nil
        talk = Task {
            let time = Errand("samtal")
            var settled = false
            func settle(_ works: Bool) {
                guard !settled else { return }
                settled = true
                // En åtgärd som har gått ut ska varken bekräftas eller nekas.
                guard Date() < action.timeoutDate else { return }
                if works { action.fulfill() } else { action.fail() }
            }
            defer {
                settle(false)
                time.end()
            }
            do {
                guard let server = Keychain.load() else { throw ServerError.login }
                guard await readyAudio(id) else { throw Ear.Problem.unavailable }
                guard !Task.isCancelled, uuid == id else { return }
                if outgoing {
                    settle(true)
                    provider.reportOutgoingCall(with: id, startedConnectingAt: nil)
                }
                // Avbryts inte om man lägger på, så att samtalet säkert avslutas även på servern.
                let answered = try await Task { try await start(server) }.value
                guard !Task.isCancelled, uuid == id else {
                    await Task { _ = try? await server.call(answered.id, "slut") }.value
                    return
                }
                info = answered
                mouth.cloud = answered.rost == true ? server : nil
                // Hälsningen hämtas medan ljudet kommer igång.
                let greeting = answered.text?.isEmpty == false ? nil : ask(server, answered.id, nil, cut: false)
                defer { greeting?.reader.cancel() }
                settle(true)
                try await waitForAudio()
                if outgoing { provider.reportOutgoingCall(with: id, connectedAt: nil) }
                since = Date()
                stage = .talking
                follow()
                do { try await ear.open(rate: mouth.rate) } catch {
                    guard !Task.isCancelled else { return }
                    mouth.cloud = nil
                    mouth.useSpare()
                    await utter((error as? LocalizedError)?.errorDescription ?? "Jag hör dig inte. Försök igen om en stund.")
                    guard !Task.isCancelled else { return }
                    return over(.failed)
                }
                await converse(server, answered, greeting)
            } catch {
                guard !Task.isCancelled, uuid == id else { return }
                switch error as? ServerError {
                case .refused(410, _)?: note = "Samtalet hann ta slut."
                case .refused(409, _)?:
                    // Det pågår på en annan enhet och ska inte avslutas härifrån.
                    note = "Samtalet är redan besvarat."
                    settle(false)
                    return over(.answeredElsewhere, tell: false)
                default: note = (error as? LocalizedError)?.errorDescription ?? "Det gick inte att ringa."
                }
                settle(false)
                over(.failed)
            }
        }
    }

    /// Bara CallKit får slå på ljudet.
    private func waitForAudio() async throws {
        for _ in 0..<240 where !audioOn { try await Task.sleep(for: .milliseconds(25)) }
        try Task.checkCancellation()
        guard audioOn else { throw Ear.Problem.unavailable }
    }

    private enum Turn { case listen, cut, bye, lost }

    private func converse(_ server: Server, _ call: CallInfo, _ greeting: Reply?) async {
        var next: Turn
        if let greeting { next = await say(greeting, server, call.id) } else { next = await say(CallLine(saying: call.text ?? "")) }
        while !Task.isCancelled {
            switch next {
            case .listen, .cut:
                guard let said = await hear() else { return }
                next = await say(ask(server, call.id, said, cut: next == .cut), server, call.id)
            case .bye:
                return over(.remoteEnded)
            case .lost:
                mouth.cloud = nil
                await utter("Linjen bröts. Ring igen om en liten stund.")
                guard !Task.isCancelled else { return }
                note = "Linjen bröts."
                return over(.failed)
            }
        }
    }

    /// Ett svar som är på väg.
    private struct Reply {
        let line: CallLine
        let nr: Int
        let reader: Task<Void, Never>
    }

    private func ask(_ server: Server, _ id: String, _ text: String?, cut: Bool) -> Reply {
        let line = CallLine()
        number += 1
        let nr = number
        return Reply(line: line, nr: nr, reader: Task { await line.read(server, id, text, cut: cut, nr: nr) })
    }

    private func say(_ reply: Reply, _ server: Server, _ id: String) async -> Turn {
        defer { reply.reader.cancel() }
        let turn = await say(reply.line)
        // Då slutar Duet även på servern.
        if turn == .cut { Task { _ = try? await server.call(id, "tyst", nr: reply.nr) } }
        return turn
    }

    private static var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Det personen har sagt, utan det som bara är Duet själv.
    private var yours: String { (kept + echo.person(ear.words, overlap: overlap, open: loud)).joined(separator: " ") }

    /// Läser upp svaret medan det kommer. Pratar personen emellan tystnar Duet.
    private func say(_ line: CallLine) async -> Turn {
        var count = 0
        var quiet = 0
        var sure = 0
        var waits = 0
        var sound = Self.clock
        defer { status = nil }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return .lost }
            if status != line.status { status = line.status }
            // Bröts linjen mitt i en mening är halva meningen värre än ingen.
            let next = Mouth.sentences(String(line.text.dropFirst(count)), all: line.done && !line.lost)
            if next.count > 0 {
                if let asked { Pace.add(.samtal, since: asked) }
                asked = nil
                count += next.count
                speak(next.spoken)
            }
            hearSelf()
            sure = echo.isPerson(ear.words, open: loud) ? sure + 1 : 0
            if sure >= 3 {
                hush()
                return line.lost ? .lost : .cut
            }
            // Taligenkänningen kan ta slut under ett långt svar. Ett kort ”ja” ska finnas kvar till nästa tur.
            if ear.ended, Self.clock - ear.began > 1.5 {
                kept += echo.person(ear.words, overlap: overlap, open: loud)
                ear.listen()
                overlap = 0
            }
            if mouth.busy {
                sound = Self.clock
                quiet = 0
                continue
            }
            if speaking { speaking = false }
            if line.done, line.lost || count >= line.text.count {
                quiet += 1
                if quiet > 2 { return line.lost ? .lost : line.hangUp ? .bye : .listen }
                continue
            }
            // Tystnad i en telefon låter som att linjen har brutits.
            let still = Self.clock - sound
            if waits == 0, count == 0, still > 3.5 {
                waits = 1
                speak("Ett ögonblick.")
            } else if waits < 3, still > 14 {
                waits += 1
                speak(waits == 3 ? "Det tar lite tid, men jag är kvar." : "Jag letar fortfarande.")
            }
        }
        return .lost
    }

    /// Håller reda på vad som har hörts ur högtalaren, för det kan komma tillbaka genom mikrofonen.
    private func hearSelf() {
        for text in mouth.started() {
            echo.spoke(text)
            caption = text
            mine = ""
        }
        // Taligenkänningen ligger en liten stund efter.
        if mouth.busy { settles = Self.clock + 0.7 }
        if Self.clock < settles { overlap = ear.words.count }
    }

    private func hush() {
        mouth.stop()
        speaking = false
        overlap = ear.words.count
        settles = Self.clock + 0.4
    }

    private func speak(_ text: String) {
        let clean = DocText.plain(text)
        guard !clean.isEmpty else { return }
        speaking = true
        mouth.say(clean)
    }

    private func utter(_ text: String) async {
        speak(text)
        let start = Self.clock
        while mouth.busy, Self.clock - start < 20 {
            hearSelf()
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
        speaking = false
    }

    /// Väntar in det personen säger. Nil: samtalet är slut.
    private func hear() async -> String? {
        var silence = TurnSilence()
        var start = Self.clock
        let opened = start
        var began: TimeInterval?
        var asked = false
        var falls = 0
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return nil }
            hearSelf()
            let now = Self.clock
            let text = yours
            if mine != text { mine = text }
            if text.isEmpty { began = nil } else if began == nil { began = now }
            if muted, text.isEmpty { start = now }
            let long = began.map { now - $0 > 55 } ?? false
            let paused = silence.ready(text, level: muted ? 0 : audio.ear.value, at: now - start)
            if paused || (!text.isEmpty && (ear.ended || long)) {
                let heard = await ear.take(settled: paused)
                let said = (kept + echo.person(heard, overlap: overlap, open: loud)).joined(separator: " ")
                guard !Task.isCancelled else { return nil }
                kept = []
                echo = Echo()
                overlap = 0
                if !said.isEmpty {
                    self.asked = Date(timeIntervalSinceNow: start + silence.changed - Self.clock)
                    mine = said
                    return said
                }
                silence = TurnSilence()
                start = Self.clock
                continue
            }
            if ear.ended {
                falls = now - ear.began < 2 ? falls + 1 : 0
                if falls > 6 {
                    await utter("Jag hör dig inte just nu. Skriv i chatten i stället.")
                    if !Task.isCancelled { over(.failed) }
                    return nil
                }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return nil }
                ear.listen()
                overlap = 0
            }
            // Servern håller ett tyst samtal i tio minuter.
            if muted, now - opened > 560 {
                note = "Samtalet var tyst för länge."
                over(.remoteEnded)
                return nil
            }
            if text.isEmpty, now - start > (asked ? 15 : 25) {
                if asked {
                    await utter("Jag lägger på så länge. Ring när du vill.")
                    if !Task.isCancelled { over(.remoteEnded) }
                    return nil
                }
                asked = true
                _ = await say(CallLine(saying: "Är du kvar?"))
                silence = TurnSilence()
                start = Self.clock
            }
        }
        return nil
    }

    fileprivate func soundChanged(_ works: Bool) {
        guard uuid != nil, stage == .talking else { return }
        guard works else {
            note = Ear.Problem.unavailable.errorDescription
            return over(.failed)
        }
        ear.soundChanged()
        overlap = 0
        look()
    }

    /// iOS tar ljudet ibland, till exempel för ett alarm. Kommer det inte tillbaka är samtalet slut.
    fileprivate func soundTaken() {
        guard let id = uuid, stage == .talking else { return }
        Task {
            try? await Task.sleep(for: .seconds(8))
            guard uuid == id, !audioOn else { return }
            note = "Ljudet togs av något annat."
            over(.failed)
        }
    }

    // MARK: Slutet

    private func over(_ reason: CXCallEndedReason?, tell: Bool = true) {
        guard let id = uuid else { return }
        uuid = nil
        if let reason, !pretending { provider.reportCall(with: id, endedAt: nil, reason: reason) }
        if tell, !pretending, let call = info?.id, let server = Keychain.load() {
            let action = stage == .ringing ? "nej" : "slut"
            Task {
                let time = Errand("lagg pa")
                _ = try? await server.call(call, action)
                time.end()
            }
        }
        pretending = false
        pending = nil
        ringing?.cancel()
        ringing = nil
        talk?.cancel()
        talk = nil
        mouth.stop()
        ear.close()
        speaking = false
        status = nil
        UIDevice.current.isProximityMonitoringEnabled = false
        if let routes { NotificationCenter.default.removeObserver(routes) }
        routes = nil
        guard live else {
            stage = .none
            return
        }
        stage = .ended
        let pause = note == nil ? 1.1 : 3
        Task {
            try? await Task.sleep(for: .seconds(pause))
            stage = .none
            big = false
            // Skulle CallKit inte säga till att ljudet är ledigt.
            try? await Task.sleep(for: .seconds(2))
            if loan == id { release() }
        }
    }

    fileprivate func release() {
        audioOn = false
        loan = nil
        KeepAwake.shared.giveBack(self)
    }

    /// Vid örat ska skärmen släckas, precis som i ett vanligt samtal.
    private func follow() {
        look()
        routes = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Phone.shared.look() }
        }
    }

    private func look() {
        guard uuid != nil else { return }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        loud = outputs.contains(.builtInSpeaker)
        UIDevice.current.isProximityMonitoringEnabled = outputs.contains(.builtInReceiver)
    }

    private func readyAudio(_ id: UUID) async -> Bool {
        audioOn = false
        loan = id
        KeepAwake.shared.borrow(self)
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            Ear.audioQueue.async {
                let audio = AVAudioSession.sharedInstance()
                // Är ljudet redan på säger iOS inte till när samtalet får det.
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
                done.resume(returning: (try? audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])) != nil)
            }
        }
    }

    /// Duets linje som en enkel mall. iOS färgar den själv.
    private static let icon: Data = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).pngData { _ in
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 12, y: 76))
        path.addCurve(to: CGPoint(x: 74, y: 44), controlPoint1: CGPoint(x: 38, y: 78), controlPoint2: CGPoint(x: 70, y: 68))
        path.addCurve(to: CGPoint(x: 48, y: 46), controlPoint1: CGPoint(x: 78, y: 22), controlPoint2: CGPoint(x: 50, y: 22))
        path.addCurve(to: CGPoint(x: 108, y: 76), controlPoint1: CGPoint(x: 46, y: 70), controlPoint2: CGPoint(x: 80, y: 80))
        path.lineWidth = 10
        path.lineCapStyle = .round
        UIColor.black.setStroke()
        path.stroke()
    }

    // MARK: Provläget

    private func pretend() {
        fresh()
        pretending = true
        uuid = UUID()
        stage = .connecting
        big = true
        talk = Task {
            do {
                try await Task.sleep(for: .milliseconds(700))
                since = Date()
                stage = .talking
                speaking = true
                caption = "Hej! Tågen till Rom är bokade. Vill du att jag ordnar något till middagen också?"
                try await Task.sleep(for: .seconds(6))
                speaking = false
                for word in "Ja, något nära hotellet på lördag".split(separator: " ") {
                    mine += (mine.isEmpty ? "" : " ") + word
                    try await Task.sleep(for: .milliseconds(320))
                }
                try await Task.sleep(for: .seconds(1))
                mine = ""
                speaking = true
                caption = "Det fixar jag. Du får tre förslag i tråden om en stund."
                try await Task.sleep(for: .seconds(9))
                over(nil)
            } catch {}
        }
    }
}

extension Phone: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated {
            over(nil)
            release()
        }
    }

    nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        MainActor.assumeIsolated {
            guard let call = action as? CXCallAction, call.callUUID == uuid else { return }
            note = "Det tog för lång tid att koppla."
            over(.failed)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated { connect(action.callUUID, action, outgoing: true) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            let id = action.callUUID
            guard id == uuid, stage == .ringing, let call = info?.id else { return action.fail() }
            ringing?.cancel()
            ringing = nil
            stage = .connecting
            big = true
            pending = { try await $0.call(call, "svara") }
            connect(id, action, outgoing: false)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if action.callUUID == uuid { over(nil) }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            guard action.callUUID == uuid else { return action.fail() }
            muted = action.isMuted
            audio.mute(muted)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated {
            audioOn = true
            audio.activation(true)
        }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated {
            audioOn = false
            audio.activation(false)
            if uuid == nil { release() } else { soundTaken() }
        }
    }
}

// MARK: Skärmen

/// Samtalet ligger över resten av appen när man vill se det.
struct Calling: ViewModifier {
    let store: Store

    func body(content: Content) -> some View {
        let phone = Phone.shared
        let open = phone.live && phone.big
        content
            .overlay {
                if open { CallView(store: store).transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(Look.glide, value: open)
            .onChange(of: phone.live, initial: true) {
                guard phone.live else { return }
                store.sheet = nil
                store.watching = nil
                store.talking = false
                store.interpreting = false
                store.looking = false
                store.extra = nil
                store.island = false
                store.tappedAway += 1
            }
            .onChange(of: phone.trouble) {
                guard let trouble = phone.trouble else { return }
                phone.trouble = nil
                store.say(trouble)
            }
    }
}

struct CallView: View {
    let store: Store
    private var phone: Phone { .shared }

    var body: some View {
        VStack(spacing: 0) {
            RoundButton(symbol: "chevron.down", label: "Visa chatten") { phone.big = false }
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 5) {
                Text("Duet").font(Look.serif(34, .medium, relativeTo: .largeTitle)).foregroundStyle(Look.ink)
                line.font(Look.sans(16, relativeTo: .callout)).foregroundStyle(Look.muted).multilineTextAlignment(.center)
            }
            .padding(.top, 6)
            Spacer(minLength: 12)
            Figure(mode: figure, size: 236, level: { phone.level })
            Text(words)
                .font(Look.serif(23, relativeTo: .title2))
                .foregroundStyle(phone.mine.isEmpty ? Look.ink : Look.muted)
                .multilineTextAlignment(.center)
                .lineLimit(6)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: 330, minHeight: 150, alignment: .top)
                .padding(.top, 22)
                .animation(.easeOut(duration: 0.18), value: words)
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 32) {
                button("Ljud av", phone.muted ? "mic.slash.fill" : "mic.fill", on: phone.muted) { phone.mute(!phone.muted) }
                button("Lägg på", "phone.down.fill", red: true) { phone.hangUp() }
                button("Högtalare", "speaker.wave.2.fill", on: phone.loud) { phone.speaker(!phone.loud) }
            }
            .disabled(phone.stage == .ended)
            .padding(.bottom, 14)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.page.ignoresSafeArea())
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var words: String { phone.mine.isEmpty ? phone.caption : phone.mine }

    @ViewBuilder private var line: some View {
        if let note = phone.note { Text(note) }
        else if phone.stage == .ended { Text("Samtalet är slut") }
        else if let status = phone.status { Text(status) }
        else if let since = phone.since { Text(since, style: .timer).monospacedDigit() }
        else { Text("Kopplar") }
    }

    private var figure: Figure.Mode {
        switch phone.stage {
        case .talking: phone.status == nil || phone.speaking ? .voice : .think
        case .connecting: .think
        default: .idle
        }
    }

    private func button(_ title: String, _ symbol: String, on: Bool = false, red: Bool = false, _ action: @escaping () -> Void) -> some View {
        let front: Color = red ? .white : on ? Look.onInk : Look.ink
        let back: Color = red ? Color(red: 0.79, green: 0.22, blue: 0.16) : on ? Look.ink : Look.card
        return Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(front)
                    .frame(width: 70, height: 70)
                    .background(back, in: .circle)
                    .overlay { Circle().strokeBorder(Look.edge.opacity(red || on ? 0 : 1), lineWidth: 1) }
                Text(title).font(Look.sans(13.5, relativeTo: .footnote)).foregroundStyle(Look.muted)
            }
            .frame(width: 84)
        }
        .buttonStyle(Press())
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Tillbaka till samtalet från chatten.
struct CallButton: View {
    var body: some View {
        Button { Phone.shared.big = true } label: {
            Image(systemName: "phone.fill")
                .font(.system(size: 18, weight: .medium))
                .symbolEffect(.pulse)
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Look.accent, in: .circle)
        }
        .buttonStyle(Press())
        .accessibilityLabel("Tillbaka till samtalet")
    }
}

/// Raden i chatten där ett samtal började.
struct CallDivider: View {
    let store: Store
    let message: Message

    var body: some View {
        Label(text, systemImage: "phone")
            .font(Look.sans(13.5, .medium, relativeTo: .footnote))
            .foregroundStyle(Look.faint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }

    private var text: String {
        let last = store.messages[message.threadId]?.last { $0.data.samtal == message.data.samtal }
        let minutes = (((last?.at ?? message.at) - message.at) / 60_000).rounded()
        return minutes >= 1 && minutes < 1000 ? "Samtal, \(Int(minutes)) min" : "Samtal"
    }
}

struct CallPage: View {
    let store: Store
    @State private var waiting = false
    @State private var problem: String?

    var body: some View {
        List {
            Group {
                Section {
                    Button("Ring Duet", systemImage: "phone") { Phone.shared.dial(demo: store.isDemo) }
                } footer: {
                    Text("Håll telefonen vid örat eller slå på högtalaren. Du kan prata i mun på Duet, då tystnar han och lyssnar. Det ni säger står i Allt efteråt.")
                }
                Section {
                    NavigationLink { VoicePage(store: store) } label: { Label("Rösten", systemImage: "waveform") }
                }
                Section {
                    Button("Låt Duet ringa mig", systemImage: "phone.arrow.down.left") { Task { await tryIt() } }.disabled(waiting)
                    if waiting { Text("Duet ringer om åtta sekunder. Lås telefonen om du vill se hur det blir.").foregroundStyle(Look.muted) }
                    if let problem { Text(problem).foregroundStyle(Look.amber) }
                } footer: {
                    Text("Duet ringer bara när du har bett om det, till exempel ”\u{2060}ring och väck mig kl. 7” eller ”\u{2060}ring när du är klar”. Svarar du inte skriver han i stället.")
                }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .tint(Look.accentText)
        .navigationTitle("Samtal")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tryIt() async {
        problem = nil
        if store.isDemo {
            waiting = true
            return
        }
        // Svarar man från låsskärmen kan iOS inte fråga om mikrofonen.
        guard await Ear.allowed() else {
            problem = Ear.Problem.notAllowed.errorDescription
            return
        }
        guard let server = Keychain.load() else { return }
        waiting = true
        do { try await server.callMe() } catch {
            waiting = false
            problem = (error as? LocalizedError)?.errorDescription
            return
        }
        try? await Task.sleep(for: .seconds(15))
        waiting = false
    }
}
