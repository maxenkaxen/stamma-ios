import CoreLocation
import MapKit

/// Frågar man efter något i närheten erbjuder skrivfältet platsen. Den skickas aldrig av sig själv.
enum Nearby {
    private static let words = try? NSRegularExpression(pattern: [
        #"\b(nära|närmas\w*|närheten|häromkring|här omkring|runt här|här runt|krokarna)\b"#,
        #"\bvar (är|e) (jag|ja|vi)\b"#,
        #"\bvar (finns|kan)\b"#,
        #"\bhur (kommer|tar) (jag|ja|vi) (mig|mej|oss|dit|till|hem)\b"#,
        #"^((jag|ja|vi) (är|e) )?här[.!?]?$"#,
    ].joined(separator: "|"), options: .caseInsensitive)

    static func asked(in text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count < 400, !clean.contains("Jag är vid "), !clean.contains("Jag är här: "), let words else { return false }
        return words.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)) != nil
    }
}

/// Var man är just nu, en enda gång och bara när man trycker på det. Hamnar som text i skrivfältet, så att man ser vad som skickas.
@MainActor
final class PlaceFinder: NSObject, CLLocationManagerDelegate {
    enum Problem: LocalizedError {
        case notAllowed, notFound
        var errorDescription: String? {
            switch self {
            case .notAllowed: "Tillåt plats för Duet i Inställningar."
            case .notFound: "Jag kan inte se var du är just nu."
            }
        }
    }

    private var manager: CLLocationManager?
    private var locating = false
    private var waiting: CheckedContinuation<CLLocation, Error>?

    func words() async throws -> String {
        let manager = CLLocationManager()
        let here = try await locate(manager, limit: .seconds(25)) {
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else { authorized(manager) }
        }
        try Task.checkCancellation()
        let address = await Self.address(here)
        try Task.checkCancellation()
        return Self.sentence(address, here.coordinate)
    }

    // En egen manager per fråga, så att ett sent svar inte hamnar i nästa utkast.
    func locate(_ source: CLLocationManager, limit: Duration, start: () -> Void) async throws -> CLLocation {
        try Task.checkCancellation()
        guard waiting == nil else { throw Problem.notFound }
        let timer = Task {
            do { try await Task.sleep(for: limit) } catch { return }
            finish(source, .failure(Problem.notFound))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                manager = source
                waiting = done
                start()
            }
        } onCancel: {
            Task { @MainActor in self.finish(source, .failure(CancellationError())) }
        }
    }

    private func authorized(_ source: CLLocationManager) {
        guard manager === source else { return }
        switch source.authorizationStatus {
        case .notDetermined: return
        case .authorizedWhenInUse, .authorizedAlways:
            guard !locating else { return }
            locating = true
            source.requestLocation()
        default: finish(source, .failure(Problem.notAllowed))
        }
    }

    private func finish(_ source: CLLocationManager, _ result: Result<CLLocation, Error>) {
        guard source === manager, let waiting else { return }
        self.waiting = nil
        manager = nil
        locating = false
        source.delegate = nil
        source.stopUpdatingLocation()
        waiting.resume(with: result)
    }

    nonisolated static func sentence(_ address: String?, _ spot: CLLocationCoordinate2D) -> String {
        let numbers = String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), spot.latitude, spot.longitude)
        guard let address, !address.isEmpty else { return "Jag är här: \(numbers). " }
        return "Jag är vid \(address) (\(numbers)). "
    }

    private static func address(_ place: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: place) else { return nil }
        // Koordinaterna räcker om det tar för lång tid att få fram en adress.
        let timer = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            request.cancel()
        }
        defer { timer.cancel() }
        guard let item = try? await request.mapItems.first else { return nil }
        let text = item.address?.shortAddress ?? item.address?.fullAddress ?? item.name
        return text?.replacingOccurrences(of: "\n", with: ", ")
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in authorized(manager) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let last = locations.last, last.horizontalAccuracy >= 0 else {
                return finish(manager, .failure(Problem.notFound))
            }
            finish(manager, .success(last))
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in finish(manager, .failure(Problem.notFound)) }
    }
}
