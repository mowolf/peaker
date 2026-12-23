import Foundation
import Observation
import PeakerKit

/// Country and mountain region of the peaks in lists of tours, for their filter (`TourFilter`). Looked up offline in
/// the outlines shipped with the app, each place once.
@MainActor
@Observable
final class TourPlaces {
    private(set) var isLoading = false
    private var known: [GeoCoordinate: PeakSearchPlaces.Place] = [:]

    /// A peak of a tour, or where a tour without one starts.
    struct Spot {
        var peakID: String?
        var name: String
        var coordinate: GeoCoordinate?
    }

    func load(_ spots: [Spot], map: MapModel) async {
        let missing = Set(spots.compactMap(\.coordinate)).subtracting(known.keys)
        guard !missing.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        let found = await PeakSearchPlaces.places(at: Array(missing), language: Locale.current.language.languageCode?.identifier,
                                                  outlines: await map.loadOutlines())
        known.merge(found) { _, new in new }
    }

    func item(day: DayDate?, edited: Date?, spots: [Spot], activities: [ActivityKind]) -> TourFilter.Item {
        TourFilter.Item(day: day, edited: edited, stops: spots.map { spot in
            let place = spot.coordinate.flatMap { known[$0] }
            return TourFilter.Stop(peakID: spot.peakID, name: spot.name, country: place?.country, region: place?.region)
        }, activities: activities)
    }

    func item(of stored: StoredEntry, tracks: [String: GeoCoordinate]) -> TourFilter.Item {
        item(day: stored.entry.date, edited: stored.modified, spots: Self.spots(of: stored, tracks: tracks),
             activities: stored.entry.activities)
    }

    /// - Parameter tracks: where tracks start, by entry (`MapTracks.starts`), for entries without a peak.
    static func spots(of stored: StoredEntry, tracks: [String: GeoCoordinate]) -> [Spot] {
        if stored.entry.peaks.isEmpty {
            return [Spot(peakID: nil, name: "", coordinate: tracks[stored.fileName])]
        }
        return zip(stored.entry.peaks, stored.resolvedIDs).map { peak, resolved in
            Spot(peakID: resolved ?? peak.id ?? peak.displayName, name: peak.displayName, coordinate: peak.coordinate)
        }
    }

    static func spots(of candidate: HistoryCandidate, language: String?) -> [Spot] {
        if candidate.peaks.isEmpty { return [Spot(peakID: nil, name: "", coordinate: candidate.place)] }
        return candidate.peaks.map {
            Spot(peakID: $0.id, name: $0.displayName(language: language), coordinate: $0.coordinate)
        }
    }
}
