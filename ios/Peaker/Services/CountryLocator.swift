import CoreLocation
import Foundation
import MapKit
import PeakerKit

/// ISO country code and time zone of a coordinate, from Apple's reverse geocoding. Needs the network: nil when
/// offline, and the caller falls back (country: the catalog's country boxes, `CountrySuggestions`; time zone:
/// `Sun.approximateTimeZone`).
@MainActor
final class CountryLocator {
    /// Answers by coordinate rounded to ~1 km (Apple rate-limits geocoding requests).
    private var cache: [String: Place] = [:]

    private struct Place: Sendable {
        var code: String?
        var timeZone: TimeZone?
    }

    func countryCode(at c: GeoCoordinate) async -> String? {
        await place(at: c)?.code
    }

    func timeZone(at c: GeoCoordinate) async -> TimeZone? {
        await place(at: c)?.timeZone
    }

    private func place(at c: GeoCoordinate) async -> Place? {
        let key = String(format: "%.2f,%.2f", c.latitude, c.longitude)
        if let place = cache[key] { return place }
        guard let place = await Self.lookUp(latitude: c.latitude, longitude: c.longitude) else { return nil }
        cache[key] = place
        return place
    }

    /// The request and its map items stay inside this nonisolated function; only the answer leaves it.
    nonisolated private static func lookUp(latitude: Double, longitude: Double) async -> Place? {
        guard let request = MKReverseGeocodingRequest(location: CLLocation(latitude: latitude, longitude: longitude)),
              let items = try? await request.mapItems, let item = items.first else { return nil }
        return Place(code: item.addressRepresentations?.region?.identifier, timeZone: item.timeZone)
    }
}
