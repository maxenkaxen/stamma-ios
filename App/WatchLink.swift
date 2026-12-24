import AVFoundation
import CoreBluetooth
import Speech
import SwiftUI
import UIKit

/// Bryggan till klockan. Klockan skickar ljud, telefonen gör det till text och frågar servern, och svaret växer fram
/// på handleden. Fungerar även när telefonen ligger låst i fickan. Avstängd tills man slår på den.
@MainActor @Observable
final class WatchLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = WatchLink()

    static let service = CBUUID(string: "B41C5A01-6F0D-4C57-9A3E-5D2F7C1E8A10")
    /// Klockan till telefonen.
    static let speech = CBUUID(string: "B41C5A02-6F0D-4C57-9A3E-5D2F7C1E8A10")
    /// Telefonen till klockan.
    static let reply = CBUUID(string: "B41C5A03-6F0D-4C57-9A3E-5D2F7C1E8A10")

    private enum Key {
        static let on = "klocka.pa"
        static let device = "klocka.enhet"
        static let trusted = "klocka.godkand"
        static let log = "klocka.logg"
        static let aloud = "klocka.hogt"
        static let notices = "klocka.notiser"
    }
    nonisolated private static let restoreId = "se.stamma.klocka"

    private(set) var enabled = UserDefaults.standard.bool(forKey: Key.on)
    private(set) var status = "Av"
    private(set) var digits: String?
    private(set) var incoming = false
    private(set) var awaitingCode = false
    private(set) var trusted = UserDefaults.standard.string(forKey: Key.trusted)
    private(set) var log: [String] = UserDefaults.standard.stringArray(forKey: Key.log) ?? []
    var aloud = UserDefaults.standard.object(forKey: Key.aloud) as? Bool ?? true {
        didSet { UserDefaults.standard.set(aloud, forKey: Key.aloud) }
    }

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var device: CBPeripheral?
    @ObservationIgnored private var output: CBCharacteristic?
    @ObservationIgnored private var writes: [Data] = []
    @ObservationIgnored private var probes = 0
    @ObservationIgnored private var receiver: WatchReceiver?
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var retrying: Task<Void, Never>?

    // Tråden som klockan pratar i
    @ObservationIgnored private var thread = ChatThread.mainID
    @ObservationIgnored private var listed: [String] = []

    // Förslag
    @ObservationIgnored private var challenge: (watch: String, digits: String, expires: Date)?
    @ObservationIgnored private var proposal: WatchProposal?
    @ObservationIgnored private var lastShown: String?
    @ObservationIgnored private var errandTask: Task<Void, Never>?

    // Notiser
    @ObservationIgnored private var noticing: Task<Void, Never>?
    @ObservationIgnored private var delivering: Task<Void, Never>?
    @ObservationIgnored private var lastWake = Date.distantPast
    @ObservationIgnored private var beating: Task<Void, Never>?
    @ObservationIgnored private var complained = Date.distantPast
    /// När telefonen senast frågade servern för klockans skull.
    private(set) var checked: Date?
    /// Notiser på väg till klockan, tills den har kvitterat.
    @ObservationIgnored private var inFlight: Set<String> = []

    // Ett pågående tal
    @ObservationIgnored private var decoder = WatchAudio()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognition: SFSpeechRecognitionTask?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var released: Date?
    @ObservationIgnored private var bytes = 0
    @ObservationIgnored private var nextSeq: UInt8 = 0
    @ObservationIgnored private var lost = 0
    @ObservationIgnored private var partial = ""
    @ObservationIgnored private var patience: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var background: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let mouth = Mouth()
    @ObservationIgnored private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    // MARK: Start och stopp

    /// Körs när appen startar, även när iOS väcker den i bakgrunden för klockans skull.
    func resume(_ launch: [UIApplication.LaunchOptionsKey: Any]?) {
        if ProcessInfo.processInfo.arguments.contains("-demo") { return }
        if enabled { start() }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Key.on)
        if on {
            SFSpeechRecognizer.requestAuthorization { _ in }
            LocalAlerts.prepare()
            start()
        } else {
            beating?.cancel()
            disconnect()
            central?.delegate = nil
            central = nil
            status = "Av"
        }
    }

    func unpair() {
        setEnabled(false)
        revoke()
        thread = ChatThread.mainID
        listed = []
        UserDefaults.standard.removeObject(forKey: Key.notices)
        UserDefaults.standard.removeObject(forKey: Key.device)
    }

    private func start() {
        guard central == nil else { return }
        status = "Startar Bluetooth"
        central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreId,
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    private func disconnect() {
        retrying?.cancel()
        digits = nil
        receiver?.close()
        receiver = nil
        incoming = false
        central?.stopScan()
        if let device {
            device.delegate = nil
            central?.cancelPeripheralConnection(device)
        }
        device = nil
        output = nil
        writes.removeAll()
        lostNotices()
        cancelSpeech()
    }

    func searchAgain() {
        guard enabled else { return }
        disconnect()
        UserDefaults.standard.removeObject(forKey: Key.device)
        status = "Letar efter klockan"
        if let central, central.state == .poweredOn { central.scanForPeripherals(withServices: [Self.service]) } else { start() }
    }

    func listenForWatch() {
        guard enabled else { return }
        disconnect()
        incoming = true
        openReceiver(bridged: false)
    }

    private func openReceiver(bridged: Bool) {
        let receiver = WatchReceiver()
        self.receiver = receiver
        receiver.open(self, bridged: bridged)
    }

    private func closeBridge() {
        guard !incoming, let receiver else { return }
        receiver.close()
        self.receiver = nil
        digits = nil
    }

    func confirm() { receiver?.accept() }

    func state(_ text: String, digits: String? = nil) {
        guard receiver != nil else { return }
        self.digits = digits
        status = text
        note(text)
    }

    /// Klockan kan nu ta emot. Telefonen hämtar det som hänt sedan sist.
    func ready() { wake(force: true) }

    // MARK: Bluetooth. Alla svar kommer på huvudtråden, eftersom kön är nil.

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let found = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
        MainActor.assumeIsolated {
            guard central === self.central, enabled, !incoming, let found else { return }
            device = found
            found.delegate = self
            note("iOS återställde kopplingen")
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            guard central === self.central, enabled, !incoming else { return }
            switch state {
            case .poweredOn: find()
            case .unauthorized: status = "Tillåt Bluetooth för Duet i Inställningar"
            case .poweredOff: status = "Bluetooth är avstängt"
            default: status = "Bluetooth är inte redo"
            }
        }
    }

    private func find() {
        guard let central else { return }
        if let device {
            if device.state == .connected { discover(device) } else { connect(device) }
            return
        }
        if let raw = UserDefaults.standard.string(forKey: Key.device), let id = UUID(uuidString: raw),
           let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(known)
        } else if let linked = central.retrieveConnectedPeripherals(withServices: [Self.service]).first {
            connect(linked)
        }
        central.scanForPeripherals(withServices: [Self.service])
        if device == nil { status = "Letar efter klockan" }
    }

    /// Utan tidsgräns: iOS ansluter själv när klockan dyker upp, även med appen i bakgrunden.
    private func connect(_ found: CBPeripheral) {
        if let old = device, old.identifier != found.identifier {
            old.delegate = nil
            central?.cancelPeripheralConnection(old)
            dropped()
        }
        retrying?.cancel()
        device = found
        found.delegate = self
        status = "Väntar på klockan"
        if found.state == .connected { discover(found) } else { central?.connect(found) }
    }

    private func dropped() {
        closeBridge()
        output = nil
        writes.removeAll()
        lostNotices()
        cancelSpeech()
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover found: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated {
            guard central === self.central, enabled, !incoming else { return }
            central.stopScan()
            if device === found, found.state == .connecting { return }
            note("Hittade klockan")
            connect(found)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        MainActor.assumeIsolated {
            guard central === self.central, connected === device, !incoming else { return }
            central.stopScan()
            discover(connected)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect failed: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard central === self.central, failed === device else { return }
            note("Kunde inte ansluta. " + (error?.localizedDescription ?? ""))
            reconnect(failed)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral gone: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard central === self.central, gone === device, gone.state == .disconnected else { return }
            note("Klockan kopplade ner")
            dropped()
            reconnect(gone)
        }
    }

    private func reconnect(_ found: CBPeripheral) {
        guard enabled, !incoming, let central, central.state == .poweredOn else { return }
        connect(found)
        central.scanForPeripherals(withServices: [Self.service])
    }

    private func discover(_ connected: CBPeripheral) {
        retrying?.cancel()
        attempts = 0
        output = nil
        writes.removeAll()
        lostNotices()
        probes = 0
        connected.delegate = self
        status = "Söker Duet på klockan"
        connected.discoverServices([Self.service])
    }

    /// Klockan kan vara ansluten innan Duet har startat på den. Först snabba försök, sedan var 20:e sekund.
    private func again(_ found: CBPeripheral, _ reason: String) {
        if attempts < 3 || attempts % 10 == 0 { note(reason) }
        retrying?.cancel()
        attempts += 1
        status = attempts <= 3 ? "Söker igen" : "Öppna Duet på klockan en gång."
        let delay = attempts <= 3 ? attempts : 20
        retrying = Task { [weak self, weak found] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, let found, found === self.device, found.state == .connected else { return }
            found.discoverServices(nil)
        }
    }

    nonisolated func peripheral(_ found: CBPeripheral, didModifyServices invalidated: [CBService]) {
        MainActor.assumeIsolated {
            guard found === device, found.state == .connected, receiver == nil else { return }
            if output == nil || invalidated.contains(where: { $0.uuid == Self.service }) { discover(found) }
        }
    }

    nonisolated func peripheral(_ found: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard found === device, found.state == .connected else { return }
            if error == nil, let service = found.services?.first(where: { $0.uuid == Self.service }) {
                return found.discoverCharacteristics([Self.speech, Self.reply], for: service)
            }
            // iPhone ser inte klockans tjänst, men länken står. Då öppnar telefonen tjänsten åt klockan.
            retrying?.cancel()
            UserDefaults.standard.set(found.identifier.uuidString, forKey: Key.device)
            guard receiver == nil else { return }
            note("Ansluten. Klockan använder telefonens tjänst.")
            openReceiver(bridged: true)
        }
    }

    nonisolated func peripheral(_ found: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard found === device, service.uuid == Self.service else { return }
            if let error { return again(found, error.localizedDescription) }
            let all = service.characteristics ?? []
            guard let sound = all.first(where: { $0.uuid == Self.speech && $0.properties.contains(.notify) }),
                  let answer = all.first(where: { $0.uuid == Self.reply && $0.properties.contains(.write) }) else {
                return again(found, "Klockan saknar ljud eller svar.")
            }
            output = answer
            status = "Ansluter ljudet"
            if sound.isNotifying { connected(found); ready() } else { found.setNotifyValue(true, for: sound) }
        }
    }

    nonisolated func peripheral(_ found: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard found === device, characteristic.uuid == Self.speech else { return }
            if let error { return again(found, "Ljudet: " + error.localizedDescription) }
            guard characteristic.isNotifying else { return again(found, "Ljudet kopplades från.") }
            connected(found)
        }
    }

    private func connected(_ found: CBPeripheral) {
        retrying?.cancel()
        closeBridge()
        UserDefaults.standard.set(found.identifier.uuidString, forKey: Key.device)
        status = "Redo. Håll in på klockan och prata."
        note("Klockan är ansluten")
    }

    nonisolated func peripheral(_ found: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard found === device, receiver == nil, characteristic.uuid == Self.speech, error == nil, let data = characteristic.value else { return }
            // Klockan hittar telefonen med två prov innan den kan ta emot svar.
            if data.count == 1, data.first == 0 {
                probes += 1
                if probes == 2 { ready() }
                return
            }
            receive(data)
        }
    }

    nonisolated func peripheral(_ found: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard found === device, characteristic === output, !writes.isEmpty else { return }
            writes.removeFirst()
            if writes.isEmpty, error == nil { inFlight = [] }
            if let error {
                writes.removeAll()
                lostNotices()
                proposal = nil
                note("Svaret nådde inte klockan. " + error.localizedDescription)
            } else if let next = writes.first {
                found.writeValue(next, for: characteristic, type: .withResponse)
            }
        }
    }

    /// Den anslutna klockan, oavsett väg. Nil när inget kan nå den.
    private var watchID: String? {
        if let receiver { return receiver.approvedWatch?.uuidString }
        guard let device, device.state == .connected, output != nil else { return nil }
        return device.identifier.uuidString
    }

    private func send(_ kind: Character, _ text: String) {
        if let receiver { return receiver.send(kind, text) }
        guard let device, let output, device.state == .connected else { return }
        // Klockan tar bara emot skrivningar med offset noll, alltså högst en ATT-ram.
        let room = min(512, device.maximumWriteValueLength(for: .withoutResponse), device.maximumWriteValueLength(for: .withResponse))
        let idle = writes.isEmpty
        writes.append(contentsOf: WatchText.frames(kind, text, limit: room))
        if idle, let first = writes.first { device.writeValue(first, for: output, type: .withResponse) }
    }

    func receive(_ data: Data) {
        guard enabled, watchID != nil, let packet = WatchPacket(data) else { return }
        switch packet {
        case .start: begin()
        case .audio(let seq, let adpcm): hear(seq, adpcm)
        case .end: end()
        case .ping:
            KeepAwake.shared.nudge()
            wake()
            beat()
        case .openNotice(let id): openNotice(id)
        case .noticeShown(let code): if code != 0 { note("Klockan kunde inte visa notisen (fel \(code))") }
        case .reset:
            cancelSpeech()
            thread = ChatThread.mainID
            send("A", "Nu pratar vi i Allt igen.")
        case .stop: stopAnswer()
        case .threads: listThreads()
        case .choose(let row): if listed.indices.contains(row) { thread = listed[row] }
        case .first, .next: showProposal(next: packet == .next)
        case .decide(let tag, let yes): decide(tag, yes)
        }
    }

    // MARK: Trådar

    /// Ett ärende i taget åt klockan, med bakgrundstid så att det hinner klart när telefonen är låst.
    private func errand(_ work: @escaping @MainActor (Server) async throws -> Void) {
        guard errandTask == nil else { return }
        guard let server = Keychain.load() else { return send("F", "Koppla Duet i mobilen först.") }
        errandTask = Task {
            let time = Errand("klocka")
            defer {
                time.end()
                if !Task.isCancelled { errandTask = nil }
            }
            do {
                try Task.checkCancellation()
                try await work(server)
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                send("F", (error as? LocalizedError)?.errorDescription ?? "Det gick inte. Prova igen.")
            }
        }
    }

    private func sorted(_ threads: [ChatThread]) -> [ChatThread] {
        threads.sorted { a, b in a.main != b.main ? a.main : a.updatedAt > b.updatedAt }
    }

    private func listThreads() {
        errand { [self] server in
            let rows = Array(sorted(try await server.state().threads).prefix(6))
            try Task.checkCancellation()
            listed = rows.map(\.id)
            send("L", WatchText.threads(rows))
        }
    }

    // MARK: Förslag. Klockan måste godkännas med en kod innan den får svara ja.

    func revoke() {
        errandTask?.cancel()
        errandTask = nil
        UserDefaults.standard.removeObject(forKey: Key.trusted)
        WatchReceiver.forgetWatch()
        trusted = nil
        proposal = nil
        challenge = nil
        awaitingCode = false
    }

    func authorize(_ input: String) {
        guard let challenge, let id = watchID, challenge.watch == id else { return }
        self.challenge = nil
        awaitingCode = false
        guard challenge.expires > Date(), input == challenge.digits else {
            status = "Fel eller för gammal kod. Öppna förslagen på klockan igen."
            return send("A", "Öppna förslagen igen för en ny kod.")
        }
        trusted = id
        UserDefaults.standard.set(id, forKey: Key.trusted)
        status = "Klockan får svara på förslag"
        showProposal(next: false)
    }

    private func isTrusted() -> Bool {
        guard let id = watchID else { return false }
        if trusted == id { return true }
        let digits = String(Int.random(in: 100_000...999_999))
        challenge = (id, digits, Date().addingTimeInterval(90))
        awaitingCode = true
        status = "Skriv in koden från klockan under Inställningar, Fler enheter, Klockan."
        send("V", digits)
        return false
    }

    private func waiting(_ server: Server) async throws -> [Message] {
        var found: [Message] = []
        for thread in try await server.state().threads where thread.needs {
            let page = try await server.open(thread.id)
            found += page.messages.filter { $0.sort == .approve && $0.state == nil }
        }
        return found.sorted { $0.at < $1.at }
    }

    private func showProposal(next: Bool) {
        proposal = nil
        guard isTrusted() else { return }
        errand { [self] server in
            let all = try await waiting(server)
            try Task.checkCancellation()
            guard let id = watchID, trusted == id else { return }
            guard !all.isEmpty else { return send("A", "Inget väntar på dig.") }
            var index = 0
            if next, let lastShown, let old = all.firstIndex(where: { $0.id == lastShown }) { index = (old + 1) % all.count }
            lastShown = all[index].id
            guard let shown = WatchProposal(all[index], index: index, total: all.count, now: Date()) else {
                return send("B", "\(index + 1)/\(all.count) Öppna det här i mobilen.")
            }
            proposal = shown
            send("C", shown.packet)
        }
    }

    private func decide(_ tag: String, _ yes: Bool) {
        let shown = proposal
        proposal = nil
        guard isTrusted() else { return }
        errand { [self] server in
            let current = try await waiting(server).first { $0.id == shown?.message.id }
            try Task.checkCancellation()
            guard let id = watchID, trusted == id else { return }
            guard let shown, shown.accepts(tag, current: current, now: Date()) else {
                return send("A", "Förslaget har ändrats eller gått ut. Öppna det igen.")
            }
            let reply = try await server.act(shown.message.id, ["state": yes ? "yes" : "no"])
            try Task.checkCancellation()
            send("A", reply.message.state == "yes" ? "Godkänt" : reply.message.state == "no" ? "Nekat" : "Se resultatet i mobilen.")
        }
    }

    // MARK: Notiser

    /// Klockan väcker telefonen med jämna mellanrum. Då hämtas det som är nytt, högst var 30:e sekund.
    private func wake(force: Bool = false) {
        // Hålls appen vaken kommer nyheterna direkt ändå.
        guard UIApplication.shared.applicationState != .active, !KeepAwake.shared.alive || force, watchID != nil, noticing == nil, force || Date().timeIntervalSince(lastWake) >= 30, let server = Keychain.load() else { return }
        lastWake = Date()
        noticing = Task {
            let time = Errand("notiser")
            defer {
                time.end()
                if !Task.isCancelled { noticing = nil }
            }
            guard let news = try? await server.notices(seen: seenNews), !Task.isCancelled else { return }
            checked = Date()
            if let call = news.samtal { await Phone.shared.ring(call) }
            await deliver(news.notiser)
        }
    }

    var seenNews: [String] { NewsLog.shared.finished(withWatch: watchID != nil) }

    private func lostNotices() {
        for id in inFlight { NewsLog.shared.failed(id, .watch) }
        inFlight = []
    }

    /// Ett samtal eller alarm bryter uppläsningen.
    func hush() { mouth.stop() }

    /// Visar nyheter i telefonen och på klockan. En omgång i taget, för de kan komma från två håll.
    func deliver(_ notices: [Notice]) async {
        guard !notices.isEmpty else { return }
        let before = delivering
        let mine = Task {
            await before?.value
            let time = Errand("visa")
            defer { time.end() }
            for notice in notices.sorted(by: { $0.at < $1.at }) { await show(notice) }
        }
        delivering = mine
        await mine.value
    }

    private func show(_ notice: Notice) async {
        let news = NewsLog.shared
        if news.isOld(notice.threadId, notice.at) { return news.add(notice.id, .phone, .watch) }
        // Stör inte mitt i ett tal eller ett svar.
        var waited = 0
        while request != nil || asking != nil, waited < 120 {
            try? await Task.sleep(for: .seconds(1))
            waited += 1
        }
        // Mycket kan ha hänt under väntan: appen öppnad, svaret läst på klockan eller telefonen frånkopplad.
        guard Keychain.load() != nil, UIApplication.shared.applicationState != .active else { return }
        if !news.has(notice.id, .phone) {
            await LockScreen.shared.tell(notice.threadId, title: notice.title, body: notice.body, needs: notice.needs, id: notice.id)
        }
        if watchID != nil, !news.has(notice.id, .watch) {
            news.add(notice.id, .watch)
            // Bara den vanliga kopplingen kvitterar varje skrivning.
            if receiver == nil { inFlight.insert(notice.id) }
            send("N", WatchText.notice(remember(notice.threadId), title: notice.title, body: notice.body))
        }
        try? await Task.sleep(for: .seconds(1.5))
    }

    /// Håller klockan och telefonen igång åt varandra. iOS ger ungefär en halv minut per väckning. Innan den är slut
    /// knackar telefonen på klockan, som svarar och väcker telefonen igen. På natten vilar båda.
    func beat() {
        beating?.cancel()
        beating = nil
        guard !KeepAwake.shared.alive, watchID != nil, UIApplication.shared.applicationState != .active, Calendar.current.component(.hour, from: Date()) >= 6 else { return }
        beating = Task {
            let time = Errand("puls")
            defer { time.end() }
            let began = Date()
            while Date().timeIntervalSince(began) < 55, UIApplication.shared.backgroundTimeRemaining > 6 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled, !KeepAwake.shared.alive, UIApplication.shared.applicationState != .active else { return }
            let waited = Date().timeIntervalSince(began)
            guard waited >= 12 else {
                // Tätare än så skulle dra batteri. Då räcker klockans egen minut när den är vaken.
                if Date().timeIntervalSince(complained) > 3600 {
                    complained = Date()
                    note("iOS gav bara \(Int(waited)) sekunder i bakgrunden")
                }
                return
            }
            send("K", "1")
            // Skrivningen måste hinna iväg innan iOS pausar appen.
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Klockan får bara ett nummer. Vilken tråd det hör till stannar i telefonen.
    private func remember(_ thread: String) -> Int {
        var saved = UserDefaults.standard.stringArray(forKey: Key.notices) ?? []
        let base = UserDefaults.standard.integer(forKey: Key.notices + ".bas")
        saved.append(thread)
        let extra = max(0, saved.count - 30)
        saved.removeFirst(extra)
        UserDefaults.standard.set(saved, forKey: Key.notices)
        UserDefaults.standard.set(base + extra, forKey: Key.notices + ".bas")
        return base + extra + saved.count - 1
    }

    private func openNotice(_ id: Int) {
        let saved = UserDefaults.standard.stringArray(forKey: Key.notices) ?? []
        let place = id - UserDefaults.standard.integer(forKey: Key.notices + ".bas")
        let thread = saved.indices.contains(place) ? saved[place] : ChatThread.mainID
        if UIApplication.shared.applicationState == .active {
            if let url = URL(string: "stamma://trad/\(thread)") { LocalAlerts.open(url) }
        } else {
            // En app kan inte öppna sig själv. Ett tryck på notisen öppnar rätt tråd.
            Task { await LocalAlerts.notify(thread: thread, title: "Fortsätt i mobilen", body: "Tryck för att öppna tråden.") }
        }
    }

    // MARK: Ett tal

    private func begin() {
        errandTask?.cancel()
        errandTask = nil
        proposal = nil
        challenge = nil
        awaitingCode = false
        stopRecognition()
        asking?.cancel()
        asking = nil
        mouth.stop()
        turn += 1
        hold()
        stayAwake()
        decoder.reset()
        released = nil
        bytes = 0
        nextSeq = 0
        lost = 0
        partial = ""
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "sv-SE")), recognizer.isAvailable else {
            return fail("Taligenkänningen är inte tillgänglig.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        self.request = request
        let current = turn
        patience = Task {
            // Klockan spelar in högst 60 sekunder och tömmer sedan sin kö.
            do { try await Task.sleep(for: .seconds(110)) } catch { return }
            guard turn == current, released == nil else { return }
            stopRecognition()
            fail("Ljudet avbröts. Prova igen.")
        }
        recognition = recognizer.recognitionTask(with: request, resultHandler: Self.results(current))
    }

    /// Skapas utanför huvudtråden, eftersom taligenkänningen svarar på en egen tråd.
    nonisolated private static func results(_ turn: Int) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let final = result?.isFinal == true
            let text = result?.bestTranscription.formattedString
            let failed = error != nil
            Task { @MainActor in WatchLink.shared.recognized(turn, final: final, text: text, failed: failed) }
        }
    }

    private func hear(_ seq: UInt8, _ adpcm: Data) {
        guard let request, released == nil else { return }
        if seq != nextSeq { lost += Int(seq &- nextSeq) }
        nextSeq = seq &+ 1
        bytes += adpcm.count
        let samples = decoder.decode(adpcm)
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let out = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, sample) in samples.enumerated() { out[i] = Float(sample) / 32768 }
        request.append(buffer)
    }

    private func end() {
        guard request != nil, released == nil else { return }
        released = Date()
        let seconds = Double(bytes * 2) / 16_000
        note(String(format: "Hörde %.1f sekunder", seconds) + (lost > 0 ? ", \(lost) paket tappade" : ""))
        request?.endAudio()
        let current = turn
        patience?.cancel()
        patience = Task {
            // Kommer inget slutgiltigt resultat strax efteråt duger det senaste delresultatet.
            for pause in [1.2, 6.8] {
                do { try await Task.sleep(for: .seconds(pause)) } catch { return }
                guard turn == current, recognition != nil else { return }
                if !partial.isEmpty { return heard(partial) }
            }
            stopRecognition()
            fail("Jag hörde inget. Prova igen.")
        }
    }

    private func recognized(_ turn: Int, final: Bool, text: String?, failed: Bool) {
        guard turn == self.turn, recognition != nil else { return }
        if let text, !text.isEmpty { partial = text }
        guard final || failed else { return }
        if !partial.isEmpty {
            // Slutar igenkänningen före knappen behålls det som hörts tills den släpps.
            if released != nil { heard(partial) }
        } else if final || released != nil {
            stopRecognition()
            fail("Jag hörde inget. Prova igen.")
        }
    }

    private func stopRecognition() {
        patience?.cancel()
        let running = recognition
        recognition = nil
        request = nil
        running?.cancel()
    }

    private func heard(_ text: String) {
        stopRecognition()
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        send("T", words)
        let current = turn
        let place = thread
        asking = Task {
            await ask(words, in: place, turn: current)
            if turn == current { asking = nil }
        }
    }

    private func ask(_ text: String, in place: String, turn current: Int) async {
        guard current == turn, !Task.isCancelled else { return }
        guard let server = Keychain.load() else { return fail("Koppla Duet i mobilen först.") }
        var answer = ""
        var sent = Date.distantPast
        var finished = false
        do {
            let lines = try await server.stream("POST", "/api/klocka", ["text": text, "threadId": place])
            for try await line in lines.lines {
                guard current == turn else { return }
                guard let row = try? JSONDecoder().decode(WatchLine.self, from: Data(line.utf8)) else { continue }
                if let status = row.status { send("W", status) }
                if let words = row.text { answer = DocText.plain(words, limit: 500) }
                if row.klar == true {
                    finished = true
                    // Svaret läses på klockan, så det behöver inte komma som notis också.
                    if let id = row.id, row.needs == nil { NewsLog.shared.add(id, .phone, .watch) }
                    if row.needs != nil, answer.isEmpty { answer = "Du behövs. Svep åt vänster från start." }
                    break
                }
                // Bluetooth hinner med ungefär en uppdatering i sekunden utan att köa.
                if row.text != nil, Date().timeIntervalSince(sent) > 0.8 {
                    sent = Date()
                    send("P", answer)
                }
            }
        } catch ServerError.refused(404, _) {
            guard current == turn, !Task.isCancelled else { return }
            thread = ChatThread.mainID
            return fail("Tråden finns inte kvar. Nu pratar vi i Allt.")
        } catch {
            guard current == turn, !Task.isCancelled else { return }
            return fail((error as? ServerError)?.errorDescription ?? "Kontakten bröts. Svaret kommer i mobilen.")
        }
        guard current == turn, !Task.isCancelled else { return }
        guard finished, !answer.isEmpty else { return fail("Kontakten bröts. Svaret kommer i mobilen.") }
        send("S", answer)
        if aloud { await speak(answer) }
        guard current == turn else { return }
        release()
    }

    private func speak(_ text: String) async {
        // Används mikrofonen i appen just nu räcker texten på klockan.
        guard !KeepAwake.shared.taken(byOtherThan: self) else { return }
        KeepAwake.shared.borrow(self)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Ear.audioQueue.async {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try? session.setActive(true)
                done.resume()
            }
        }
        guard !Task.isCancelled else { return }
        mouth.say(text)
        let began = Date()
        while mouth.busy, Date().timeIntervalSince(began) < 180 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        mouth.stop()
    }

    /// Bakåt på klockan stoppar även arbetet på servern.
    private func stopAnswer() {
        let place = thread
        let working = asking != nil
        cancelSpeech()
        guard working, let server = Keychain.load() else { return }
        Task {
            let time = Errand("stopp")
            defer { time.end() }
            try? await server.stop(place)
        }
    }

    func cancelSpeech() {
        turn += 1
        noticing?.cancel()
        noticing = nil
        stopRecognition()
        asking?.cancel()
        asking = nil
        mouth.stop()
        errandTask?.cancel()
        errandTask = nil
        proposal = nil
        challenge = nil
        awaitingCode = false
        release()
    }

    private func fail(_ text: String) {
        note(text)
        send("F", text)
        release()
    }

    // MARK: Vaken i bakgrunden

    /// Tyst ljud medan telefonen tolkar och väntar. Utan det fryser iOS appen efter ungefär en halv minut.
    private func stayAwake() { KeepAwake.shared.hold(self) }

    private func hold() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "tal") {
            Task { @MainActor in WatchLink.shared.endHold() }
        }
    }

    /// Turen är slut: tystnaden stängs av och iOS får tillbaka sin bakgrundstid.
    private func release() {
        KeepAwake.shared.giveBack(self)
        endHold()
    }

    private func endHold() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func note(_ line: String) {
        log.insert(Date().formatted(.dateTime.hour().minute().second()) + "  " + line, at: 0)
        if log.count > 60 { log.removeLast(log.count - 60) }
        UserDefaults.standard.set(log, forKey: Key.log)
    }
}

struct WatchPage: View {
    @State private var code = ""
    private var link: WatchLink { WatchLink.shared }

    var body: some View {
        List {
            Group {
                Section {
                    Toggle("Använd klockan", isOn: Binding(get: { link.enabled }, set: { link.setEnabled($0) }))
                    Text(link.status).foregroundStyle(Look.muted)
                    if link.enabled, let checked = link.checked {
                        LabeledContent("Letade efter nytt", value: checked.formatted(date: .omitted, time: .standard))
                    }
                    if link.enabled {
                        if let digits = link.digits {
                            Text(digits).font(.largeTitle.monospacedDigit().weight(.medium)).frame(maxWidth: .infinity)
                            Button("Siffrorna stämmer") { link.confirm() }
                        }
                        Button("Sök på nytt", systemImage: "arrow.clockwise") { link.searchAgain() }
                        if !link.incoming {
                            Button("Anslut från klockan", systemImage: "applewatch.radiowaves.left.and.right") { link.listenForWatch() }
                        }
                    }
                } footer: {
                    Text("Öppna Duet på klockan. Håll in skärmen eller övre knappen, prata och släpp. Svep uppåt för trådar och åt vänster för det som väntar på ditt ja.")
                }
                if link.enabled {
                    Section {
                        Toggle("Läs upp svaret i telefonen", isOn: Binding(get: { link.aloud }, set: { link.aloud = $0 }))
                    }
                    if link.awaitingCode || link.trusted != nil { approval }
                    Section("Logg") {
                        if link.log.isEmpty { Text("Inget än").foregroundStyle(Look.muted) }
                        ForEach(Array(link.log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .navigationTitle("Klockan")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var approval: some View {
        Section("Godkänna från klockan") {
            if link.awaitingCode {
                TextField("Sex siffror från klockan", text: $code)
                    .keyboardType(.numberPad)
                    .onChange(of: code) {
                        let clean = String(code.filter(\.isNumber).prefix(6))
                        if code != clean { code = clean }
                    }
                Button("Tillåt den här klockan") {
                    link.authorize(code)
                    code = ""
                }
                .disabled(code.count != 6)
            }
            if link.trusted != nil {
                Button("Ta bort klockans åtkomst", role: .destructive) { link.revoke() }
            }
        }
    }
}
