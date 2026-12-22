import CoreBluetooth
import Foundation

/// Reservvägen när iOS redan känner klockan som ett annat tillbehör: då är telefonen Bluetooth-server.
/// Klockan måste godkännas en gång genom att siffrorna jämförs på båda skärmarna.
@MainActor
final class WatchReceiver: NSObject, CBPeripheralManagerDelegate {
    private static let knownKey = "klocka.kand"
    /// Telefonen håller redan länken till klockan, som använder tjänsten över den.
    private var bridged = false
    private weak var owner: WatchLink?
    private var radio: CBPeripheralManager?
    private var output: CBMutableCharacteristic?
    private var watch: CBCentral?
    private var approved = false
    private var queue: [Data] = []
    private var timeout: Task<Void, Never>?
    var approvedWatch: UUID? { approved ? watch?.identifier : nil }

    static func forgetWatch() { UserDefaults.standard.removeObject(forKey: knownKey) }

    func open(_ owner: WatchLink, bridged: Bool = false) {
        self.owner = owner
        self.bridged = bridged
        radio = CBPeripheralManager(delegate: self, queue: nil)
    }

    func close() {
        timeout?.cancel()
        watch = nil
        queue.removeAll()
        approved = false
        if let radio, radio.state == .poweredOn {
            radio.stopAdvertising()
            radio.removeAllServices()
        }
        radio?.delegate = nil
        radio = nil
        output = nil
        owner = nil
    }

    nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            guard peripheral === radio else { return }
            guard peripheral.state == .poweredOn else {
                reset()
                owner?.state("Väntar på Bluetooth")
                return
            }
            let input = CBMutableCharacteristic(type: WatchLink.speech, properties: [.write, .writeWithoutResponse],
                                                value: nil, permissions: [.writeEncryptionRequired])
            let reply = CBMutableCharacteristic(type: WatchLink.reply, properties: [.notify, .notifyEncryptionRequired],
                                                value: nil, permissions: [])
            output = reply
            let service = CBMutableService(type: WatchLink.service, primary: true)
            service.characteristics = [input, reply]
            peripheral.add(service)
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === radio else { return }
            if let error { owner?.state("Kunde inte öppna anslutningen. " + error.localizedDescription) } else { advertise() }
        }
    }

    private func advertise() {
        guard let radio, radio.state == .poweredOn, !radio.isAdvertising else { return }
        radio.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [WatchLink.service]])
        owner?.state(bridged ? "Ansluten. Öppna Stämma på klockan." : "Tryck på Sök iPhone på klockan. Ha den här sidan öppen.")
    }

    nonisolated func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === radio, let error else { return }
            owner?.state("Bluetooth kunde inte starta. " + error.localizedDescription)
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                                       didSubscribeTo characteristic: CBCharacteristic) {
        MainActor.assumeIsolated {
            // Samma klocka kan prenumerera igen efter ett avbrott som iOS inte rapporterade.
            guard peripheral === radio, characteristic.uuid == WatchLink.reply,
                  watch == nil || watch?.identifier == central.identifier else { return }
            if watch != nil { reset() }
            watch = central
            radio?.stopAdvertising()
            let digits = String(Int.random(in: 1000...9999))
            if UserDefaults.standard.string(forKey: Self.knownKey) == central.identifier.uuidString {
                welcomeBack(central.identifier, digits)
            } else {
                compare(digits)
            }
        }
    }

    /// Samma klocka som förut: inga siffror. Känner klockan inte igen telefonen visar den dem och man trycker en gång.
    private func welcomeBack(_ id: UUID, _ digits: String) {
        approved = true
        owner?.state("Redo. Visar klockan \(digits), tryck på klockan en gång.")
        send("K", digits)
        send("R", "")
        timeout = Task { [weak self] in
            for _ in 0..<3 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.watch?.identifier == id else { return }
                self.send("K", digits)
                self.send("R", "")
            }
            guard let self, self.watch?.identifier == id else { return }
            self.owner?.state("Redo. Håll in på klockan och prata.")
            self.owner?.ready()
        }
    }

    private func compare(_ digits: String) {
        owner?.state("Jämför siffrorna med klockan", digits: digits)
        send("P", digits)
        timeout = Task { [weak self] in
            // Klockan kan behöva ett ögonblick för att registrera lyssnaren.
            for _ in 0..<3 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, !self.approved else { return }
                self.send("P", digits)
            }
            do { try await Task.sleep(for: .seconds(39)) } catch { return }
            guard let self, !self.approved else { return }
            self.reset()
            self.advertise()
        }
    }

    func accept() {
        guard let watch, !approved, owner?.digits != nil else { return }
        timeout?.cancel()
        approved = true
        UserDefaults.standard.set(watch.identifier.uuidString, forKey: Self.knownKey)
        send("R", "")
        owner?.state("Redo. Håll in på klockan och prata.")
        owner?.ready()
    }

    private func reset() {
        timeout?.cancel()
        watch = nil
        approved = false
        queue.removeAll()
        owner?.cancelSpeech()
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                                       didUnsubscribeFrom characteristic: CBCharacteristic) {
        MainActor.assumeIsolated {
            guard peripheral === radio, central.identifier == watch?.identifier else { return }
            reset()
            advertise()
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        MainActor.assumeIsolated {
            guard let first = requests.first else { return }
            let known = requests.allSatisfy {
                $0.central.identifier == watch?.identifier && $0.characteristic.uuid == WatchLink.speech && $0.offset == 0
            }
            guard peripheral === radio, approved, watch != nil, known else {
                return peripheral.respond(to: first, withResult: .insufficientAuthorization)
            }
            guard requests.allSatisfy({ (1...512).contains($0.value?.count ?? 0) }) else {
                return peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
            }
            peripheral.respond(to: first, withResult: .success)
            for request in requests { if let data = request.value { owner?.receive(data) } }
        }
    }

    func send(_ kind: Character, _ text: String) {
        // Före godkännandet får bara siffrorna gå till klockan.
        guard let watch, approved || kind == "P" && text.count == 4 else { return }
        queue.append(contentsOf: WatchText.frames(kind, text, limit: watch.maximumUpdateValueLength))
        drain()
    }

    private func drain() {
        guard let radio, let output, let watch else { return }
        while let packet = queue.first {
            guard radio.updateValue(packet, for: output, onSubscribedCentrals: [watch]) else { break }
            queue.removeFirst()
        }
    }

    nonisolated func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated { if peripheral === radio { drain() } }
    }
}
