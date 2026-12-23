import AVFoundation
import os
import Speech
import UIKit

// Ljudet i ett samtal: mikrofonen, taligenkänningen och Duets röst.

/// Skiljer personens ord från Duets egen röst, om mikrofonen ändå skulle höra den genom högtalaren.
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

    /// De ord som inte liknar något Duet har sagt.
    private func foreign(_ words: [String]) -> [String] {
        clean(words).map(Self.bare).filter { !$0.isEmpty && !stems.contains(String($0.prefix(4))) }
    }

    /// Någon pratar i mun på Duet. Med högtalaren på krävs det mer, för då kan han höras i mikrofonen.
    func isPerson(_ words: [String], open: Bool) -> Bool {
        if clean(words).map(Self.bare).contains(where: { Self.stops.contains($0) && !said.contains($0) }) { return true }
        return foreign(words).count >= (open ? 3 : 2)
    }

    /// Orden personen sa. De första `overlap` hördes medan Duet själv pratade, så bara där letas ekon.
    func person(_ words: [String], overlap: Int, open: Bool) -> [String] {
        // Taligenkänningen hinner ikapp efteråt. Fortsätter ekot där hör även de orden till Duet.
        var edge = min(overlap, words.count)
        while edge > 0, edge < words.count, pairs.contains(Self.bare(words[edge - 1]) + " " + Self.bare(words[edge])) { edge += 1 }
        let early = clean(Array(words.prefix(edge)))
        let kept = open && foreign(early).isEmpty ? [] : early
        return kept + words.dropFirst(edge)
    }
}

/// Mikrofonen och Duets röst i samma motor, så att iOS vet vad som är hans röst och kan räkna bort den.
final class CallAudio: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    /// Det som sägs mellan två repliker. Nästa taligenkänning får det först.
    private var held: [AVAudioPCMBuffer] = []
    private var holding = false
    private var muted = false
    private var asked = 0
    private var played = 0
    private var rate = 22_050.0

    // De här rörs bara på ljudkön.
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var watching: NSObjectProtocol?
    private var track: [(id: Int, buffer: AVAudioPCMBuffer)] = []
    private var round = 0
    private var wanted = false
    private var allowed = false

    let ear = Level()
    let voice = Level()
    /// Ljudvägen har bytts. Falskt: mikrofonen gick inte att få igång igen.
    var changed: (@Sendable (Bool) -> Void)?

    var format: AVAudioFormat? { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: lock.withLock { rate }, channels: 1, interleaved: false) }
    /// Hur många bitar av rösten som har beställts och spelats.
    var progress: (asked: Int, played: Int) { lock.withLock { (asked, played) } }

    func start(rate: Double) async -> Bool {
        lock.withLock { if rate > 0 { self.rate = rate } }
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            Ear.audioQueue.async {
                self.wanted = true
                done.resume(returning: self.build(clearing: true) || self.build(clearing: false))
            }
        }
    }

    func stop() {
        lock.withLock {
            request?.endAudio()
            request = nil
            holding = false
            held = []
        }
        hush()
        Ear.audioQueue.async {
            self.wanted = false
            self.tearDown()
            self.ear.reset()
            self.voice.reset()
        }
    }

    /// Telefonen har gett appen ljudet, eller tagit det för något annat. Utan det går motorn inte att starta.
    func activation(_ on: Bool) {
        Ear.audioQueue.async {
            self.allowed = on
            self.repair(tries: 6)
        }
    }

    // MARK: Mikrofonen

    func mute(_ on: Bool) {
        lock.withLock {
            muted = on
            if on { held = [] }
        }
        if on { ear.set(0) }
    }

    /// Repliken är slut. Det som sägs härefter sparas till nästa.
    func hold() {
        lock.withLock {
            request?.endAudio()
            request = nil
            if !holding { held = [] }
            holding = true
        }
    }

    func feed(_ next: SFSpeechAudioBufferRecognitionRequest) {
        lock.withLock {
            request?.endAudio()
            for buffer in held { next.append(buffer) }
            held = []
            holding = false
            request = next
        }
    }

    private func hear(_ buffer: AVAudioPCMBuffer) {
        let on: Bool = lock.withLock {
            guard !muted else { return false }
            if let request { request.append(buffer) }
            // Ungefär två sekunder räcker.
            else if holding, held.count < 100, let copy = buffer.copy() as? AVAudioPCMBuffer { held.append(copy) }
            return true
        }
        if on { ear.hear(buffer) }
    }

    // MARK: Rösten

    /// Svarar med bitens nummer.
    @discardableResult
    func play(_ buffer: AVAudioPCMBuffer) -> Int {
        let id: Int = lock.withLock {
            asked += 1
            return asked
        }
        Ear.audioQueue.async {
            self.track.append((id, buffer))
            self.schedule(id, buffer)
        }
        return id
    }

    /// Tystnar mitt i ordet.
    func hush() {
        lock.withLock { played = asked }
        Ear.audioQueue.async {
            self.round += 1
            self.track = []
            self.player?.stop()
            if self.engine?.isRunning == true { self.player?.play() }
        }
    }

    private func schedule(_ id: Int, _ buffer: AVAudioPCMBuffer) {
        // Står motorn still spelas biten när den är igång igen.
        guard let player, engine?.isRunning == true else { return }
        let round = round
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Ear.audioQueue.async { self?.finished(id, round) }
        }
    }

    private func finished(_ id: Int, _ round: Int) {
        guard round == self.round else { return }
        track.removeAll { $0.id <= id }
        lock.withLock { played = max(played, id) }
    }

    // MARK: Motorn

    /// `clearing`: iOS räknar bort Duets röst ur det mikrofonen hör.
    private func build(clearing: Bool) -> Bool {
        tearDown()
        guard let format else { return false }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if clearing {
            do { try input.setVoiceProcessingEnabled(true) } catch { return false }
            input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let sound = input.outputFormat(forBus: 0)
        guard sound.sampleRate > 0, sound.channelCount > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: sound) { [weak self] buffer, _ in self?.hear(buffer) }
        player.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in self?.voice.hear(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            return false
        }
        self.engine = engine
        self.player = player
        player.play()
        for (id, buffer) in track { schedule(id, buffer) }
        // Hörlurar, högtalare och bil byter ljudväg mitt i samtalet. Då stannar motorn.
        watching = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Ear.audioQueue.asyncAfter(deadline: .now() + 0.2) { self?.repair(tries: 6) }
        }
        return true
    }

    private func repair(tries: Int) {
        guard wanted, allowed, engine?.isRunning != true else { return }
        // Igenkänningen som pågår klarar inte det nya ljudets format. Det som sägs nu sparas till nästa.
        lock.withLock {
            request?.endAudio()
            request = nil
            held = []
            holding = true
        }
        if build(clearing: true) || build(clearing: false) {
            changed?(true)
        } else if tries > 1 {
            Ear.audioQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.repair(tries: tries - 1) }
        } else { changed?(false) }
    }

    private func tearDown() {
        if let watching { NotificationCenter.default.removeObserver(watching) }
        watching = nil
        round += 1
        player?.removeTap(onBus: 0)
        player?.stop()
        player = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

// MARK: Örat

/// Lyssnar hela samtalet. Bara taligenkänningen byts mellan replikerna, så att inget ord tappas.
@MainActor @Observable
final class CallEar {
    private(set) var words: [String] = []
    /// Igenkänningen slutade av sig själv.
    private(set) var ended = false
    @ObservationIgnored private(set) var began = 0.0
    @ObservationIgnored private let audio: CallAudio
    @ObservationIgnored private var transcript = Transcript()
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var turn = 0

    init(_ audio: CallAudio) { self.audio = audio }

    func open(rate: Double) async throws {
        // Ligger appen i bakgrunden kan iOS inte fråga.
        if !Ear.permitted {
            guard UIApplication.shared.applicationState == .active, await Ear.allowed() else { throw Ear.Problem.notAllowed }
        }
        guard let recognizer = Ear.recognizer("sv-SE"), recognizer.isAvailable else { throw Ear.Problem.deaf }
        self.recognizer = recognizer
        let works = await audio.start(rate: rate)
        if Task.isCancelled {
            close()
            throw CancellationError()
        }
        guard works else { throw Ear.Problem.unavailable }
        listen()
    }

    /// Börjar på en ny replik.
    func listen() {
        turn += 1
        let current = turn
        task?.cancel()
        task = nil
        transcript = Transcript()
        words = []
        ended = false
        began = ProcessInfo.processInfo.systemUptime
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        // Finns språket i telefonen så lämnar ljudet den aldrig.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        audio.feed(request)
        task = recognizer.recognitionTask(with: request, resultHandler: Ear.results { [weak self] text, first, closes, ended in
            guard let self, self.turn == current else { return }
            if let text {
                self.transcript.hear(text, closes: closes, firstSound: first)
                self.words = self.transcript.words
            }
            if ended { self.ended = true }
        })
    }

    /// Väntar in de sista orden och börjar sedan på nästa replik.
    func take() async -> [String] {
        let current = turn
        audio.hold()
        for _ in 0..<24 where current == turn && !ended {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        }
        guard current == turn else { return [] }
        let said = words
        listen()
        return said
    }

    /// Ljudet har fått ett nytt format, och det klarar inte den igenkänning som pågår.
    func soundChanged() { if words.isEmpty { listen() } else { ended = true } }

    func close() {
        turn += 1
        task?.cancel()
        task = nil
        recognizer = nil
        audio.stop()
        words = []
    }
}

// MARK: Rösten

/// Ljudet från servern: åtta bitar per värde, som i telefonnätet.
enum MuLaw {
    static let table: [Float] = (0..<256).map { byte in
        let bits = ~byte & 0xff
        let size = (((bits & 15) << 3) + 132) << ((bits >> 4) & 7)
        return Float(bits & 0x80 != 0 ? 132 - size : size - 132) / 32_768
    }

    static func buffer(_ bytes: [UInt8], _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !bytes.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(bytes.count)),
              let out = buffer.floatChannelData?[0] else { return nil }
        for (index, byte) in bytes.enumerated() { out[index] = table[Int(byte)] }
        buffer.frameLength = AVAudioFrameCount(bytes.count)
        return buffer
    }
}

/// Läser upp mening för mening genom samma motor som mikrofonen.
@MainActor
final class CallMouth {
    /// En mening på väg från rösten till motorn. Rörs också av röstens egen tråd.
    private final class Sentence: @unchecked Sendable {
        let text: String
        let start = ProcessInfo.processInfo.systemUptime
        private let format: AVAudioFormat
        private let lock = NSLock()
        private var stopped = false
        private var converter: AVAudioConverter?

        init(_ text: String, _ format: AVAudioFormat) {
            self.text = text
            self.format = format
        }

        var cancelled: Bool { lock.withLock { stopped } }
        func cancel() { lock.withLock { stopped = true } }

        /// Under samma lås som avbrottet, så att ingen bit kommer efter att Duet har tystnat.
        func play(_ buffer: AVAudioPCMBuffer, _ audio: CallAudio) -> Int? { lock.withLock { stopped ? nil : audio.play(buffer) } }

        /// Rösten kommer i sitt eget format, och bufferten återanvänds kanske.
        func fit(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            if converter == nil { converter = AVAudioConverter(from: buffer.format, to: format) }
            guard let converter else { return nil }
            let room = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
            var given = false
            var problem: NSError?
            converter.convert(to: out, error: &problem) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return buffer
            }
            return problem == nil && out.frameLength > 0 ? out : nil
        }
    }

    private let audio: CallAudio
    /// Servern när rösten kommer därifrån. Utan den, eller när den inte svarar, talar telefonens egen röst.
    var cloud: Server?
    private var loading: Task<Void, Never>?
    private var misses = 0
    private lazy var synthesizer = AVSpeechSynthesizer()
    /// Tar över om rösten inte går att spela genom motorn.
    private lazy var spare = Mouth()
    private(set) var spared = false
    private var waiting: [String] = []
    private var writing: Sentence?
    private var heard = false
    private var marks: [(id: Int, text: String)] = []
    /// Meningen som hörs just nu.
    private var current: String?
    private var fresh: [String] = []
    private var last = (played: 0, at: 0.0)

    init(_ audio: CallAudio) { self.audio = audio }

    nonisolated static let cloudRate = 24_000.0
    static var rate: Double { Mouth.voice("sv-SE")?.audioFileSettings[AVSampleRateKey] as? Double ?? 22_050 }
    var rate: Double { cloud == nil ? Self.rate : Self.cloudRate }

    var busy: Bool {
        if spared { return spare.busy }
        let progress = audio.progress
        return writing != nil || !waiting.isEmpty || progress.asked > progress.played
    }
    var level: Double {
        guard busy else { return 0.1 }
        return spared ? spare.level : 0.12 + 0.88 * audio.voice.value
    }

    /// Den vanliga rösten, utan motorn. För besked när mikrofonen inte går att starta.
    func useSpare() {
        guard !spared else { return }
        // Det som inte har hörts till slut sägs om.
        let left = [current].compactMap { $0 } + marks.map(\.text) + [heard ? nil : writing?.text].compactMap { $0 } + waiting
        stop()
        spared = true
        for text in left { say(text) }
    }

    func reset() {
        stop()
        spared = false
        cloud = nil
        misses = 0
    }

    func say(_ text: String) {
        if spared {
            fresh.append(text)
            return spare.say(text)
        }
        if !busy { last = (audio.progress.played, ProcessInfo.processInfo.systemUptime) }
        waiting.append(text)
        next()
    }

    func stop() {
        waiting = []
        marks = []
        fresh = []
        current = nil
        if spared { spare.stop() }
        loading?.cancel()
        loading = nil
        if let writing {
            writing.cancel()
            self.writing = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
        audio.hush()
    }

    /// Meningarna som har börjat höras sedan sist. Körs ofta, och ser också till att inget fastnar.
    func started() -> [String] {
        defer { fresh = [] }
        if spared {
            if spare.stalled { stop() }
            return fresh
        }
        let now = ProcessInfo.processInfo.systemUptime
        let played = audio.progress.played
        if played != last.played || !busy { last = (played, now) }
        while let mark = marks.first, played >= mark.id - 1 {
            current = mark.text
            fresh.append(mark.text)
            marks.removeFirst()
        }
        if !busy { current = nil }
        if let writing, loading != nil {
            // Nätet: inget ljud alls, eller tyst mitt i meningen.
            let progress = audio.progress
            let dry = heard && progress.asked == progress.played && now - last.at > 2
            let mute = !heard && now - writing.start > 2.5
            if dry || mute {
                fallBack(writing)
                return fresh
            }
        }
        // Längre än de åtta sekunder ett alarm får låna ljudet.
        if let writing, loading == nil, !heard, now - writing.start > 3 { useSpare() } else if now - last.at > 10 { useSpare() }
        return fresh
    }

    private func next() {
        guard writing == nil, !waiting.isEmpty else { return }
        guard let format = audio.format else { return useSpare() }
        let sentence = Sentence(waiting.removeFirst(), format)
        if let cloud, misses < 2 { fetch(sentence, cloud) } else { write(sentence) }
    }

    /// Meningen från servern. Den hämtas fortare än den spelas, så nästa hinner bli klar i god tid.
    private func fetch(_ sentence: Sentence, _ cloud: Server) {
        writing = sentence
        heard = false
        loading = Task { [audio] in
            let whole = await Self.load(sentence, cloud, audio) { [weak self] id in
                guard let self, self.writing === sentence else { return }
                self.heard = true
                self.marks.append((id, sentence.text))
            }
            guard writing === sentence else { return }
            guard whole, heard else { return fallBack(sentence) }
            loading = nil
            writing = nil
            misses = 0
            next()
        }
    }

    /// Rösten på servern svarade inte. Telefonen tar meningen i stället, och resten av samtalet om det händer igen.
    private func fallBack(_ sentence: Sentence) {
        misses += 1
        sentence.cancel()
        loading?.cancel()
        loading = nil
        guard let format = audio.format else { return useSpare() }
        // Hann den börja höras sägs den om, men den räknas bara en gång.
        write(Sentence(sentence.text, format), again: heard)
    }

    /// Sant när hela meningen kom fram.
    nonisolated private static func load(_ sentence: Sentence, _ cloud: Server, _ audio: CallAudio, began: @escaping @MainActor (Int) -> Void) async -> Bool {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: cloudRate, channels: 1, interleaved: false) else { return false }
        var part: [UInt8] = []
        var first = true
        func pass() async -> Bool {
            guard let sound = MuLaw.buffer(part, format), let ready = sentence.fit(sound), let id = sentence.play(ready, audio) else { return false }
            part.removeAll(keepingCapacity: true)
            if first {
                first = false
                await began(id)
            }
            return true
        }
        do {
            for try await byte in try await cloud.stream("POST", "/api/rost/las", ["text": sentence.text]) {
                part.append(byte)
                // Lite extra i början, så att ett ryckigt nät inte hörs. Sedan en tjugondels sekund i taget.
                if part.count == (first ? 3_600 : 1_200) { guard await pass() else { return false } }
            }
            if !part.isEmpty { return await pass() }
            return !first
        } catch { return false }
    }

    private func write(_ sentence: Sentence, again: Bool = false) {
        writing = sentence
        heard = false
        let utterance = AVSpeechUtterance(string: sentence.text)
        utterance.voice = Mouth.voice("sv-SE")
        synthesizer.write(utterance, toBufferCallback: Self.writer(sentence, audio) { [weak self] id in
            guard let self, self.writing === sentence else { return }
            if let id {
                self.heard = true
                if !again { self.marks.append((id, sentence.text)) }
            } else {
                // Kom det inget ljud alls är det något fel på vägen.
                guard self.heard else { return self.useSpare() }
                self.writing = nil
                self.next()
            }
        })
    }

    /// Körs på röstens egen tråd. `news` får numret på meningens första bit, och till sist nil.
    nonisolated private static func writer(_ sentence: Sentence, _ audio: CallAudio, news: @escaping @MainActor (Int?) -> Void) -> AVSpeechSynthesizer.BufferCallback {
        let first = OSAllocatedUnfairLock(initialState: true)
        return { buffer in
            guard !sentence.cancelled else { return }
            guard let sound = buffer as? AVAudioPCMBuffer, sound.frameLength > 0 else {
                Task { @MainActor in news(nil) }
                return
            }
            guard let ready = sentence.fit(sound) else { return }
            guard let id = sentence.play(ready, audio) else { return }
            let begins = first.withLock { value in
                defer { value = false }
                return value
            }
            if begins { Task { @MainActor in news(id) } }
        }
    }
}
