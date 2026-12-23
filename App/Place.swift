import CoreLocation
import MapKit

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

    private let manager = CLLocationManager()
    private var asking: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<CLLocation, Error>?

    func words() async throws -> String {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { done in
                asking = done
                manager.requestWhenInUseAuthorization()
            }
        }
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { throw Problem.notAllowed }
        let here = try await withCheckedThrowingContinuation { done in
            waiting = done
            manager.requestLocation()
        }
        let address = await Self.address(here)
        return Self.sentence(address, here.coordinate)
    }

    nonisolated static func sentence(_ address: String?, _ spot: CLLocationCoordinate2D) -> String {
        let numbers = String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), spot.latitude, spot.longitude)
        guard let address, !address.isEmpty else { return "Jag är här: \(numbers). " }
        return "Jag är vid \(address) (\(numbers)). "
    }

    private static func address(_ place: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: place), let item = try? await request.mapItems.first else { return nil }
        let text = item.address?.shortAddress ?? item.address?.fullAddress ?? item.name
        return text?.replacingOccurrences(of: "\n", with: ", ")
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        Task { @MainActor in
            asking?.resume()
            asking = nil
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in
            waiting?.resume(returning: last)
            waiting = nil
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            waiting?.resume(throwing: Problem.notFound)
            waiting = nil
        }
    }
}
