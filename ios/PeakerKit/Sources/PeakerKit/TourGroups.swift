import Foundation

/// A list of tours grouped by country, mountain region and peak: the order `TourFilter.countries(of:)` lists the
/// places in.
public struct TourGroups: Sendable, Equatable {
    public struct Country: Sendable, Equatable {
        /// ISO code; nil: not known.
        public var code: String?
        public var regions: [Region]
    }

    public struct Region: Sendable, Equatable {
        /// nil: no named region.
        public var name: String?
        /// Tours without a peak last.
        public var peaks: [Peak]
    }

    public struct Peak: Sendable, Equatable {
        /// nil: tours without a peak.
        public var id: String?
        public var name: String
        /// Indices into the list, in its order.
        public var tours: [Int]
    }

    public var countries: [Country]

    /// Each tour appears once in every region it went to, under the first of its peaks there.
    public init(_ items: [TourFilter.Item]) {
        struct RegionKey: Hashable { var country: String?; var name: String? }
        struct PeakKey: Hashable { var region: RegionKey; var id: String? }
        var tours: [PeakKey: [Int]] = [:]
        for (index, item) in items.enumerated() {
            var seen = Set<RegionKey>()
            // A tour nothing is known about still has to show.
            let stops = item.stops.isEmpty ? [TourFilter.Stop(peakID: nil, name: "", country: nil, region: nil)] : item.stops
            for stop in stops {
                let region = RegionKey(country: stop.country, name: stop.region)
                guard seen.insert(region).inserted else { continue }
                tours[PeakKey(region: region, id: stop.peakID), default: []].append(index)
            }
        }
        countries = TourFilter.countries(of: items).map { country in
            Country(code: country.code, regions: country.regions.map { region in
                let key = RegionKey(country: country.code, name: region.name)
                var peaks = region.peaks.compactMap { peak in
                    tours[PeakKey(region: key, id: peak.id)].map { Peak(id: peak.id, name: peak.name, tours: $0) }
                }
                if let others = tours[PeakKey(region: key, id: nil)] { peaks.append(Peak(id: nil, name: "", tours: others)) }
                return Region(name: region.name, peaks: peaks)
            })
        }
        // `TourFilter.countries` skips tours without a stop.
        let bare = items.indices.filter { items[$0].stops.isEmpty }
        if !bare.isEmpty, !countries.contains(where: { country in
            country.code == nil && country.regions.contains { $0.name == nil }
        }) {
            let region = Region(name: nil, peaks: [Peak(id: nil, name: "", tours: bare)])
            if let last = countries.indices.last, countries[last].code == nil {
                countries[last].regions.append(region)
            } else {
                countries.append(Country(code: nil, regions: [region]))
            }
        }
    }
}
