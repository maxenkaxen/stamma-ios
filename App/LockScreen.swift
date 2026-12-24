import ActivityKit
import UIKit
import UserNotifications

extension Notification.Name {
    static let stammaLink = Notification.Name("se.stamma.link")
}

/// Bakgrundstid som alltid lämnas tillbaka, även när iOS avbryter.
@MainActor
final class Errand {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String = "stamma", expired: (@MainActor () -> Void)? = nil) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                expired?()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Lokala notiser fungerar med ett gratis Apple-konto, till skillnad från push.
@MainActor
enum LocalAlerts {
    private static var asked = false
    // När iOS startar appen kan trycket komma innan den första vyn har skapats.
    private static var pending: URL?

    /// Servern når telefonen via appen Bark när Duet sover. Innan Duet visar något själv frågar den om Bark redan har gjort det.
    nonisolated static var viaBark: Bool { UserDefaults.standard.bool(forKey: "bark") }

    static func bark(_ on: Bool) {
        guard on != viaBark else { return }
        UserDefaults.standard.set(on, forKey: "bark")
        KeepAwake.shared.barkChanged()
    }

    static func prepare() {
        guard !asked else { return }
        asked = true
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    static func open(_ url: URL) {
        pending = url
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    /// Bara från åtgärdsknappen och Genvägar. En länk på en webbsida får aldrig starta mikrofonen.
    private static var talk = false

    static func startTalking() {
        talk = true
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeTalk() -> Bool {
        defer { talk = false }
        return talk
    }

    private static var calling = false
    static func startCalling() {
        calling = true
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeCalling() -> Bool {
        defer { calling = false }
        return calling
    }

    private static var island = false
    static func startIsland() {
        island = true
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeIsland() -> Bool {
        defer { island = false }
        return island
    }

    private static var interpreting = false
    static func startInterpreting() {
        interpreting = true
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeInterpreting() -> Bool {
        defer { interpreting = false }
        return interpreting
    }

    private static var extra: Extra?
    static func start(_ page: Extra) {
        extra = page
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeExtra() -> Extra? {
        defer { extra = nil }
        return extra
    }

    private static var looking = false
    static func startLooking() {
        looking = true
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeLooking() -> Bool {
        defer { looking = false }
        return looking
    }

    private static var writing = false
    static func startWriting() {
        writing = true
        NotificationCenter.default.post(name: .stammaLink, object: nil)
    }

    static func takeWriting() -> Bool {
        defer { writing = false }
        return writing
    }

    static func takeLink() -> URL? {
        defer { pending = nil }
        return pending
    }

    static func shorten(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        return text.prefix(limit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// En notis per tråd. En ny ersätter den gamla.
    @discardableResult
    static func notify(thread: String, title: String, body: String) async -> Bool {
        guard UIApplication.shared.applicationState != .active else { return true }
        // Utan tillåtelse säger iOS inte ifrån, notisen bara försvinner.
        let allowed = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard allowed == .authorized || allowed == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = shorten(body, 180)
        content.sound = .default
        content.userInfo = ["link": "stamma://trad/\(thread)"]
        let request = UNNotificationRequest(identifier: "stamma-\(thread)", content: content, trigger: nil)
        do { try await UNUserNotificationCenter.current().add(request) } catch { return false }
        return true
    }

    /// Påminnelser ligger i telefonen, så att de kommer även när appen är stängd eller utan nät.
    static func schedule(_ routines: [Routine]) {
        let wanted = viaBark ? [] : routines.filter { $0.on && $0.quiet != true && (!$0.isTask || $0.hour >= 6) }
        if !wanted.isEmpty { prepare() }
        let before = planning
        planning = Task {
            await before?.value
            let center = UNUserNotificationCenter.current()
            let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("rutin-") }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for request in wanted.flatMap({ requests(for: $0) }).prefix(48) { try? await center.add(request) }
        }
    }

    private static var planning: Task<Void, Never>?

    /// Morgonrapporten skrivs på servern. Hörs den inte av själv säger telefonen till tio minuter senare.
    static func brief(_ brief: Settings.Brief) {
        guard brief.on, !viaBark else { return plan(mornings: []) }
        let clock = brief.time.split(separator: ":").compactMap { Int($0) }
        guard clock.count == 2, (0...23).contains(clock[0]), (0...59).contains(clock[1]) else { return }
        prepare()
        let content = UNMutableNotificationContent()
        content.title = "God morgon"
        content.body = "Din morgonrapport är klar."
        content.sound = .default
        content.userInfo = ["link": "stamma://trad/\(ChatThread.mainID)"]
        plan(mornings: mornings(hour: clock[0], minute: clock[1], from: Date()).map { time in
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time)
            return UNNotificationRequest(identifier: name(time), content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        })
    }

    /// Klockslagen är lokala där telefonen är. Utan egen tidszon följer notiserna med när man reser.
    nonisolated static var calendar: Calendar { Calendar(identifier: .gregorian) }

    /// Två veckor framåt, en i taget, så att dagens kan tas bort när rapporten redan har hörts.
    static func mornings(hour: Int, minute: Int, from now: Date, calendar: Calendar = LocalAlerts.calendar) -> [Date] {
        (0..<14).compactMap { day in
            guard let date = calendar.date(byAdding: .day, value: day, to: now),
                  let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) else { return nil }
            let late = time.addingTimeInterval(600)
            return late > now ? late : nil
        }
    }

    private static func name(_ time: Date) -> String { "morgon-\(Int(time.timeIntervalSince1970))" }

    private static func plan(mornings: [UNNotificationRequest]) {
        let before = planning
        planning = Task {
            await before?.value
            let center = UNUserNotificationCenter.current()
            let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("morgon") }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for request in mornings { try? await center.add(request) }
        }
    }

    /// Rapporten hördes på riktigt, så dagens påminnelse om den behövs inte.
    static func morningHeard() async {
        let center = UNUserNotificationCenter.current()
        let now = Date().timeIntervalSince1970
        let soon = await center.pendingNotificationRequests().map(\.identifier).filter { id in
            guard id.hasPrefix("morgon-"), let time = Double(id.dropFirst(7)) else { return false }
            return time > now && time - now <= 600
        }
        center.removePendingNotificationRequests(withIdentifiers: soon)
    }

    /// Säger till dagen innan appen slutar öppnas. `served`: servern förnyar den så fort den når telefonen.
    static func signing(_ renewal: Renewal?) {
        guard let expires = Signing.expires else { return }
        let delay = expires.addingTimeInterval(-24 * 3600).timeIntervalSinceNow
        guard delay > 1 else { return }
        prepare()
        let content = UNMutableNotificationContent()
        content.title = "Duet behöver förnyas i dag"
        content.body = renewal?.stuck ?? (renewal?.ready == true ? "Koppla upp telefonen på ett wifi med Tailscale på och öppna Duet, så sköter jag resten."
            : "Installera om appen från datorn, annars går den inte att öppna i morgon.")
        content.sound = .default
        content.userInfo = ["link": "stamma://fornyelse"]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "signering", content: content, trigger: trigger))
    }

    static func requests(for routine: Routine) -> [UNNotificationRequest] {
        let content = UNMutableNotificationContent()
        content.title = routine.isTask ? routine.title : "Påminnelse"
        content.body = routine.isTask ? "Jag kör det här nu. Öppna för att se svaret." : shorten(routine.text, 180)
        content.sound = .default
        content.userInfo = ["link": "stamma://trad/\(routine.threadId)"]
        func request(_ parts: DateComponents, _ name: String, repeats: Bool) -> UNNotificationRequest {
            UNNotificationRequest(identifier: "rutin-\(routine.id)-\(name)", content: content,
                                  trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: repeats))
        }
        var parts = DateComponents()
        parts.hour = routine.hour
        parts.minute = routine.minute
        if let date = routine.date {
            let numbers = date.split(separator: "-").compactMap { Int($0) }
            guard numbers.count == 3 else { return [] }
            parts.year = numbers[0]
            parts.month = numbers[1]
            parts.day = numbers[2]
            return [request(parts, "en", repeats: false)]
        }
        let days = Set(routine.days ?? [])
        if days.count == 7 { return [request(parts, "alla", repeats: true)] }
        return days.sorted().map { day in
            var one = parts
            // Hos Apple är söndag dag 1.
            one.weekday = day % 7 + 1
            return request(one, "\(day)", repeats: true)
        }
    }

    static func clear() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
}

/// Det som visas på låsskärmen och i Dynamic Island för varje tråd som jobbar.
@MainActor
final class LockScreen {
    static let shared = LockScreen()
    private func activity(_ thread: String) -> Activity<StammaActivity>? {
        Activity<StammaActivity>.activities.first {
            $0.attributes.thread == thread && ($0.activityState == .active || $0.activityState == .stale)
        }
    }

    func sync(_ threads: [String: ChatThread]) {
        let working = Set(threads.values.filter { $0.busy && !$0.needs }.map(\.id))
        let live = Activity<StammaActivity>.activities.map { $0.attributes.thread }
        for id in Set(live).union(AnswerWaiter.shared.waiting).subtracting(working) { remove(id) }
        for thread in threads.values where working.contains(thread.id) { follow(thread) }
    }

    func remove(_ id: String) {
        AnswerWaiter.shared.cancel(id)
        if let live = activity(id) { Task { await live.end(nil, dismissalPolicy: .immediate) } }
    }

    /// Kallas för varje ändring av en tråd medan appen lever.
    func follow(_ thread: ChatThread) {
        let working = thread.busy && !thread.needs
        let live = activity(thread.id)
        if working {
            guard UIApplication.shared.applicationState == .active else { return }
            if !AnswerWaiter.shared.waiting.contains(thread.id), let server = Keychain.load() {
                AnswerWaiter.shared.wait(for: thread, on: server)
            }
            if let live { return update(live, thread) }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let attributes = StammaActivity(thread: thread.id, title: thread.main ? "Duet" : thread.title, since: Date())
            let state = StammaActivity.ContentState(doing: thread.status ?? "Tänker")
            _ = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
        } else if UIApplication.shared.applicationState == .active {
            remove(thread.id)
        }
    }

    private func update(_ live: Activity<StammaActivity>?, _ thread: ChatThread) {
        guard let live, live.content.state.answer == nil, let doing = thread.status, doing != live.content.state.doing else { return }
        var state = live.content.state
        state.doing = doing
        let content = ActivityContent(state: state, staleDate: nil)
        Task { await live.update(content) }
    }

    /// Byggets bilder av ön och låsskärmen.
    func demo() {
        let attributes = StammaActivity(thread: "bord", title: "Bord på fredag", since: Date())
        let state = StammaActivity.ContentState(doing: "Letar efter bord för fyra")
        _ = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
    }

    /// Byggets prov: svaret kommer strax efter att man har lämnat appen, medan ön visar att Duet jobbar.
    func demoAnswer() {
        LocalAlerts.prepare()
        demo()
        let errand = Errand("prov")
        Task {
            while UIApplication.shared.applicationState != .background { try? await Task.sleep(for: .milliseconds(300)) }
            try? await Task.sleep(for: .seconds(4))
            await tell("bord", title: "Bord på fredag", body: "Bordet är bokat till klockan sju.", needs: false, id: "")
            errand.end()
        }
    }

    /// Svaret kom medan appen var stängd.
    func answered(_ thread: ChatThread, _ message: Message?, id: String?, at: Double?) async {
        // Blev det inget nytt svar ska det förra inte komma en gång till.
        if let at = at ?? message?.at, NewsLog.shared.isOld(thread.id, at) { return await lost(thread.id) }
        let raw = message?.data.waiting ?? message?.text ?? thread.last
        await tell(thread.id, title: thread.main ? "Duet" : thread.title, body: DocText.plain(raw, limit: 240), needs: thread.needs, id: id ?? message?.id ?? "")
    }

    /// Alla vägar slutar här, så att varje nyhet bara hörs en gång.
    func tell(_ thread: String, title: String, body: String, needs: Bool, id: String) async {
        guard UIApplication.shared.applicationState != .active else { return }
        if !id.isEmpty {
            guard !NewsLog.shared.has(id, .phone) else { return }
            NewsLog.shared.add(id, .phone)
        }
        let errand = Errand()
        defer { errand.end() }
        if thread == ChatThread.mainID { await LocalAlerts.morningHeard() }
        // Alltid en vanlig notis: en ändring i Dynamic Island vibrerar inte säkert och hamnar inte bland notiserna.
        var shown = await heardFromBark(id)
        if !shown { shown = await LocalAlerts.notify(thread: thread, title: title, body: body) }
        guard let live = activity(thread), live.content.state.answer == nil else {
            if !shown, !id.isEmpty { NewsLog.shared.failed(id, .phone) }
            return
        }
        // Notisen tar över, så att svaret inte står två gånger på låsskärmen.
        if shown { return await live.end(nil, dismissalPolicy: .immediate) }
        var state = live.content.state
        state.answer = body
        state.needs = needs
        let content = ActivityContent(state: state, staleDate: nil)
        await live.update(content, alertConfiguration: AlertConfiguration(title: "\(title)", body: "\(body)", sound: .default))
        await live.end(content, dismissalPolicy: .after(.now + 30 * 60))
    }

    /// Säger till servern att Duet visar nyheten, så att Bark låter bli. Utan svar visas den hellre två gånger än ingen.
    private func heardFromBark(_ id: String) async -> Bool {
        guard LocalAlerts.viaBark, !id.isEmpty, let server = Keychain.load() else { return false }
        return (try? await server.claim([id]))?.contains(id) ?? false
    }

    func lost(_ thread: String) async {
        guard UIApplication.shared.applicationState != .active, let live = activity(thread), live.content.state.answer == nil else { return }
        var state = live.content.state
        state.doing = "Öppna appen för mer"
        await live.update(ActivityContent(state: state, staleDate: nil))
    }

    /// När appen öppnas är allt som är besvarat läst.
    func clearAnswered() {
        LocalAlerts.clear()
        let done = Activity<StammaActivity>.activities.filter { $0.content.state.answer != nil }
        Task { for live in done { await live.end(nil, dismissalPolicy: .immediate) } }
    }

    func clear() {
        AnswerWaiter.shared.cancel(nil)
        LocalAlerts.clear()
        let all = Activity<StammaActivity>.activities
        Task { for live in all { await live.end(nil, dismissalPolicy: .immediate) } }
    }
}

/// Förfrågan som iOS håller öppen åt appen. Servern svarar först när tråden är klar eller behöver dig.
@MainActor
final class AnswerWaiter: NSObject, URLSessionDownloadDelegate {
    static let shared = AnswerWaiter()
    static let id = "se.stamma.svar"
    /// Systemet vill veta när appen har tagit hand om svaret.
    private var handled: (() -> Void)?
    private var pending: Task<Void, Never>?
    // iOS kan lämna svaret till en nystartad app.
    private var latest = UserDefaults.standard.dictionary(forKey: AnswerWaiter.id) as? [String: Int] ?? [:] {
        didSet { UserDefaults.standard.set(latest, forKey: Self.id) }
    }
    var waiting: Set<String> { Set(latest.keys) }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.id)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 26 * 60
        config.timeoutIntervalForResource = 2 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    private struct Reply: Decodable {
        let thread: ChatThread
        let message: Message?
        /// Nyhetens id och tid. Samma kort kan be om hjälp flera gånger.
        var id: String?
        var at: Double?
    }

    func wait(for thread: ChatThread, on server: Server) {
        let task = session.downloadTask(with: server.answerRequest(thread))
        task.taskDescription = thread.id
        latest[thread.id] = task.taskIdentifier
        task.resume()
    }

    /// Nil avbryter alla.
    func cancel(_ thread: String?) {
        if let thread {
            guard latest.removeValue(forKey: thread) != nil else { return }
        } else { latest = [:] }
        session.getAllTasks { tasks in
            Task { @MainActor in
                for task in tasks where thread == nil || task.taskDescription == thread {
                    // En nyare fråga i samma tråd ska fortsätta vänta.
                    if let name = task.taskDescription, self.latest[name] == task.taskIdentifier { continue }
                    task.cancel()
                }
            }
        }
    }

    func reconnect(_ handled: @escaping () -> Void) {
        self.handled = handled
        _ = session
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated {
            var reply: Reply?
            if (downloadTask.response as? HTTPURLResponse)?.statusCode == 200, let data = try? Data(contentsOf: location) {
                reply = try? JSONDecoder().decode(Reply.self, from: data)
            }
            finish(downloadTask, reply)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil else { return }
        MainActor.assumeIsolated { finish(task, nil) }
    }

    private func finish(_ task: URLSessionTask, _ reply: Reply?) {
        guard let thread = task.taskDescription else { return }
        let before = pending
        pending = Task {
            await before?.value
            guard latest[thread] == task.taskIdentifier else { return }
            latest[thread] = nil
            if let reply, reply.thread.id == thread, !reply.thread.busy || reply.thread.needs {
                await LockScreen.shared.answered(reply.thread, reply.message, id: reply.id, at: reply.at)
            } else {
                await LockScreen.shared.lost(thread)
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let complete = handled
            handled = nil
            let work = pending
            pending = nil
            Task { @MainActor in
                await work?.value
                complete?()
            }
        }
    }
}
