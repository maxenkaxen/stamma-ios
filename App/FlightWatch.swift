import ActivityKit
import Foundation
import UIKit

/// Flygningen på låsskärmen. Den startas när appen är framme och det är dags, och sköter sig sedan själv, även i flygläge.
@MainActor
final class FlightWatch {
    static let shared = FlightWatch()
    /// iOS tar bort den ur ön efter åtta timmar, så den ska inte börja för tidigt.
    nonisolated private static let ahead = 6 * 3_600_000.0
    /// Så länge står "Framme i" kvar.
    nonisolated private static let after = 45 * 60_000.0
    /// Efter en stund görs den om när man ändå har appen uppe, så att de åtta timmarna börjar om.
    private static let old = 3_600_000.0
    private static let key = "flyg-visat"
    private var timer: Task<Void, Never>?

    /// Den som ska synas just nu, och den man byter till efteråt.
    nonisolated static func due(_ flights: [Flight], at now: Double) -> FlightActivity.ContentState? {
        let near = flights.filter { $0.lyfter - ahead < now && $0.landar + after > now }.sorted { $0.lyfter < $1.lyfter }
        guard let flight = near.first(where: { $0.landar > now }) ?? near.last else { return nil }
        return state(flight, flights, now)
    }

    nonisolated private static func state(_ flight: Flight, _ flights: [Flight], _ now: Double) -> FlightActivity.ContentState {
        // Det som ligger på låsskärmen får inte vara stort, och filerna behövs inte där.
        var shown = flight, next = flights.filter { $0.id != flight.id && $0.change(after: flight) != nil }.min { $0.lyfter < $1.lyfter }
        shown.biljett = []
        next?.biljett = []
        return FlightActivity.ContentState(flight: shown, stage: flight.stage(at: now), next: next)
    }

    /// Nästa gång något ändras medan appen är framme.
    nonisolated static func turn(_ flights: [Flight], after now: Double) -> Double? {
        flights.flatMap { [$0.lyfter - ahead, $0.lyfter, $0.landar, $0.landar + after] }.filter { $0 > now }.min()
    }

    func sync(_ flights: [Flight]) {
        timer?.cancel()
        let now = Clock.now
        if let turn = Self.turn(flights, after: now), turn - now < 24 * 3_600_000 {
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(turn - now + 500)) } catch { return }
                self?.sync(flights)
            }
        }
        let live = Activity<FlightActivity>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        guard let state = Self.due(flights, at: now) else { return live.forEach(end) }
        live.filter { $0.attributes.id != state.flight.id }.forEach(end)
        guard let mine = live.first(where: { $0.attributes.id == state.flight.id }) else {
            // Har man själv tagit bort den ska den inte komma tillbaka.
            if now - (shown[state.flight.id] ?? 0) > 7.5 * 3_600_000 { start(state) }
            return
        }
        if now - mine.attributes.began > Self.old, UIApplication.shared.applicationState == .active {
            end(mine)
            start(state)
            return
        }
        guard mine.content.state != state else { return }
        let content = ActivityContent(state: state, staleDate: state.turns)
        Task { await mine.update(content) }
    }

    /// Går att lägga dit för hand, om den inte redan ligger där.
    func canShow(_ flight: Flight) -> Bool {
        let now = Clock.now
        return flight.landar > now && flight.lyfter - now < 8 * 3_600_000 && !Activity<FlightActivity>.activities.contains {
            $0.attributes.id == flight.id && ($0.activityState == .active || $0.activityState == .stale)
        }
    }

    /// `false` när telefonen inte tillåter det.
    @discardableResult
    func show(_ flight: Flight, among flights: [Flight]) -> Bool {
        Activity<FlightActivity>.activities.forEach(end)
        return start(Self.state(flight, flights, Clock.now))
    }

    func clear() {
        timer?.cancel()
        Activity<FlightActivity>.activities.forEach(end)
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    private var shown: [String: Double] { UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Double] ?? [:] }

    @discardableResult
    private func start(_ state: FlightActivity.ContentState) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        let now = Clock.now
        let attributes = FlightActivity(id: state.flight.id, began: now)
        guard (try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: state.turns))) != nil else { return false }
        UserDefaults.standard.set(shown.filter { now - $0.value < 86_400_000 }.merging([state.flight.id: now]) { $1 }, forKey: Self.key)
        return true
    }

    private func end(_ live: Activity<FlightActivity>) { Task { await live.end(nil, dismissalPolicy: .immediate) } }
}
