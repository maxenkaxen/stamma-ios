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

    init(_ name: String = "stamma") {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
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

    static func takeLink() -> URL? {
        defer { pending = nil }
        return pending
    }

    static func shorten(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        return text.prefix(limit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// En notis per tråd. En ny ersätter den gamla.
    static func notify(thread: String, title: String, body: String) async {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = shorten(body, 180)
        content.sound = .default
        content.userInfo = ["link": "stamma://trad/\(thread)"]
        let request = UNNotificationRequest(identifier: "stamma-\(thread)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    static func clear() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
}

/// Det som visas på låsskärmen och i Dynamic Island för varje tråd som jobbar.
@MainActor
final class LockScreen {
    static let shared = LockScreen()
    private var ticker: Task<Void, Never>?
    /// Trådar vars svar redan har aviserats. Samma svar kan komma både från appen och från iOS.
    private var told: Set<String> = []

    private func activity(_ thread: String) -> Activity<StammaActivity>? {
        Activity<StammaActivity>.activities.first {
            $0.attributes.thread == thread && ($0.activityState == .active || $0.activityState == .stale)
        }
    }

    /// Kallas för varje ändring av en tråd medan appen lever.
    func follow(_ thread: ChatThread) {
        let working = thread.busy && !thread.needs
        let live = activity(thread.id)
        if working {
            guard live == nil else { return update(live, thread) }
            guard UIApplication.shared.applicationState == .active else { return }
            told.remove(thread.id)
            if let server = Keychain.load() { AnswerWaiter.shared.wait(for: thread, on: server) }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let attributes = StammaActivity(thread: thread.id, title: thread.main ? "Stämma" : thread.title, since: Date())
            let state = StammaActivity.ContentState(doing: thread.status ?? "Tänker")
            _ = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
            tick()
        } else if UIApplication.shared.applicationState == .active {
            AnswerWaiter.shared.cancel(thread.id)
            if let live { Task { await live.end(nil, dismissalPolicy: .immediate) } }
        }
    }

    private func update(_ live: Activity<StammaActivity>?, _ thread: ChatThread) {
        guard let live, live.content.state.answer == nil, let doing = thread.status, doing != live.content.state.doing else { return }
        var state = live.content.state
        state.doing = doing
        let content = ActivityContent(state: state, staleDate: nil)
        Task { await live.update(content) }
    }

    /// Rör linjen en gång i sekunden så länge appen får köra. iOS fryser den strax efter att man lämnat appen.
    private func tick() {
        guard ticker == nil else { return }
        ticker = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                let working = Activity<StammaActivity>.activities.filter { $0.activityState == .active && $0.content.state.answer == nil }
                if working.isEmpty { break }
                for live in working {
                    var state = live.content.state
                    state.pose += 1
                    await live.update(ActivityContent(state: state, staleDate: nil))
                }
            }
            ticker = nil
        }
    }

    /// Svaret kom medan appen var stängd.
    func answered(_ thread: ChatThread, _ message: Message?) async {
        guard UIApplication.shared.applicationState != .active, !told.contains(thread.id) else { return }
        told.insert(thread.id)
        let errand = Errand()
        defer { errand.end() }
        let raw = message?.data.waiting ?? message?.text ?? thread.last
        let body = DocText.plain(raw, limit: 240)
        let title = thread.main ? "Stämma" : thread.title
        guard let live = activity(thread.id) else {
            return await LocalAlerts.notify(thread: thread.id, title: title, body: body)
        }
        var state = live.content.state
        state.answer = body
        state.needs = thread.needs
        let content = ActivityContent(state: state, staleDate: nil)
        await live.update(content, alertConfiguration: AlertConfiguration(title: "\(title)", body: "\(body)", sound: .default))
        await live.end(content, dismissalPolicy: .after(.now + 30 * 60))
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
        ticker?.cancel()
        ticker = nil
        told = []
        AnswerWaiter.shared.cancel(nil)
        LocalAlerts.clear()
        let all = Activity<StammaActivity>.activities
        Task { for live in all { await live.end(nil, dismissalPolicy: .immediate) } }
    }
}

/// Förfrågan som iOS håller öppen åt appen. Servern svarar först när tråden är klar eller behöver dig.
final class AnswerWaiter: NSObject, URLSessionDownloadDelegate {
    static let shared = AnswerWaiter()
    static let id = "se.stamma.svar"
    /// Systemet vill veta när appen har tagit hand om svaret.
    private var handled: (() -> Void)?
    private var pending: [Task<Void, Never>] = []
    private var latest: [String: Int] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.id)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 2 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    private struct Reply: Decodable {
        let thread: ChatThread
        let message: Message?
    }

    @MainActor func wait(for thread: ChatThread, on server: Server) {
        cancel(thread.id)
        let task = session.downloadTask(with: server.answerRequest(thread.id))
        task.taskDescription = thread.id
        latest[thread.id] = task.taskIdentifier
        task.resume()
    }

    /// Nil avbryter alla.
    @MainActor func cancel(_ thread: String?) {
        if let thread { latest[thread] = nil } else { latest = [:] }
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

    @MainActor func reconnect(_ handled: @escaping () -> Void) {
        self.handled = handled
        _ = session
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        var reply: Reply?
        if (downloadTask.response as? HTTPURLResponse)?.statusCode == 200, let data = try? Data(contentsOf: location) {
            reply = try? JSONDecoder().decode(Reply.self, from: data)
        }
        let thread = downloadTask.taskDescription ?? ""
        MainActor.assumeIsolated {
            pending.append(Task { @MainActor in
                // Servern släpper anropet efter 25 minuter även om tråden fortfarande jobbar.
                if let reply, !reply.thread.busy || reply.thread.needs {
                    await LockScreen.shared.answered(reply.thread, reply.message)
                } else {
                    await LockScreen.shared.lost(thread)
                }
            })
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as? URLError)?.code != .cancelled, let thread = task.taskDescription else { return }
        MainActor.assumeIsolated { pending.append(Task { @MainActor in await LockScreen.shared.lost(thread) }) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let complete = handled
        handled = nil
        let work = pending
        pending = []
        Task { @MainActor in
            for job in work { await job.value }
            complete?()
        }
    }
}
