import PeakerKit
import SwiftUI

/// How the peak book and the import review sort (and group) their tours.
enum TourSorting: String, CaseIterable, Identifiable {
    case date, place, edited, status, tags, activity
    var id: String { rawValue }

    static let book: [TourSorting] = [.date, .place, .activity, .edited, .status, .tags]
    static let importReview: [TourSorting] = [.date, .place, .activity]

    var title: String {
        switch self {
        case .date: String(localized: "Tour date")
        case .place: String(localized: "Country, region, peak")
        case .edited: String(localized: "Last edited")
        case .status: String(localized: "Climbed, wishlist")
        case .tags: String(localized: "Tags")
        case .activity: String(localized: "Activity")
        }
    }
}

/// The choices of the sort menu (inside a `Menu`).
struct TourSortingPicker: View {
    @Binding var sorting: TourSorting
    let choices: [TourSorting]

    var body: some View {
        Picker("Sort by", selection: $sorting) {
            ForEach(choices) { Text($0.title).tag($0) }
        }
    }
}

/// A section of a tour list; sorted by place, with rows for peaks between the tours.
struct TourSection<Tour: Identifiable & Sendable>: Identifiable {
    enum Row: Identifiable {
        case peak(id: String, name: String, count: Int)
        case tour(Tour)

        var id: String {
            switch self {
            case .peak(let id, _, _): "peak|\(id)"
            case .tour(let tour): "tour|\(tour.id)"
            }
        }
    }

    var title: String
    var rows: [Row]
    /// Titles differ, except where a user's tag happens to match another section's title.
    var id: String

    init(_ title: String, _ tours: [Tour], id: String? = nil) {
        self.title = title
        self.id = id ?? title
        rows = tours.map(Row.tour)
    }

    /// One section per activity; a tour with several shows in each, one without last.
    static func byActivity(_ tours: [Tour], _ activities: (Tour) -> [ActivityKind]) -> [TourSection] {
        var byKind: [ActivityKind: [Tour]] = [:]
        for tour in tours {
            let kinds = activities(tour)
            for kind in kinds.isEmpty ? [.other] : kinds { byKind[kind, default: []].append(tour) }
        }
        return ActivityKind.allCases.compactMap { kind in
            byKind[kind].map { TourSection(kind.groupTitle, $0, id: kind.rawValue) }
        }
    }

    /// One section per mountain region, titled with its country too, so a tour through two regions shows in both.
    /// Peaks with several tours get a row of their own above them.
    static func byPlace(_ tours: [Tour], items: [TourFilter.Item], locale: Locale) -> [TourSection] {
        let other = String(localized: "Other places")
        return TourGroups(items).countries.flatMap { country in
            let countryName = country.code.map { CountryDisplay.name(for: $0, locale: locale) }
            return country.regions.map { region in
                let title = [countryName, region.name].compactMap(\.self).joined(separator: " · ")
                var section = TourSection(title.isEmpty ? other : title, [],
                                          id: "\(country.code ?? "?")|\(region.name ?? "?")")
                for peak in region.peaks {
                    if let id = peak.id, peak.tours.count > 1 {
                        section.rows.append(.peak(id: id, name: peak.name, count: peak.tours.count))
                    }
                    section.rows += peak.tours.map { .tour(tours[$0]) }
                }
                return section
            }
        }
    }
}

/// The name of a peak above its tours.
struct TourPeakHeader: View {
    let name: String
    let count: Int

    var body: some View {
        HStack {
            Label(name, systemImage: "mountain.2").font(.subheadline.weight(.semibold))
            Spacer(minLength: 4)
            Text(verbatim: "\(count)").font(.footnote.monospacedDigit())
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
