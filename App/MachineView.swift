import SwiftUI
import UIKit

/// Bilderna från webbläsaren på servern, så länge vyn syns.
@MainActor @Observable
final class LiveScreen {
    private(set) var image: UIImage?
    private(set) var lost = false

    /// Kör tills vyn försvinner. Tappas strömmen ansluter den igen.
    func follow(_ thread: String, on backend: Backend) async {
        while !Task.isCancelled {
            do {
                for try await frame in await backend.frames(thread) {
                    guard let next = await UIImage(data: frame)?.byPreparingForDisplay() else { continue }
                    guard !Task.isCancelled else { return }
                    image = next
                    lost = false
                }
            } catch {}
            guard !Task.isCancelled else { return }
            lost = true
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
        }
    }

    /// Kortet i chatten nöjer sig med en bild då och då.
    func glance(_ thread: String, on backend: Backend) async {
        while !Task.isCancelled {
            if let data = try? await backend.picture(thread), let next = await UIImage(data: data)?.byPreparingForDisplay() { image = next }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}

// MARK: Korten i chatten

struct MachineCard: View {
    let store: Store
    let message: Message
    @State private var screen = LiveScreen()

    /// Bara det senaste kortet hör ihop med webbläsaren som är öppen nu.
    private var machine: Machine? {
        guard message.state == nil, let machine = store.machines[message.threadId] else { return nil }
        let last = store.messages[message.threadId]?.last { $0.sort == .dator }
        return last?.id == message.id ? machine : nil
    }

    var body: some View {
        let machine = self.machine
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.tap()
                store.watching = message.threadId
            } label: { peek }
                .buttonStyle(Press(scale: 0.985))
                .disabled(machine == nil)
                .accessibilityLabel(machine == nil ? "Sista bilden från webbläsaren" : "Se webbläsaren")
            foot(machine)
        }
        .cardSurface()
        .task(id: machine != nil) {
            guard machine != nil, let backend = store.backend else { return }
            await screen.glance(message.threadId, on: backend)
        }
    }

    private var peek: some View {
        Color.clear
            .frame(height: 196)
            .overlay(alignment: .top) { picture }
            .clipped()
            .contentShape(.rect)
    }

    @ViewBuilder private var picture: some View {
        if let image = screen.image, machine != nil {
            Image(uiImage: image).resizable().scaledToFill()
        } else if let path = message.data.image {
            RemotePicture(path: path).aspectRatio(390.0 / 720.0, contentMode: .fill)
        } else {
            Rectangle().fill(Look.panel).frame(height: 196).overlay {
                Image(systemName: "globe").font(.system(size: 30, weight: .light)).foregroundStyle(Look.faint)
            }
        }
    }

    private func foot(_ machine: Machine?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(message.text).font(Look.sans(16.5, .semibold, relativeTo: .headline)).foregroundStyle(Look.ink)
                HStack(spacing: 7) {
                    if let machine, machine.state != .done { BeatDot(color: color(machine)) }
                    Text(line(machine))
                }
                .font(Look.sans(14, relativeTo: .footnote))
                .foregroundStyle(Look.muted)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.2), value: machine?.step)
            }
            if let machine {
                HStack(spacing: 8) {
                    Pill(title: "Se live") { store.watching = message.threadId }
                    Pill(title: machine.state == .yours ? "Fortsätt" : "Ta över", kind: machine.state == .waiting ? .go : .plain) { take(machine) }
                }
            }
        }
        .padding(14)
    }

    private func color(_ machine: Machine) -> Color {
        machine.state == .waiting ? Look.amber : machine.state == .yours ? Look.accent : Look.blue
    }

    private func line(_ machine: Machine?) -> String {
        guard let machine else {
            let count = message.data.steps?.count ?? 0
            return count == 0 ? "Klar" : "Klar, \(count) steg"
        }
        switch machine.state {
        case .waiting: return machine.reason ?? "Väntar på dig"
        case .yours: return "Du styr"
        case .done: return "Öppen, väntar på nästa uppdrag"
        default: return machine.step ?? "Jobbar"
        }
    }

    private func take(_ machine: Machine) {
        Task {
            if machine.state != .yours { guard await store.machine(message.threadId, "take") else { return } }
            store.watching = message.threadId
        }
    }
}

/// Duet frågar innan något skickas, köps eller tas bort. Bara knappen räknas som ett ja.
struct ApproveCard: View {
    let store: Store
    let message: Message
    var agree: () -> Void = {}
    @State private var live = false

    var body: some View {
        let agreed = message.state == "yes"
        VStack(alignment: .leading, spacing: 14) {
            CardHead(symbol: "hand.raised", title: message.text, why: agreed ? "Du sa ja" : why, agreed: agreed, live: live)
            switch message.state {
            case nil:
                HStack(spacing: 8) {
                    Pill(title: "Nej") { store.act(message, state: "no") }
                    Pill(title: "Ja, gör det", kind: .go, yes: true) {
                        live = true
                        agree()
                        store.act(message, state: "yes")
                    }
                }
                .accessibilityIdentifier("godkann")
            case "yes": EmptyView()
            case "no": DoneLine(text: "Du sa nej", good: false)
            default: DoneLine(text: "Tiden gick ut. Inget gjordes.", good: false)
            }
        }
        .padding(16)
        .cardSurface()
        .animation(Look.spring, value: message.state)
    }

    private var why: String? {
        let button = message.data.button.map { "Trycker på ”\($0)”" }
        let host = message.data.host.map { "på " + $0 }
        let first = [button, host].compactMap { $0 }.joined(separator: " ")
        guard let detail = message.data.detail, !detail.isEmpty, detail != message.data.button else { return first.isEmpty ? nil : first }
        return first.isEmpty ? detail : first + "\n" + detail
    }
}

// MARK: Helskärm

struct MachineView: View {
    let store: Store
    let thread: String
    @State private var screen = LiveScreen()
    @State private var hands = Hands()
    @State private var typed = ""
    @State private var typing = false
    @State private var secret = false
    /// Vad fältet på sidan är till för, så att telefonen kan föreslå lösenord och sms-koder.
    @State private var fill = ""
    @State private var touches: [Touch] = []
    @State private var dragged: CGFloat = 0
    @State private var closing = false
    @FocusState private var focused: Bool
    @FocusState private var hidden: Bool

    private struct Touch: Identifiable {
        let id = UUID()
        let point: CGPoint
    }

    private var machine: Machine? { store.machines[thread] }
    private var mine: Bool { machine?.state == .yours }
    /// Kortet man nyss sa ja till ligger kvar tills bocken har hunnit synas.
    @State private var agreed: String?
    @State private var tall: CGFloat = 280
    private var approval: Message? {
        store.messages[thread]?.last { $0.sort == .approve && ($0.state == nil || $0.state == "yes" && $0.id == agreed) }
    }

    var body: some View {
        VStack(spacing: 10) {
            top
            page
            bottom
        }
        .padding(.horizontal, 14)
        .background(Look.menu.ignoresSafeArea())
        .animation(Look.spring, value: machine?.state)
        .animation(Look.spring, value: typing)
        .task(id: thread) {
            guard let backend = store.backend else { return }
            await screen.follow(thread, on: backend)
        }
        .onChange(of: machine?.state) { if !mine { stopTyping() } }
        .onChange(of: machine == nil) { if machine == nil { store.watching = nil } }
        // Går man tillbaka till chatten är webbläsaren tillbakalämnad, annars väntar Duet i onödan.
        .onDisappear {
            if mine { Task { await store.machine(thread, "return") } }
        }
        .confirmationDialog("Stänga webbläsaren?", isPresented: $closing, titleVisibility: .visible) {
            Button("Stäng webbläsaren", role: .destructive) { act("close") }
        } message: { Text("Det som är ifyllt på sidan försvinner.") }
        .statusBarHidden(false)
    }

    private var top: some View {
        HStack(spacing: 10) {
            RoundButton(symbol: "chevron.down", label: "Tillbaka till chatten") { store.watching = nil }
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    if machine?.url.hasPrefix("https") == true { Image(systemName: "lock.fill").font(.system(size: 10)) }
                    Text(machine?.host ?? "").font(Look.sans(15.5, .semibold, relativeTo: .subheadline))
                }
                .foregroundStyle(Look.ink)
                Text(state.text).font(Look.sans(13, relativeTo: .caption)).foregroundStyle(state.color).contentTransition(.opacity)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            Menu {
                if mine { Button("Bakåt på sidan", systemImage: "arrow.left") { input(["type": "back"]) } }
                Button("Stäng webbläsaren", systemImage: "xmark", role: .destructive) { closing = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .medium)).foregroundStyle(Look.ink).frame(width: 46, height: 46)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Fler val")
        }
        .padding(.top, 6)
    }

    private var state: (text: String, color: Color) {
        guard let machine else { return ("Stängd", Look.muted) }
        switch machine.state {
        case .yours: return ("Du styr", Look.accentText)
        case .waiting: return (machine.reason ?? "Väntar på dig", Look.amber)
        case .done: return ("Vilar", Look.muted)
        default: return (machine.step ?? "Duet jobbar", Look.blue)
        }
    }

    // MARK: Sidan

    private var page: some View {
        GeometryReader { area in
            let ratio = CGFloat(max(1, machine?.w ?? 390) / max(1, machine?.h ?? 720))
            let width = min(area.size.width, area.size.height * ratio)
            let size = CGSize(width: width, height: width / ratio)
            ZStack {
                Color.white
                if let image = screen.image {
                    Image(uiImage: image).resizable()
                } else {
                    ProgressView()
                }
                ForEach(touches) { touch in TapRing().position(x: touch.point.x, y: touch.point.y) }
                if screen.lost, screen.image != nil {
                    Text("Söker kontakt").font(Look.sans(14, relativeTo: .footnote)).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: .capsule)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 26))
            .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(edge, lineWidth: mine ? 3 : 1) }
            .contentShape(.rect)
            .gesture(scroll(size).exclusively(before: tap(size)), isEnabled: mine && screen.image != nil)
            .shadow(color: Look.shade.opacity(0.1), radius: 18, y: 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Webbsidan" + (machine.map { ", " + $0.title } ?? ""))
            .accessibilityIdentifier("sidan")
        }
    }

    private var edge: Color { mine ? Look.accent : Look.ink.opacity(0.08) }

    private func tap(_ size: CGSize) -> some Gesture {
        SpatialTapGesture().onEnded { value in
            guard size.width > 0, size.height > 0 else { return }
            Haptics.tap()
            let touch = Touch(point: value.location)
            touches.append(touch)
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                touches.removeAll { $0.id == touch.id }
            }
            let x = value.location.x / size.width
            let y = value.location.y / size.height
            input(["type": "tap", "x": Double(x), "y": Double(y)])
        }
    }

    /// Fingret drar sidan. Rörelsen skickas i bitar, så att den känns direkt men inte svämmar över.
    private func scroll(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let step = dragged - value.translation.height
                guard abs(step) > 26 else { return }
                dragged = value.translation.height
                wheel(step, value.startLocation, size)
            }
            .onEnded { value in
                let rest = dragged - value.predictedEndTranslation.height
                dragged = 0
                if abs(rest) > 4 { wheel(min(900, max(-900, rest)), value.startLocation, size) }
            }
    }

    private func wheel(_ step: CGFloat, _ point: CGPoint, _ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let scale = (machine?.w ?? 390) / Double(size.width)
        input(["type": "scroll", "x": Double(point.x / size.width), "y": Double(point.y / size.height), "dy": Double(step) * scale])
    }

    // MARK: Knapparna

    @ViewBuilder private var bottom: some View {
        VStack(spacing: 10) {
            if let approval, !mine {
                // Långa frågor går att rulla, så att knapparna alltid nås.
                ScrollView {
                    ApproveCard(store: store, message: approval) { agreed = approval.id }
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: min(tall, 280))
                    .id(approval.id)
                    .task(id: agreed) {
                        guard agreed != nil else { return }
                        do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
                        withAnimation(Look.spring) { agreed = nil }
                    }
            }
            if mine {
                if typing { keyboard }
                HStack(spacing: 8) {
                    if !typing { Pill(title: "Skriv") { startTyping(hidden: false) } }
                    Pill(title: "Lämna tillbaka", kind: .go) { act("return") }
                }
            } else if machine != nil {
                Pill(title: "Ta över", kind: approval == nil ? .go : .plain) { act("take") }
            }
        }
        .padding(.bottom, 8)
    }

    /// Det som skrivs går rakt in på sidan. Lösenord syns inte och sparas inte någonstans.
    private var keyboard: some View {
        HStack(spacing: 4) {
            Group {
                if secret {
                    SecureField("Skriv lösenordet", text: $typed).focused($hidden).textContentType(fill == "one-time-code" ? .oneTimeCode : .password)
                } else {
                    TextField("Skriv på sidan", text: $typed).focused($focused)
                        .textContentType(fill == "one-time-code" ? .oneTimeCode : fill == "email" || fill == "username" ? .username : nil)
                }
            }
            .font(Look.sans(17))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.send)
            .onSubmit { type(enter: true) }
            .padding(.leading, 16)
            Button { input(["type": "key", "key": "Backspace"]) } label: {
                Image(systemName: "delete.left").font(.system(size: 18)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Sudda på sidan")
            Button { type(enter: false) } label: {
                Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold)).foregroundStyle(Look.onInk)
                    .frame(width: 44, height: 44).background(Look.ink, in: .circle)
            }
            .accessibilityLabel("Skriv in på sidan")
        }
        .foregroundStyle(Look.ink)
        .padding(5)
        .glassEffect(.regular, in: .capsule)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func startTyping(hidden isSecret: Bool) {
        if secret != isSecret { typed = "" }
        secret = isSecret
        typing = true
        Task {
            // Fältet måste finnas innan det kan få tangentbordet.
            try? await Task.sleep(for: .milliseconds(60))
            guard typing, mine, secret == isSecret else { return }
            if isSecret { hidden = true } else { focused = true }
        }
    }

    private func stopTyping() {
        typed = ""
        typing = false
        secret = false
        focused = false
        hidden = false
    }

    private func type(enter: Bool) {
        let text = typed
        typed = ""
        if !text.isEmpty { input(["type": "text", "text": text]) }
        if enter {
            input(["type": "key", "key": "Enter"])
            stopTyping()
        }
    }

    private func act(_ action: String) {
        hands.enqueue { await store.machine(thread, action) }
    }

    /// Allt går i tur och ordning, annars kan texten hinna före trycket i fältet.
    private func input(_ body: [String: Any]) {
        guard mine, let backend = store.backend else { return }
        let tapped = body["type"] as? String == "tap"
        hands.enqueue(scroll: body["type"] as? String == "scroll") {
            guard mine else { return }
            do {
                let reply = try await backend.input(thread, body)
                guard tapped, mine else { return }
                fill = reply.fill ?? ""
                if reply.typing == true { startTyping(hidden: reply.secret == true) } else if typing { stopTyping() }
            } catch ServerError.refused(let code, let text) {
                // 409: Duet har redan tagit tillbaka webbläsaren.
                if code != 409 { store.say(text) }
            } catch {
                store.say("Det nådde inte fram till sidan.")
            }
        }
    }
}

/// Bara rullningar får hoppas över när kön är lång.
@MainActor
final class Hands {
    private var last: Task<Void, Never>?
    private var waiting = 0

    func enqueue(scroll: Bool = false, _ work: @escaping @MainActor () async -> Void) {
        guard !scroll || waiting < 40 else { return }
        waiting += 1
        let before = last
        last = Task { @MainActor in
            await before?.value
            await work()
            self.waiting -= 1
        }
    }
}

private struct TapRing: View {
    @State private var out = false
    var body: some View {
        Circle()
            .fill(Look.accent.opacity(out ? 0 : 0.35))
            .overlay { Circle().strokeBorder(Look.accent.opacity(out ? 0 : 1), lineWidth: 2) }
            .frame(width: 44, height: 44)
            .scaleEffect(out ? 1.25 : 0.4)
            .onAppear { withAnimation(.easeOut(duration: 0.42)) { out = true } }
            .allowsHitTesting(false)
    }
}
