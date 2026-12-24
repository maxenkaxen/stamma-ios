import EventKit
import Foundation

/// Telefonens kalender. Duet får bara veta titel, tid och plats, och bara när man har slagit på det.
@MainActor
final class CalendarLink {
    static let shared = CalendarLink()
    private static let key = "kalender"

    struct Slot: Equatable {
        let title: String
        let start: Double
        let end: Double
        let allDay: Bool
        let place: String

        var body: [String: Any] { ["title": title, "start": start, "end": end, "allDay": allDay, "place": place] }
    }

    private let events = EKEventStore()
    private var sent: [Slot]?

    private(set) var on = UserDefaults.standard.bool(forKey: CalendarLink.key) {
        didSet { UserDefaults.standard.set(on, forKey: Self.key) }
    }

    /// Svarar falskt om man har nekat åtkomst.
    func start() async -> Bool {
        guard (try? await events.requestFullAccessToEvents()) == true else { return false }
        on = true
        sent = nil
        return true
    }

    func stop() {
        on = false
        sent = nil
    }

    private var readable: Bool { on && EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// De närmaste tre veckorna, eller tomt om man inte har slagit på kalendern.
    func upcoming() -> [Slot] {
        guard readable else { return [] }
        let now = Date()
        let range = events.predicateForEvents(withStart: now, end: now.addingTimeInterval(21 * 24 * 3600), calendars: nil)
        return events.events(matching: range).prefix(300).map { event in
            Slot(title: event.title ?? "", start: event.startDate.timeIntervalSince1970 * 1000, end: event.endDate.timeIntervalSince1970 * 1000,
                 allDay: event.isAllDay, place: event.location ?? "")
        }
    }

    /// Skickar bara när något har ändrats sedan sist.
    func sync(_ backend: Backend) {
        guard readable else { return }
        let slots = upcoming()
        guard slots != sent else { return }
        sent = slots
        Task {
            do { try await backend.calendar(slots.map(\.body)) } catch { if sent == slots { sent = nil } }
        }
    }

    /// Lägger in ett förslag. Nil betyder att det gick bra, annars det som ska visas.
    func add(_ message: Message) async -> String? {
        guard let span = Self.span(message.data) else { return "Tiden gick inte att läsa." }
        if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            guard (try? await events.requestWriteOnlyAccessToEvents()) == true else { return "Tillåt kalendern för Duet i telefonens inställningar." }
        }
        guard let calendar = events.defaultCalendarForNewEvents else { return "Telefonen har ingen kalender att lägga in i." }
        let event = EKEvent(eventStore: events)
        event.calendar = calendar
        event.title = message.text
        event.startDate = span.start
        event.endDate = span.end
        event.isAllDay = span.allDay
        event.location = message.data.plats
        event.notes = message.data.notis
        do { try events.save(event, span: .thisEvent) } catch { return "Kalendern tog inte emot det." }
        return nil
    }

    nonisolated static func span(_ data: MessageData) -> (start: Date, end: Date, allDay: Bool)? {
        guard let day = data.date else { return nil }
        let form = DateFormatter()
        form.locale = Locale(identifier: "en_US_POSIX")
        form.dateFormat = "yyyy-MM-dd HH:mm"
        guard let start = form.date(from: day + " " + (data.time ?? "00:00")) else { return nil }
        guard data.time != nil else { return (start, start, true) }
        let end = data.slut.flatMap { form.date(from: day + " " + $0) }
        return (start, end ?? start.addingTimeInterval(3600), false)
    }

    /// ”29 december kl. 14:00”
    nonisolated static func when(_ data: MessageData) -> String {
        guard let span = span(data) else { return data.date ?? "" }
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        style.locale = Locale(identifier: "sv_SE")
        style.calendar = Calendar(identifier: .gregorian)
        let day = span.start.formatted(style)
        let hours = data.time.map { time in data.slut.map { "\(time) till \($0)" } ?? "kl. " + time } ?? "hela dagen"
        return day.prefix(1).uppercased() + day.dropFirst() + ", " + hours
    }
}

/// Ett gratis Apple-konto ger appar som gäller i sju dagar. Datumet står i filen som följer med när appen signeras.
/// Servern förnyar utan att röra appen, så då är det serverns datum som stämmer.
enum Signing {
    static let key = "giltig-till"
    static var expires: Date? {
        let told = UserDefaults.standard.double(forKey: key)
        return [inside, told > 0 ? Clock.date(told) : nil].compactMap { $0 }.max()
    }

    private static let inside: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: url) else { return nil }
        return date(in: data)
    }()

    static func date(in data: Data) -> Date? {
        guard let first = data.range(of: Data("<?xml".utf8)), let last = data.range(of: Data("</plist>".utf8)), first.lowerBound < last.upperBound else { return nil }
        let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: first.lowerBound..<last.upperBound), format: nil)
        return (plist as? [String: Any])?["ExpirationDate"] as? Date
    }

    static var text: String? {
        guard let expires else { return nil }
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).hour().minute()
        style.locale = Locale(identifier: "sv_SE")
        return expires.formatted(style)
    }
}

/// Säger till servern vilken tidszon telefonen är i, även när appen väcks i bakgrunden på resa.
enum ZoneLink {
    private static let key = "zon"

    static func told(_ zone: String) { UserDefaults.standard.set(zone, forKey: key) }

    @MainActor
    static func sync(_ server: Backend) async {
        NSTimeZone.resetSystemTimeZone()
        let zone = TimeZone.current.identifier
        guard UserDefaults.standard.string(forKey: key) != zone else { return }
        if (try? await server.change(["zon": zone])) != nil { told(zone) }
    }
}
