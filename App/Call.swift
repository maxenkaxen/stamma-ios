import AVFoundation
import CallKit
import Speech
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
        asking.timeoutInterval = 10
        let data: Data
        let response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: asking) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable
        }
        try Self.check(response, data)
        return try JSONDecoder().decode(CallReply.self, from: data).samtal
    }

    func startCall(_ thread: String) async throws -> CallInfo { try await quickly("/api/samtal", ["trad": thread]) }
    @discardableResult
    func call(_ id: String, _ action: String) async throws -> CallInfo { try await quickly("/api/samtal/" + id, ["gor": action]) }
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

    func read(_ server: Server, _ id: String, _ said: String?, cut: Bool) async {
        var body: [String: Any] = [:]
        if let said { body["text"] = said }
        if cut { body["avbrot"] = true }
        for attempt in 1...4 {
            do {
                let bytes = try await server.stream("POST", "/api/samtal/\(id)/sagt", body)
                for try await line in bytes.lines {
                    guard !Task.isCancelled else { return }
                    if let row = try? JSONDecoder().decode(CallRow.self, from: Data(line.utf8)) { take(row) }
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
                    // Har han redan börjat svara är det bättre att gå vidare än att höra samma sak igen.
                    if text.isEmpty, attempt < 4 {
                        if said != nil { body["igen"] = true }
                        try? await Task.sleep(for: .seconds(attempt))
                        guard !Task.isCancelled else { return }
                        continue
                    }
                    lost = text.isEmpty
                }
                done = true
                return
            }
        }
    }
}

// MARK: Örat i samtalet

/// Skiljer personens ord från Duets egen röst, som mikrofonen kan höra när högtalaren är på.
struct Echo {
    private var last: String?
    private var pairs: Set<String> = []
    private var stems: Set<String> = []
    private var said: Set<String> = []
    private static let stops: Set<String> = ["stopp", "stop", "vänta", "tyst", "nej", "hallå", "duet"]

    private static func bare(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    mutating func spoke(_ text: String) {
        for part in text.split(whereSeparator: \.isWhitespace) {
            let word = Self.bare(String(part))
            guard !word.isEmpty else { continue }
            if let last { pairs.insert(last + " " + word) }
            last = word
            said.insert(word)
            stems.insert(String(word.prefix(4)))
        }
    }

    /// Två ord i rad som Duet också sa i rad är ett eko.
    func clean(_ words: [String]) -> [String] {
        guard !pairs.isEmpty else { return words }
        let bare = words.map(Self.bare)
        var kept: [String] = []
        for index in words.indices {
            let before = index > 0 && pairs.contains(bare[index - 1] + " " + bare[index])
            let after = index + 1 < bare.count && pairs.contains(bare[index] + " " + bare[index + 1])
            if !before && !after { kept.append(words[index]) }
        }
        return kept
    }

    /// Någon pratar i mun på Duet. Med högtalaren på krävs det mer, för då hörs han själv i mikrofonen.
    func isPerson(_ words: [String], open: Bool) -> Bool {
        let rest = clean(words).map(Self.bare).filter { !$0.isEmpty }
        if rest.contains(where: { Self.stops.contains($0) && !said.contains($0) }) { return true }
        return rest.filter { !stems.contains(String($0.prefix(4))) }.count >= (open ? 3 : 2)
    }
}

/// Mikrofonen är på hela samtalet. Bara taligenkänningen byts mellan replikerna, så att inget ord tappas.
private final class Microphone: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var muted = false
    /// De här rörs bara på ljudkön.
    private var engine: AVAudioEngine?
    private var watching: NSObjectProtocol?
    let level = Level()

    /// Svarar med den förra, så att den kan avslutas.
    @discardableResult
    func feed(_ next: SFSpeechAudioBufferRecognitionRequest?) -> SFSpeechAudioBufferRecognitionRequest? {
        lock.withLock {
            let old = request
            request = next
            return old
        }
    }

    func mute(_ on: Bool) {
        lock.withLock { muted = on }
        if on { level.set(0) }
    }

    func start() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            Ear.audioQueue.async { done.resume(returning: self.build(clearing: true) || self.build(clearing: false)) }
        }
    }

    func stop() {
        feed(nil)?.endAudio()
        Ear.audioQueue.async {
            self.tearDown()
            self.level.reset()
        }
    }

    /// `clearing`: iOS tar bort Duets egen röst ur det mikrofonen hör.
    private func build(clearing: Bool) -> Bool {
        tearDown()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if clearing {
            do { try input.setVoiceProcessingEnabled(true) } catch { return false }
            input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        // Ljudet ut måste finnas för att ekot ska gå att räkna bort.
        _ = engine.mainMixerNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.hear(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            return false
        }
        self.engine = engine
        // Hörlurar, högtalare och bil byter ljudväg mitt i samtalet. Då stannar motorn.
        watching = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Ear.audioQueue.asyncAfter(deadline: .now() + 0.2) {
                guard let self, let current = self.engine, !current.isRunning else { return }
                _ = self.build(clearing: true) || self.build(clearing: false)
            }
        }
        return true
    }

    private func tearDown() {
        if let watching { NotificationCenter.default.removeObserver(watching) }
        watching = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func hear(_ buffer: AVAudioPCMBuffer) {
        let (request, muted) = lock.withLock { (self.request, self.muted) }
        guard !muted else { return }
        request?.append(buffer)
        level.hear(buffer)
    }
}

@MainActor @Observable
final class CallEar {
    private(set) var words: [String] = []
    /// Igenkänningen slutade av sig själv.
    private(set) var ended = false
    @ObservationIgnored private let microphone = Microphone()
    @ObservationIgnored private var transcript = Transcript()
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var turn = 0

    var level: Double { microphone.level.value }

    func open() async throws {
        // Ligger appen i bakgrunden kan iOS inte fråga.
        if !Ear.permitted {
            guard UIApplication.shared.applicationState == .active, await Ear.allowed() else { throw Ear.Problem.notAllowed }
        }
        guard let recognizer = Ear.recognizer("sv-SE"), recognizer.isAvailable else { throw Ear.Problem.deaf }
        self.recognizer = recognizer
        let works = await microphone.start()
        if Task.isCancelled {
            microphone.stop()
            throw CancellationError()
        }
        guard works else { throw Ear.Problem.unavailable }
        listen()
    }

    /// Börjar om med en ny replik.
    func listen() {
        turn += 1
        let current = turn
        task?.cancel()
        task = nil
        transcript = Transcript()
        words = []
        ended = false
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        // Finns språket i telefonen så lämnar ljudet den aldrig.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        microphone.feed(request)?.endAudio()
        task = recognizer.recognitionTask(with: request, resultHandler: Ear.results { [weak self] text, first, closes, ended in
            guard let self, self.turn == current else { return }
            if let text {
                self.transcript.hear(text, closes: closes, firstSound: first)
                self.words = self.transcript.words
            }
            if ended { self.ended = true }
        })
    }

    /// Väntar in de sista orden.
    func finish() async -> [String] {
        let current = turn
        microphone.feed(nil)?.endAudio()
        for _ in 0..<14 where current == turn && !ended {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        }
        return current == turn ? words : []
    }

    func mute(_ on: Bool) { microphone.mute(on) }

    func close() {
        turn += 1
        task?.cancel()
        task = nil
        recognizer = nil
        microphone.stop()
        words = []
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
    fileprivate(set) var muted = false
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

    @ObservationIgnored private let ear = CallEar()
    @ObservationIgnored private let mouth = Mouth()
    @ObservationIgnored private var echo = Echo()
    @ObservationIgnored private var uuid: UUID?
    @ObservationIgnored private var talk: Task<Void, Never>?
    @ObservationIgnored private var ringing: Task<Void, Never>?
    @ObservationIgnored private var pending: (@MainActor (Server) async throws -> CallInfo)?
    @ObservationIgnored private var audioOn = false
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
        return speaking ? mouth.level : stage == .talking ? max(0.06, ear.level) : 0.12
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
            guard let answered = try? await server.call(id, "svara") else { return otherwise() }
            guard stage == .none else { return }
            handled.append(id)
            place { _ in answered }
        }
    }

    private func place(_ connect: @escaping @MainActor (Server) async throws -> CallInfo) {
        fresh()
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
        guard stage == .ringing else { return }
        if news == nil { over(.remoteEnded, tell: false) }
        else if news?.id == info?.id { over(.answeredElsewhere, tell: false) }
    }

    func ring(_ news: CallInfo) async {
        guard news.rings, stage == .none, !handled.contains(news.id), let server = Keychain.load() else { return }
        handled = Array((handled + [news.id]).suffix(20))
        fresh()
        let id = UUID()
        uuid = id
        info = news
        stage = .ringing
        let time = Errand("samtal")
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
            let until = Date().addingTimeInterval(38)
            // I bakgrunden får appen ungefär en halv minut. Det ska sluta ringa innan den är slut.
            while Date() < until, UIApplication.shared.backgroundTimeRemaining > 5 {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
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
        Ear.audioQueue.async { try? AVAudioSession.sharedInstance().overrideOutputAudioPort(on ? .speaker : .none) }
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
        echo = Echo()
        ear.mute(false)
    }

    private func connect(_ id: UUID, outgoing: Bool) {
        guard uuid == id, let start = pending else { return }
        pending = nil
        talk = Task {
            let time = Errand("samtal")
            defer { time.end() }
            do {
                guard let server = Keychain.load() else { throw ServerError.login }
                let answered = try await start(server)
                guard !Task.isCancelled, uuid == id else {
                    // Man hann lägga på medan det kopplades.
                    await Task { _ = try? await server.call(answered.id, "slut") }.value
                    return
                }
                info = answered
                if outgoing { provider.reportOutgoingCall(with: id, connectedAt: nil) }
                try await waitForAudio()
                since = Date()
                stage = .talking
                follow()
                do { try await ear.open() } catch {
                    guard !Task.isCancelled else { return }
                    await utter((error as? LocalizedError)?.errorDescription ?? "Jag hör dig inte. Försök igen om en stund.")
                    guard !Task.isCancelled else { return }
                    return over(.failed)
                }
                await converse(server, answered)
            } catch {
                guard !Task.isCancelled, uuid == id else { return }
                if case .refused(410, _)? = error as? ServerError { note = "Samtalet hann ta slut." }
                else { note = (error as? LocalizedError)?.errorDescription ?? "Det gick inte att ringa." }
                over(.failed)
            }
        }
    }

    /// CallKit slår på ljudet. Skulle beskedet utebli slås det på här.
    private func waitForAudio() async throws {
        for _ in 0..<40 where !audioOn { try await Task.sleep(for: .milliseconds(100)) }
        guard !audioOn else { return }
        let works = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            Ear.audioQueue.async { done.resume(returning: (try? AVAudioSession.sharedInstance().setActive(true)) != nil) }
        }
        try Task.checkCancellation()
        guard works else { throw Ear.Problem.unavailable }
        audioOn = true
    }

    private enum Turn { case listen, cut, bye, lost }

    private func converse(_ server: Server, _ call: CallInfo) async {
        var next: Turn
        if let text = call.text, !text.isEmpty { next = await say(CallLine(saying: text)) }
        else { next = await exchange(server, call.id, nil, cut: false) }
        while !Task.isCancelled {
            switch next {
            case .listen, .cut:
                guard let said = await hear(fresh: next == .listen) else { return }
                next = await exchange(server, call.id, said, cut: next == .cut)
            case .bye:
                return over(.remoteEnded)
            case .lost:
                note = "Linjen bröts."
                return over(.failed)
            }
        }
    }

    private func exchange(_ server: Server, _ id: String, _ text: String?, cut: Bool) async -> Turn {
        let line = CallLine()
        // Släpps linjen slutar Duet att prata även på servern.
        let reader = Task { await line.read(server, id, text, cut: cut) }
        defer { reader.cancel() }
        return await say(line)
    }

    private static var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Läser upp svaret medan det kommer. Pratar personen emellan tystnar Duet.
    private func say(_ line: CallLine) async -> Turn {
        var count = 0
        var quiet = 0
        var sure = 0
        var waits = 0
        var sound = Self.clock
        defer { status = nil }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return .lost }
            if status != line.status { status = line.status }
            let next = Mouth.sentences(String(line.text.dropFirst(count)), all: line.done)
            if next.count > 0 {
                count += next.count
                speak(next.spoken)
            }
            sure = echo.isPerson(ear.words, open: loud) ? sure + 1 : 0
            if sure >= 2 {
                mouth.stop()
                speaking = false
                return .cut
            }
            if mouth.stalled { mouth.stop() }
            if mouth.busy {
                sound = Self.clock
                quiet = 0
                continue
            }
            if speaking { speaking = false }
            guard line.done, count >= line.text.count else {
                // Tystnad i en telefon låter som att linjen har brutits.
                let still = Self.clock - sound
                if waits == 0, count == 0, still > 3.5 {
                    waits = 1
                    speak("Ett ögonblick.")
                } else if waits < 3, still > 14 {
                    waits += 1
                    speak(waits == 3 ? "Det tar lite tid, men jag är kvar." : "Jag letar fortfarande.")
                }
                continue
            }
            quiet += 1
            if quiet > 2 { return line.lost ? .lost : line.hangUp ? .bye : .listen }
        }
        return .lost
    }

    private func speak(_ text: String) {
        let clean = DocText.plain(text)
        guard !clean.isEmpty else { return }
        caption = clean
        mine = ""
        speaking = true
        echo.spoke(clean)
        mouth.say(clean)
    }

    private func utter(_ text: String) async {
        speak(text)
        let start = Self.clock
        while mouth.busy, Self.clock - start < 20 {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
        speaking = false
    }

    /// Väntar in det personen säger. Nil: samtalet är slut.
    private func hear(fresh: Bool) async -> String? {
        // Den som redan har börjat svara ska inte behöva säga det igen.
        if fresh, echo.clean(ear.words).isEmpty { restart() }
        var silence = TurnSilence()
        var start = Self.clock
        var listening = start
        var began: TimeInterval?
        var asked = false
        var falls = 0
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return nil }
            let now = Self.clock
            let text = echo.clean(ear.words).joined(separator: " ")
            if mine != text { mine = text }
            if text.isEmpty { began = nil } else if began == nil { began = now }
            if muted, text.isEmpty { start = now }
            let long = began.map { now - $0 > 55 } ?? false
            let paused = silence.ready(text, level: muted ? 0 : ear.level, at: now - start)
            if paused || (!text.isEmpty && (ear.ended || long)) {
                let said = echo.clean(await ear.finish()).joined(separator: " ")
                guard !Task.isCancelled else { return nil }
                restart()
                if !said.isEmpty {
                    mine = said
                    return said
                }
                silence = TurnSilence()
                start = Self.clock
                listening = start
                continue
            }
            if ear.ended {
                falls = now - listening < 2 ? falls + 1 : 0
                if falls > 6 {
                    await utter("Jag hör dig inte just nu. Skriv i chatten i stället.")
                    if !Task.isCancelled { over(.failed) }
                    return nil
                }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return nil }
                restart()
                listening = Self.clock
            }
            if text.isEmpty, now - start > (asked ? 15 : 25) {
                if asked {
                    await utter("Jag lägger på så länge. Ring när du vill.")
                    if !Task.isCancelled { over(.remoteEnded) }
                    return nil
                }
                asked = true
                await utter("Är du kvar?")
                restart()
                silence = TurnSilence()
                start = Self.clock
                listening = start
            }
        }
        return nil
    }

    private func restart() {
        echo = Echo()
        ear.listen()
    }

    // MARK: Slutet

    private func over(_ reason: CXCallEndedReason?, tell: Bool = true) {
        guard let id = uuid else { return }
        uuid = nil
        if let reason, !pretending { provider.reportCall(with: id, endedAt: nil, reason: reason) }
        if tell, !pretending, let call = info?.id, let server = Keychain.load() {
            Task {
                let time = Errand("lagg pa")
                _ = try? await server.call(call, "slut")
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
            if !audioOn { KeepAwake.shared.giveBack(self) }
        }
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

    private func readyAudio(_ done: @escaping @MainActor () -> Void) {
        KeepAwake.shared.borrow(self)
        Ear.audioQueue.async {
            let audio = AVAudioSession.sharedInstance()
            // Är ljudet redan på säger iOS inte till när samtalet får det.
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            Task { @MainActor in done() }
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
        MainActor.assumeIsolated { over(nil) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            let id = action.callUUID
            guard id == uuid else { return action.fail() }
            readyAudio {
                action.fulfill()
                self.provider.reportOutgoingCall(with: id, startedConnectingAt: nil)
                self.connect(id, outgoing: true)
            }
        }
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
            readyAudio {
                action.fulfill()
                self.connect(id, outgoing: false)
            }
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
            muted = action.isMuted
            ear.mute(muted)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { audioOn = true }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated {
            audioOn = false
            if uuid == nil { KeepAwake.shared.giveBack(self) }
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
                    Button("Låt Duet ringa mig", systemImage: "phone.arrow.down.left") { Task { await tryIt() } }.disabled(waiting)
                    if waiting { Text("Duet ringer om åtta sekunder. Lås telefonen om du vill se hur det blir.").foregroundStyle(Look.muted) }
                    if let problem { Text(problem).foregroundStyle(Look.amber) }
                } footer: {
                    Text("Duet ringer bara när du har bett om det, till exempel ”ring och väck mig kl. 7” eller ”ring när du är klar”. Svarar du inte skriver han i stället.")
                }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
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
