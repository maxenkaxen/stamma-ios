import Combine
import SwiftUI
import UserNotifications

@main
struct StammaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var store = Store(demo: ProcessInfo.processInfo.arguments.contains("-demo"))
    @State private var link: PairLink?
    @AppStorage(Style.key) private var style = Style.light

    var body: some Scene {
        WindowGroup {
            Group {
                if store.loading { Look.page.ignoresSafeArea() }
                else if store.paired { RootView(store: store) }
                else { PairView(store: store, incoming: $link) }
            }
            .environment(\.backend, store.backend)
            // Appen är på svenska även om telefonen är på engelska, så klockslagen ska också vara det.
            .environment(\.locale, Locale(identifier: "sv_SE"))
            .background { WindowStyle(style: style) }
            .onOpenURL { open($0) }
            // Från Senaste i appen Telefon.
            .onContinueUserActivity("INStartCallIntent") { _ in LocalAlerts.startCalling() }
            .onReceive(NotificationCenter.default.publisher(for: .stammaLink)) { _ in takeLink() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in store.unlock() }
            .onChange(of: store.loading) { if !store.loading { takeLink() } }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in store.followZone() }
            .onAppear {
                takeLink()
                showScreen()
            }
            .onChange(of: phase, initial: true) {
                switch phase {
                case .active:
                    store.wake()
                    if !store.isDemo { KeepAwake.shared.front() }
                case .background:
                    store.sleep()
                    if !store.isDemo { KeepAwake.shared.leave(store.threads, store.messages) }
                default: break
                }
            }
        }
    }

    private func takeLink() {
        guard !store.loading else { return }
        if let url = LocalAlerts.takeLink() { open(url) }
        if LocalAlerts.takeTalk(), store.paired { store.talking = true }
        if LocalAlerts.takeCalling(), store.paired { Phone.shared.dial(demo: store.isDemo) }
        if LocalAlerts.takeIsland() { store.showIsland() }
        if LocalAlerts.takeWriting() { store.write() }
        if LocalAlerts.takeInterpreting() { store.interpret() }
        if LocalAlerts.takeLooking() { store.look() }
        if let page = LocalAlerts.takeExtra() { store.show(page) }
    }

    /// `stamma://trad/<id>` öppnar en tråd, `stamma://dokument/<id>` ett dokument och `stamma://koppla?…` frågar innan den kopplar.
    private func open(_ url: URL) {
        if store.loading { return LocalAlerts.open(url) }
        guard url.scheme == "stamma" else { return }
        if url.host() == "trad" {
            let id = url.lastPathComponent
            if store.paired, id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil { store.jump(id) }
        } else if url.host() == "samtal" {
            let id = url.lastPathComponent
            guard store.paired, !store.isDemo, id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return }
            Phone.shared.pickUp(id) { store.jump(ChatThread.mainID) }
        } else if url.host() == "dokument" {
            let id = url.lastPathComponent
            if id.range(of: "^[A-Za-z0-9_.-]{1,160}$", options: .regularExpression) != nil { store.open(doc: id) }
        } else if url.host() == "tolken" {
            store.interpret()
        } else if url.host() == "kort" {
            store.show(.cards(first: url.pathComponents.last, from: nil))
        } else if url.host() == "hem" {
            store.show(.home)
        } else if url.host() == "inloggning" {
            if store.paired { store.sheet = .account }
        } else if url.host() == "fornyelse" {
            if store.paired { store.sheet = .renewal }
        } else if url.host() == "resan" {
            if store.paired { store.sheet = .trip }
        } else if url.host() == "hela-resan" {
            if store.paired { store.sheet = .journey }
        } else if url.host() == "framme" {
            if let last = Arrival.stamps.last { store.show(.arrival(last, fresh: false)) }
        } else if url.host() == "kassan" {
            if store.paired { store.sheet = .purse }
        } else if url.host() == "papper" {
            if store.paired { store.sheet = .papers }
        } else if url.host() == "flyg" {
            // Utan id, eller om flyget är borttaget: det som är på gång.
            let id = url.lastPathComponent
            if store.paired, let flight = store.flights.first(where: { $0.id == id }) ?? store.flight() { store.sheet = .flight(flight.id) }
        } else if url.host() == "koppla" {
            guard !store.paired || store.isDemo else { return store.say("Koppla från i inställningarna först.") }
            if store.isDemo { store.unpair() }
            link = PairLink(link: url.absoluteString)
        }
    }

    /// Byggets skärmbilder öppnar rätt vy direkt: `-demo -vy rom`.
    private func showScreen() {
        let words = ProcessInfo.processInfo.arguments
        guard store.isDemo, let index = words.firstIndex(of: "-vy"), index + 1 < words.count else { return }
        let view = words[index + 1]
        Task {
            for _ in 0..<200 where store.list == nil { try? await Task.sleep(for: .milliseconds(50)) }
            guard store.isDemo, store.list != nil else { return }
            switch view {
            case "entre": break
            case "meny", "sok": store.menuOpen = true
            case "rutiner": store.sheet = .routines
            case "prata": store.talking = true
            case "samtal": Phone.shared.dial(demo: true)
            case "samtalssidan": store.sheet = .calls
            case "hemma": store.showIsland()
            case "tolken": store.interpret()
            case "kamera", "peka": store.look()
            case "kvall": (store.backend as? Demo)?.evening()
            case "kort":
                (store.backend as? Demo)?.handover()
                store.go("rom")
            case "kortsidan", "utankort": store.show(.cards(first: nil, from: nil))
            case "hem": store.show(.home)
            case "punkten":
                (store.backend as? Demo)?.short()
                store.go("tal")
            case "on": LockScreen.shared.demo()
            case "justnu": UserDefaults.standard.set(true, forKey: Glance.demoKey)
            case "svar": LockScreen.shared.demoAnswer()
            case "installningar": store.sheet = .settings
            case "dela": UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController?.present(UIHostingController(rootView: ShareView(share: Share(demo: ()))), animated: false)
            case "widgetar": store.sheet = .widgets
            case "enheter": store.sheet = .devices
            case "koll": store.sheet = .watched
            case "konto": store.sheet = .account
            case "fornyelse": store.sheet = .renewal
            case "resan": store.sheet = .trip
            case "helaresan", "paplats", "iluften", "ingenresa": store.sheet = .journey
            case "utannat": (store.backend as? Demo)?.lose()
            case "papper":
                store.go("rom")
                try? await Task.sleep(for: .milliseconds(1200))
                store.sheet = .papers
            case "kassan": store.sheet = .purse
            case "framme":
                let place = Arrived(city: "Hanoi", land: "Vietnam", zone: "Asia/Ho_Chi_Minh", at: Clock.now)
                store.show(.arrival(place, fresh: true))
            case "kvittot":
                store.go("rom")
                try? await Task.sleep(for: .milliseconds(900))
                (store.backend as? Demo)?.noted()
            case "flyget":
                (store.backend as? Demo)?.ticketed(live: false)
                store.go("rom")
                try? await Task.sleep(for: .milliseconds(500))
                store.sheet = .flight("f1")
            case "biljetten":
                store.go("rom")
                try? await Task.sleep(for: .milliseconds(1200))
                (store.backend as? Demo)?.ticketed(live: true)
            case "dator":
                store.go("bord")
                try? await Task.sleep(for: .milliseconds(500))
                await store.machine("bord", "take")
                store.watching = "bord"
            case "plan":
                store.go("rom")
                try? await Task.sleep(for: .milliseconds(600))
                store.sheet = .doc("rom.plan")
            default: store.go(view)
            }
        }
    }
}

/// Snabbvalen när man håller på appikonen.
final class QuickDelegate: NSObject, UIWindowSceneDelegate {
    static func run(_ item: UIApplicationShortcutItem) {
        switch item.type {
        case "prata": LocalAlerts.startTalking()
        case "tolken": LocalAlerts.startInterpreting()
        case "kamera": LocalAlerts.startLooking()
        default: LocalAlerts.startWriting()
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        Self.run(shortcutItem)
        completionHandler(true)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { QuickDelegate.run(item) }
        let scene = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        scene.delegateClass = QuickDelegate.self
        return scene
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Peek.clear()
        guard !ProcessInfo.processInfo.arguments.contains("-demo") else { return true }
        WatchLink.shared.resume(launchOptions)
        // Väckt i bakgrunden av klockan eller ett svar.
        if application.applicationState == .background { KeepAwake.shared.nudge() }
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == AnswerWaiter.id else { return completionHandler() }
        AnswerWaiter.shared.reconnect(completionHandler)
    }

    /// På väg ut ur appen räknas den fortfarande som framme. Då ska notisen ändå synas och vibrera.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in
            completionHandler(UIApplication.shared.applicationState == .active ? [] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                           withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let raw = response.notification.request.content.userInfo["link"] as? String
        Task { @MainActor in
            if let raw, let url = URL(string: raw) { LocalAlerts.open(url) }
            completionHandler()
        }
    }
}
