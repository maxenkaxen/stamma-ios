import AVFoundation
import Combine
import SwiftUI

// Duets röst i samtalen. Nyckeln till Fish Audio klistras in här och sparas bara på servern.

struct VoiceState: Codable, Equatable {
    struct Voice: Codable, Equatable, Identifiable {
        let id: String
        let namn: String
    }
    let kopplad: Bool
    let rost: String
    let roster: [Voice]
}

extension Server {
    func voice() async throws -> VoiceState { try JSONDecoder().decode(VoiceState.self, from: await load("GET", "/api/rost")) }
    func voice(_ body: [String: Any]) async throws -> VoiceState { try JSONDecoder().decode(VoiceState.self, from: await load("POST", "/api/rost", body)) }
    func forgetVoice() async throws -> VoiceState { try JSONDecoder().decode(VoiceState.self, from: await load("DELETE", "/api/rost")) }
    func voiceSample(_ id: String) async throws -> Data { try await load("GET", "/api/rost/prov/\(id)") }
}

/// Spelar ett röstprov, även när telefonen står på ljudlöst.
@MainActor @Observable
final class VoiceSample: NSObject, AVAudioPlayerDelegate {
    private(set) var playing: String?
    @ObservationIgnored private var player: AVAudioPlayer?

    func play(_ id: String, _ data: Data) async {
        stop()
        guard !Phone.shared.live, !Task.isCancelled, let player = try? AVAudioPlayer(data: data) else { return }
        playing = id
        KeepAwake.shared.borrow(self)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Ear.audioQueue.async {
                let audio = AVAudioSession.sharedInstance()
                try? audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try? audio.setActive(true)
                done.resume()
            }
        }
        // Någon kan ha hunnit trycka på stopp, lämna sidan eller börja ringa.
        guard playing == id, self.player == nil else { return }
        guard !Phone.shared.live, !Task.isCancelled else { return stop() }
        player.delegate = self
        self.player = player
        if !player.play() { stop() }
    }

    func stop() {
        guard playing != nil else { return }
        player?.stop()
        player = nil
        playing = nil
        // Under ett samtal är det CallKit som äger ljudet.
        if !Phone.shared.live {
            Ear.audioQueue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
        KeepAwake.shared.giveBack(self)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let done = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == done { self.stop() }
        }
    }
}

struct VoicePage: View {
    let store: Store
    @State private var voice: VoiceState?
    @State private var key = ""
    @State private var busy = false
    @State private var fetching: String?
    @State private var problem: String?
    @State private var forgets = false
    @State private var sample = VoiceSample()
    @State private var listening: Task<Void, Never>?

    private static let own = "telefon"
    private static let keys = URL(string: "https://fish.audio/app/api-keys/")!

    var body: some View {
        List {
            Group {
                if let problem { Section { Text(problem).foregroundStyle(Look.amber) } }
                if let voice {
                    if voice.kopplad { choices(voice) } else { connect }
                } else if problem == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.page)
        .tint(Look.accentText)
        .navigationTitle("Rösten")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store.isDemo {
                voice = VoiceState(kopplad: true, rost: "elias", roster: [.init(id: "elias", namn: "Elias"), .init(id: "alva", namn: "Alva")])
            } else { await ask { try await $0.voice() } }
        }
        .onDisappear {
            listening?.cancel()
            sample.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { sample.stop() }
        }
    }

    @ViewBuilder private func choices(_ voice: VoiceState) -> some View {
        Section {
            ForEach(voice.roster) { one in row(one.id, one.namn, voice) }
            row(Self.own, "Telefonens egen röst", voice)
        } footer: {
            Text("Elias och Alva kommer från Fish Audio. Det Duet säger i samtalen skickas dit för att läsas upp, och de får använda det för att träna sina modeller. Det du säger skickas inte dit.\n\nSvarar de inte tar telefonens egen röst över.")
        }
        Section {
            Button("Ta bort nyckeln", role: .destructive) { forgets = true }
                .tint(.red)
                .disabled(busy)
                .confirmationDialog("Ta bort nyckeln till Fish Audio?", isPresented: $forgets, titleVisibility: .visible) {
                    Button("Ta bort nyckeln", role: .destructive) { Task { await ask { try await $0.forgetVoice() } } }
                } message: { Text("Duet pratar då med telefonens egen röst.") }
        }
    }

    private func row(_ id: String, _ name: String, _ voice: VoiceState) -> some View {
        let chosen = voice.rost == id
        return HStack(spacing: 12) {
            Button { choose(id) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Look.accentText).opacity(chosen ? 1 : 0).accessibilityHidden(true)
                    Text(name)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            if id != Self.own {
                Button { listen(id) } label: {
                    Group {
                        if fetching == id { ProgressView() } else { Image(systemName: sample.playing == id ? "stop.circle" : "play.circle").font(.system(size: 24)) }
                    }
                    .frame(width: 44, height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(fetching != nil)
                .accessibilityLabel(sample.playing == id ? "Stoppa" : "Lyssna på \(name)")
            }
        }
    }

    @ViewBuilder private var connect: some View {
        Section {
            Link("Skapa en gratis nyckel", destination: Self.keys)
        } footer: {
            Text("Rösterna kommer från Fish Audio. Skapa ett konto där och sedan en nyckel med rätten Text to Speech. Kopiera nyckeln och kom tillbaka hit.")
        }
        Section {
            HStack {
                SecureField("Nyckeln från Fish Audio", text: $key)
                    .textContentType(.oneTimeCode)
                    .submitLabel(.done)
                    .onSubmit(send)
                PasteButton(payloadType: String.self) { words in
                    Task { @MainActor in
                        key = words.first ?? ""
                        send()
                    }
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
            }
            Button(busy ? "Provar nyckeln" : "Koppla", action: send).disabled(busy || key.isEmpty)
        } footer: {
            Text("Nyckeln sparas bara på din server. Det Duet säger i samtalen skickas till Fish Audio för att läsas upp, och de får använda det för att träna sina modeller. Det du säger skickas inte dit.")
        }
    }

    private func send() {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !clean.isEmpty else { return }
        Task {
            await ask { try await $0.voice(["nyckel": clean]) }
            if voice?.kopplad == true { key = "" }
        }
    }

    private func choose(_ id: String) {
        guard let voice, voice.rost != id else { return }
        if store.isDemo { self.voice = VoiceState(kopplad: true, rost: id, roster: voice.roster) }
        else { Task { await ask { try await $0.voice(["rost": id]) } } }
    }

    private func listen(_ id: String) {
        if sample.playing == id { return sample.stop() }
        guard !store.isDemo, let server = Keychain.load() else { return }
        fetching = id
        problem = nil
        listening = Task {
            defer { fetching = nil }
            do { await sample.play(id, try await server.voiceSample(id)) } catch is CancellationError {} catch { problem = Self.words(error) }
        }
    }

    private func ask(_ work: (Server) async throws -> VoiceState) async {
        guard let server = Keychain.load() else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do { voice = try await work(server) } catch is CancellationError {} catch { problem = Self.words(error) }
    }

    private static func words(_ error: Error) -> String { (error as? LocalizedError)?.errorDescription ?? "Det gick inte just nu. Försök igen." }
}
