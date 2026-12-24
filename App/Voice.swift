import AVFoundation
import Combine
import Speech
import SwiftUI
import UIKit

// MARK: Örat (från Butlern)

/// Orden som har hörts. Taligenkänningen skriver om sig själv hela tiden och börjar ibland om från noll efter en paus.
struct Transcript {
    private var done: [String] = []
    private var starts: [(time: TimeInterval, index: Int)] = []
    private var current: [String] = []
    var words: [String] { done + current }

    private static func bare(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    mutating func hear(_ text: String, closes: Bool, firstSound: TimeInterval? = nil) {
        let new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !new.isEmpty else { return }
        if let firstSound, let match = starts.firstIndex(where: { abs($0.time - firstSound) <= 0.12 }) {
            done.removeSubrange(starts[match].index...)
            starts.removeSubrange(match...)
        } else if !done.isEmpty, firstSound == nil || starts.isEmpty {
            let prefix = done.prefix(3).map(Self.bare)
            if new.count >= done.count, new.prefix(prefix.count).map(Self.bare) == prefix {
                done = []
                starts = []
            }
        }
        current = new
        if closes {
            if let firstSound { starts.append((firstSound, done.count)) }
            done += current
            current = []
        }
    }
}

/// Gör ljudstyrkan till 0–1 och anpassar sig efter rummet och hur högt man pratar.
struct Loudness {
    private var quiet = -48.0
    private var loud = -26.0

    mutating func level(rms: Float) -> Double {
        let db = 20 * log10(Double(max(rms, 0.000_001)))
        quiet += (db < quiet ? 0.25 : 0.003) * (db - quiet)
        quiet = min(-34, max(-72, quiet))
        loud = max(db, loud - 0.05, quiet + 18)
        return min(1, max(0, (db - quiet - 6) / (loud - quiet - 6)))
    }
}

/// Skrivs av ljudtråden och läses av figuren.
final class Level: @unchecked Sendable {
    private let lock = NSLock()
    private var loudness = Loudness()
    private var current = 0.0

    var value: Double { lock.withLock { current } }
    func set(_ value: Double) { lock.withLock { current = value } }
    func reset() { lock.withLock { current = 0; loudness = Loudness() } }
    func hear(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        lock.withLock { current = loudness.level(rms: rms) }
    }
}

/// Korta pauser mitt i en mening ska inte räknas som att man har pratat klart.
/// Hur länge det väntar beror på om det man sa låter färdigt.
struct TurnSilence {
    private var last = ""
    /// När det senaste ordet kom.
    private(set) var changed: TimeInterval = 0
    private var sound: TimeInterval = 0
    /// Ord som nästan alltid har en fortsättning.
    private static let open: Set<String> = [
        "och", "men", "eller", "så", "att", "som", "för", "med", "till", "från", "på", "i", "av", "om", "en", "ett", "den", "det", "de", "min", "mitt", "mina",
        "när", "där", "vid", "utan", "innan", "efter", "eftersom", "medan", "typ", "liksom", "alltså", "eh", "öh", "ehm", "hmm", "jag", "vi", "ska", "vill", "kan",
        "är", "har", "and", "but", "or", "the", "a", "to", "of", "with", "for", "because", "và", "nhưng", "hoặc", "là", "của", "cho", "với",
    ]

    /// De som inte ens kan sluta en fråga. ”Vad tittar du på?” är färdigt, men inte ”Kan du boka ett?”.
    private static let never: Set<String> = [
        "och", "men", "eller", "att", "som", "en", "ett", "min", "mitt", "mina", "eftersom", "medan", "typ", "liksom", "alltså", "eh", "öh", "ehm", "hmm",
        "and", "but", "or", "the", "a", "because", "và", "nhưng", "hoặc", "của",
    ]

    /// Så länge ska det vara stilla.
    static func patience(_ words: String) -> TimeInterval {
        let parts = words.split(whereSeparator: \.isWhitespace)
        let word = (parts.last ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        if never.contains(word) { return 1.35 }
        if let end = words.last(where: { !$0.isWhitespace }), "?!".contains(end) { return 0.5 }
        if open.contains(word) { return 1.35 }
        // Ett ensamt ord är oftast en början, om det inte är ett svar.
        if parts.count == 1 { return 0.9 }
        return words.hasSuffix(".") ? 0.6 : 0.85
    }

    mutating func ready(_ words: String, level: Double, at time: TimeInterval) -> Bool {
        // Igenkänningen rättar ofta bara stor bokstav och punkt i efterhand. Det är inga nya ord.
        let bare = words.lowercased().filter { $0.isLetter || $0.isNumber }
        if bare != last {
            last = bare
            changed = time
        }
        if level > 0.32 { sound = time }
        guard !bare.isEmpty else { return false }
        let stable = time - changed
        let wait = Self.patience(words)
        return stable >= wait && (time - sound >= wait * 0.75 || stable >= 3.5)
    }
}

/// Mikrofonen och taligenkänningen. Används både av dikteringen och samtalet.
@MainActor @Observable
final class Ear {
    enum Use { case dictation, talk, interpreter }

    enum Problem: LocalizedError {
        case notAllowed, unavailable, deaf, busy
        var errorDescription: String? {
            switch self {
            case .notAllowed: "Tillåt mikrofon och taligenkänning för Duet i Inställningar."
            case .unavailable: "Mikrofonen gick inte att starta. Försök igen."
            case .busy: "Du är redan i ett samtal med Duet."
            case .deaf: "Taligenkänningen svarar inte just nu. Kontrollera nätet, eller skriv i stället."
            }
        }
    }

    private(set) var words: [String] = []
    private(set) var on = false
    /// Igenkänningen slutade av sig själv.
    private(set) var ended = false
    @ObservationIgnored let level = Level()
    @ObservationIgnored private var transcript = Transcript()
    // Motorn rörs bara på ljudkön, även om man släpper medan den startar.
    private final class Recording: @unchecked Sendable {
        var engine: AVAudioEngine?
    }
    @ObservationIgnored private var recording: Recording?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var session = 0
    /// Ljudet startas och stängs här, utanför huvudtråden, så att animationerna aldrig fastnar.
    nonisolated static let audioQueue = DispatchQueue(label: "stamma.ljud", qos: .userInitiated)
    private static var recognizers: [String: SFSpeechRecognizer] = [:]

    static func recognizer(_ language: String) -> SFSpeechRecognizer? {
        if let ready = recognizers[language] { return ready }
        let new = SFSpeechRecognizer(locale: Locale(identifier: language))
        recognizers[language] = new
        return new
    }

    var text: String { words.joined(separator: " ") }

    func start(_ use: Use = .dictation, language: String = "sv-SE") async throws {
        try Task.checkCancellation()
        guard !Phone.shared.live else { throw Problem.busy }
        stop(keepSession: true)
        let current = session
        defer { if current == session, !on { stop() } }
        transcript = Transcript()
        words = []
        ended = false
        level.reset()
        let allowed = await Self.allowed()
        guard current == session, !Task.isCancelled else { throw CancellationError() }
        guard allowed else { throw Problem.notAllowed }
        guard let recognizer = Self.recognizer(language), recognizer.isAvailable else { throw Problem.deaf }
        KeepAwake.shared.borrow(self)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        // Finns språket i telefonen så lämnar ljudet den aldrig.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        self.request = request
        let recording = Recording()
        self.recording = recording
        do { try await Self.startAudio(recording, request: request, level: level, use: use) } catch {
            guard current == session, !Task.isCancelled else { throw CancellationError() }
            throw Problem.unavailable
        }
        guard current == session, !Task.isCancelled else { throw CancellationError() }
        on = true
        task = recognizer.recognitionTask(with: request, resultHandler: Self.results { [weak self] text, first, closes, ended in
            self?.heard(text, first: first, closes: closes, ended: ended, session: current)
        })
    }

    private func heard(_ text: String?, first: TimeInterval?, closes: Bool, ended: Bool, session: Int) {
        guard session == self.session else { return }
        if let text {
            transcript.hear(text, closes: closes, firstSound: first)
            words = transcript.words
        }
        if ended { self.ended = true }
    }

    /// Stänger mikrofonen men väntar in de sista orden. Har orden redan stått stilla är de nästan alltid rätta.
    func finish(settled: Bool = false) async -> String {
        let current = session
        silence()
        for _ in 0..<(settled ? 24 : 47) where current == session && !ended && request != nil {
            do { try await Task.sleep(for: .milliseconds(15)) } catch { break }
        }
        guard current == session else { return "" }
        let said = text
        stop(keepSession: true)
        return said
    }

    func stop(keepSession: Bool = false) {
        session += 1
        silence()
        task?.cancel()
        task = nil
        request = nil
        guard !keepSession else { return }
        KeepAwake.shared.giveBack(self)
    }

    private func silence() {
        level.set(0)
        on = false
        guard let recording else { return }
        self.recording = nil
        Self.audioQueue.async { [request] in
            recording.engine?.inputNode.removeTap(onBus: 0)
            recording.engine?.stop()
            recording.engine = nil
            request?.endAudio()
        }
    }

    /// Så att en röst hörs även när telefonen står på ljudlöst och mikrofonen inte har varit igång.
    func readyToSpeak() async -> Bool {
        guard !Task.isCancelled, !Phone.shared.live else { return false }
        KeepAwake.shared.borrow(self)
        return await withCheckedContinuation { done in
            Self.audioQueue.async {
                let audio = AVAudioSession.sharedInstance()
                do {
                    try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                    try audio.setActive(true)
                    done.resume(returning: true)
                } catch { done.resume(returning: false) }
            }
        }
    }

    /// För provläget, som varken har mikrofon eller server.
    func pretend(_ word: String) {
        words.append(word)
        on = true
        level.set(words.count.isMultiple(of: 2) ? 0.45 : 0.85)
    }
    func pretendReset() {
        words = []
        level.set(0)
    }

    private static func startAudio(_ recording: Recording, request: SFSpeechAudioBufferRecognitionRequest, level: Level, use: Use) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            audioQueue.async {
                do {
                    let audio = AVAudioSession.sharedInstance()
                    switch use {
                    case .talk:
                        try audio.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
                    case .interpreter:
                        try audio.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .allowBluetoothHFP])
                    case .dictation:
                        try audio.setCategory(.record, mode: .default)
                    }
                    try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
                    try audio.setActive(true)
                    let engine = AVAudioEngine()
                    let format = engine.inputNode.outputFormat(forBus: 0)
                    guard format.sampleRate > 0, format.channelCount > 0 else { throw CancellationError() }
                    engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap(request, level))
                    recording.engine = engine
                    engine.prepare()
                    try engine.start()
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    // De här körs utanför huvudtråden och får därför inte höra till den.
    nonisolated private static func tap(_ request: SFSpeechAudioBufferRecognitionRequest, _ level: Level) -> AVAudioNodeTapBlock {
        { buffer, _ in
            request.append(buffer)
            level.hear(buffer)
        }
    }

    nonisolated static func results(_ heard: @escaping @MainActor (String?, TimeInterval?, Bool, Bool) -> Void) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let first = result?.bestTranscription.segments.first
            let firstSound = (first?.duration ?? 0) > 0 ? first?.timestamp : nil
            let closes = result?.speechRecognitionMetadata != nil || result?.isFinal == true
            let ended = error != nil || result?.isFinal == true
            Task { @MainActor in heard(text, firstSound, closes, ended) }
        }
    }

    /// Utan att fråga.
    nonisolated static var permitted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVAudioApplication.shared.recordPermission == .granted
    }

    nonisolated static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
        guard speech, !Task.isCancelled else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}

/// Pratar in i skrivfältet.
@MainActor @Observable
final class Dictation {
    private(set) var on = false
    @ObservationIgnored private let ear = Ear()
    @ObservationIgnored private var following: Task<Void, Never>?

    func start(_ update: @escaping (String) -> Void, problem: @escaping (String) -> Void) {
        guard !on else { return }
        on = true
        following = Task {
            do {
                try await ear.start()
                var shown = ""
                while !Task.isCancelled {
                    if ear.text != shown {
                        shown = ear.text
                        update(shown)
                    }
                    if ear.ended || UIApplication.shared.applicationState == .background { break }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                problem((error as? LocalizedError)?.errorDescription ?? "Mikrofonen gick inte att starta.")
            }
            guard !Task.isCancelled else { return }
            ear.stop()
            on = false
        }
    }

    func stop() {
        guard on else { return }
        following?.cancel()
        following = nil
        ear.stop()
        on = false
    }
}

// MARK: Munnen

/// Läser upp svaret mening för mening medan det skrivs.
@MainActor
final class Mouth: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var waiting: Set<ObjectIdentifier> = []
    private var queued = Date.distantPast
    private var beat = Date.distantPast
    var busy: Bool { !waiting.isEmpty && (synthesizer.isSpeaking || Date().timeIntervalSince(queued) < 2) }
    var stalled: Bool { !waiting.isEmpty && Date().timeIntervalSince(max(queued, beat)) > 30 }

    /// Rösten ger ingen ljudstyrka, så varje nytt ord blir en puls som klingar av.
    var level: Double { busy ? 0.18 + 0.72 * exp(-Date().timeIntervalSince(beat) * 4.5) : 0.1 }

    private static var voices: [String: AVSpeechSynthesisVoice] = [:]

    /// Den bästa rösten som finns nedladdad i telefonen.
    static func voice(_ language: String) -> AVSpeechSynthesisVoice? {
        if let ready = voices[language] { return ready }
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language }
        let best = all.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: language)
        voices[language] = best
        return best
    }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String, language: String = "sv-SE") {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = Self.voice(language)
        queued = Date()
        waiting.insert(ObjectIdentifier(utterance))
        synthesizer.speak(utterance)
    }

    func stop() {
        waiting.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.waiting.contains(ObjectIdentifier(utterance)) { self.beat = Date() }
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(utterance)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(utterance)
    }
    nonisolated private func finished(_ utterance: AVSpeechUtterance) {
        // Behåll objektet tills beskedet nått huvudtråden. Adressen kan annars återanvändas.
        Task { @MainActor in self.waiting.remove(ObjectIdentifier(utterance)) }
    }

    /// Hela meningar från början av texten, och hur många tecken de tog. Resten väntar tills den är färdigskriven.
    nonisolated static func sentences(_ text: String, all: Bool) -> (spoken: String, count: Int) {
        if all { return (text, text.count) }
        var end = 0
        let letters = Array(text)
        for (index, letter) in letters.enumerated() {
            if letter == "\n" { end = index + 1 }
            if stops(letters, index) { end = index + 1 }
        }
        return (String(letters[..<end]), end)
    }

    private nonisolated static let short: Set<String> = [
        "kl", "ca", "nr", "st", "tfn", "ev", "resp", "osv", "dvs", "etc", "max", "min", "inkl", "exkl", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept",
        "okt", "nov", "dec", "mån", "tis", "ons", "tors", "tor", "fre", "lör", "sön", "dr", "mr", "mrs", "sid", "vol", "tim", "sek",
    ]

    /// Slutar en mening här? ”kl. 9”, ”2.” och ”t.ex.” är inte slutet på något.
    nonisolated static func stops(_ letters: [Character], _ index: Int) -> Bool {
        guard ".!?".contains(letters[index]), index + 1 < letters.count, letters[index + 1].isWhitespace else { return false }
        guard letters[index] == "." else { return true }
        let word = String(letters[..<index].reversed().prefix { !$0.isWhitespace }.reversed()).lowercased().trimmingCharacters(in: .punctuationCharacters)
        if word.count < 2 || word.contains(".") || word.allSatisfy(\.isNumber) || short.contains(word) { return false }
        return index + 2 >= letters.count || !letters[index + 2].isLowercase
    }
}

// MARK: Samtalet

@MainActor @Observable
final class Talk {
    enum Mode { case starting, listening, thinking, speaking, paused }
    private(set) var mode = Mode.starting
    private(set) var caption = ""
    private(set) var note: String?
    @ObservationIgnored let ear = Ear()
    @ObservationIgnored let mouth = Mouth()
    @ObservationIgnored private var round: Task<Void, Never>?
    @ObservationIgnored private unowned let store: Store
    @ObservationIgnored private let thread: String
    /// När personens sista ord kom.
    @ObservationIgnored private var heard = Date()

    init(_ store: Store) {
        self.store = store
        thread = store.at
    }

    var level: Double { mode == .speaking ? mouth.level : mode == .listening ? ear.level.value : 0.12 }
    var words: String { mode == .listening ? ear.text : caption }

    func start() {
        round?.cancel()
        mouth.stop()
        note = nil
        round = Task {
            guard !Task.isCancelled else { return }
            if store.isDemo { return await pretend() }
            while !Task.isCancelled {
                guard let said = await listen(), !Task.isCancelled else { return }
                await answer(to: said)
                if mode == .paused { return }
            }
        }
    }

    func end() {
        round?.cancel()
        mouth.stop()
        ear.stop()
    }

    func pause(_ text: String? = nil) {
        round?.cancel()
        mouth.stop()
        ear.stop()
        mode = .paused
        note = text
    }

    /// Tryck på figuren: avbryt den som pratar, eller fortsätt efter en paus.
    func tap() {
        Haptics.tap()
        switch mode {
        case .paused, .speaking: start()
        case .thinking:
            store.stop(thread)
            start()
        case .listening: pause()
        case .starting: break
        }
    }

    private func listen() async -> String? {
        caption = ""
        mode = .starting
        // Claude gör sig redo medan man pratar.
        store.ready()
        do { try await ear.start(.talk) } catch is CancellationError { return nil } catch {
            guard !Task.isCancelled else { return nil }
            pause((error as? LocalizedError)?.errorDescription)
            return nil
        }
        guard !Task.isCancelled else { return nil }
        mode = .listening
        let start = ProcessInfo.processInfo.systemUptime
        var silence = TurnSilence()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return nil }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let text = ear.text
            let settled = silence.ready(text, level: ear.level.value, at: elapsed)
            if settled || ear.ended || (elapsed > 55 && !text.isEmpty) {
                let said = await ear.finish(settled: settled)
                guard !Task.isCancelled else { return nil }
                heard = Date(timeIntervalSinceNow: start + silence.changed - ProcessInfo.processInfo.systemUptime)
                if !said.isEmpty { return said }
                pause("Jag hörde inget.")
                return nil
            }
            if elapsed > 40, text.isEmpty {
                pause("Pausat efter en stunds tystnad.")
                return nil
            }
        }
        return nil
    }

    private func answer(to said: String) async {
        mode = .thinking
        caption = said
        let posted = await store.post(said, to: thread, now: true)
        guard !Task.isCancelled else { return }
        guard let mine = posted else { return pause("Det gick inte fram.") }
        var spoken: [String: Int] = [:]
        var quiet: Date?
        var started = false
        var lastSound = Date()
        var lastContact = Date()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            if !store.offline { lastContact = Date() }
            // Ett kort avbrott i nätet, till exempel i en hiss, ska inte avsluta samtalet.
            guard let here = store.threads[thread], Date().timeIntervalSince(lastContact) < 20 else { return pause() }
            let list = store.messages[thread] ?? []
            let index = list.firstIndex { $0.id == mine.id || $0.row == mine.row }
            let replies = list.dropFirst(index.map { $0 + 1 } ?? list.count)
            let busy = here.busy || replies.contains(where: { $0.streaming })
            if busy || !replies.isEmpty { started = true }
            for message in replies where !message.mine {
                guard message.sort != .dator, message.sort != .doc else { continue }
                let text = DocText.plain(message.text, limit: 1_000_000)
                let done = spoken[message.id] ?? 0
                guard text.count > done else { continue }
                let next = Mouth.sentences(String(text.dropFirst(done)), all: !message.streaming)
                guard next.count > 0 else { continue }
                if spoken.isEmpty { Pace.add(.prat, since: heard) }
                spoken[message.id] = done + next.count
                caption = next.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                mode = .speaking
                mouth.say(next.spoken)
            }
            if mouth.busy { lastSound = Date(); quiet = nil; continue }
            if mode == .speaking, busy { mode = .thinking }
            if here.needs && waitsForTap || store.machines[thread]?.state == .waiting { return pause("Svara i chatten när du vill.") }
            // Ett svårt uppdrag får ta sin tid så länge Duet arbetar.
            if Date().timeIntervalSince(lastSound) > (busy ? 600 : 60) { return pause() }
            // Svaret kan vara klart innan servern har sagt att tråden är det.
            quiet = busy || !started ? nil : quiet ?? Date()
            // En liten stund, så att mikrofonen inte hör slutet av det han själv sa. I hörlurar kommer ljudet senare.
            let tail = max(0.3, AVAudioSession.sharedInstance().outputLatency + 0.2)
            if let quiet, Date().timeIntervalSince(quiet) > (spoken.isEmpty ? 0.9 : tail) { return }
        }
    }

    /// Godkännanden och utkast avgörs med en knapp, inte med rösten.
    private var waitsForTap: Bool {
        let all = store.messages[thread] ?? []
        // Ett utkast som man har pratat förbi får inte avbryta samtalet.
        let latest = all.suffix(from: all.lastIndex { $0.mine } ?? 0)
        return all.contains { $0.sort == .approve && $0.state == nil } || latest.contains { $0.sort == .draft && $0.state == nil }
    }

    private func pretend() async {
        mode = .listening
        ear.pretendReset()
        do {
            for word in "Hur går det med resan till Rom?".split(separator: " ") {
                try await Task.sleep(for: .milliseconds(330))
                ear.pretend(String(word))
            }
            try await Task.sleep(for: .milliseconds(700))
            mode = .thinking
            caption = "Hur går det med resan till Rom?"
            try await Task.sleep(for: .seconds(1.6))
            mode = .speaking
            caption = "Den är klar, och du ligger 1 200 kronor under budget."
            try await Task.sleep(for: .seconds(4))
            pause()
        } catch {}
    }
}

/// Helskärmen när man pratar. Figuren är hela gränssnittet.
struct TalkView: View {
    let store: Store
    @State private var talk: Talk

    init(store: Store) {
        self.store = store
        _talk = State(initialValue: Talk(store))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                RoundButton(symbol: "keyboard", label: "Tillbaka till chatten") { close() }
            }
            Spacer()
            Button { talk.tap() } label: {
                Figure(mode: figure, size: 260, level: { talk.level })
            }
            .buttonStyle(Press(scale: 0.96))
            .accessibilityLabel(hint)
            Text(talk.words.isEmpty ? hint : talk.words)
                .font(Look.serif(24, relativeTo: .title2))
                .foregroundStyle(talk.words.isEmpty ? Look.faint : Look.ink)
                .multilineTextAlignment(.center)
                .lineLimit(6)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: 320, minHeight: 150, alignment: .top)
                .padding(.top, 20)
                .animation(.easeOut(duration: 0.18), value: talk.words)
            Spacer()
            if let note = talk.note {
                Text(note).font(Look.sans(15.5, relativeTo: .subheadline)).foregroundStyle(Look.muted).multilineTextAlignment(.center).padding(.bottom, 16)
            }
            Button { close() } label: {
                Image(systemName: "xmark").font(.system(size: 22, weight: .medium)).foregroundStyle(Look.onInk)
                    .frame(width: 66, height: 66).background(Look.ink, in: .circle)
            }
            .buttonStyle(Press())
            .accessibilityLabel("Avsluta")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.page.ignoresSafeArea())
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            talk.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            talk.end()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in talk.pause() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { talk.pause() }
        }
    }

    private var figure: Figure.Mode {
        switch talk.mode {
        case .listening, .speaking: .voice
        case .thinking, .starting: .think
        case .paused: .idle
        }
    }

    private var hint: String {
        switch talk.mode {
        case .starting: "Ett ögonblick"
        case .listening: "Jag lyssnar"
        case .thinking: "Tänker"
        case .speaking: ""
        case .paused: "Tryck för att fortsätta"
        }
    }

    private func close() {
        talk.end()
        store.talking = false
    }
}
