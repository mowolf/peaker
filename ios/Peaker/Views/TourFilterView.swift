import PeakerKit
import SwiftUI

/// The filter of a list of tours (peak book, import review): when, what was done, last edited, and where, by
/// country, mountain region and peak. Applies at once to the list behind.
struct TourFilterView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Binding var filter: TourFilter
    /// All tours of the list, for the places to choose from.
    let items: [TourFilter.Item]
    /// Offer "Last edited" (the peak book).
    var showsEdited = false

    private enum PeriodChoice { case any, thisYear, last12Months, custom }

    var body: some View {
        NavigationStack {
            Form {
                periodSection
                activitySection
                if showsEdited {
                    Picker("Last edited", selection: $filter.edited) {
                        ForEach(TourFilter.Edited.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                placesSection
            }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") { filter = TourFilter() }
                        .disabled(!filter.isActive)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
                        .accessibilityIdentifier("filter.done")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Tours shown: \(items.count { filter.matches($0) }) of \(items.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
    }

    // MARK: Activity

    @ViewBuilder
    private var activitySection: some View {
        let kinds = TourFilter.activities(of: items)
        // Nothing to choose while no tour has one.
        if kinds.contains(where: { $0.kind != .other }) {
            Section("Activity") {
                ForEach(kinds, id: \.kind) { choice in
                    let kind = choice.kind
                    ChoiceRow(title: kind.groupTitle, count: choice.count, isSelected: filter.activities.contains(kind)) {
                        if filter.activities.remove(kind) == nil { filter.activities.insert(kind) }
                    }
                }
            }
        }
    }

    // MARK: Date

    private var periodSection: some View {
        Section {
            Picker("Tour date", selection: periodChoice) {
                Text("Any").tag(PeriodChoice.any)
                Text("This year").tag(PeriodChoice.thisYear)
                Text("Last 12 months").tag(PeriodChoice.last12Months)
                Text("Custom…").tag(PeriodChoice.custom)
            }
            if case .between(let from, let to) = filter.period {
                DatePicker("From", selection: day(from) { filter.period = .between($0, to) }, displayedComponents: .date)
                DatePicker("To", selection: day(to) { filter.period = .between(from, $0) }, displayedComponents: .date)
            }
        }
    }

    private var periodChoice: Binding<PeriodChoice> {
        Binding(get: {
            switch filter.period {
            case .any: .any
            case .thisYear: .thisYear
            case .last12Months: .last12Months
            case .between: .custom
            }
        }, set: { choice in
            switch choice {
            case .any: filter.period = .any
            case .thisYear: filter.period = .thisYear
            case .last12Months: filter.period = .last12Months
            case .custom:
                // Start with everything: from the first tour's day to the last's.
                let days = items.compactMap(\.day), today = DayDate(Date())
                filter.period = .between(days.min() ?? today, max(days.max() ?? today, today))
            }
        })
    }

    private func day(_ value: DayDate, set: @escaping (DayDate) -> Void) -> Binding<Date> {
        Binding(get: { value.noon ?? Date() }, set: { set(DayDate($0)) })
    }

    // MARK: Places

    private var placesSection: some View {
        Section {
            if model.tourPlaces.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                ForEach(TourFilter.countries(of: items), id: \.code) { country in
                    DisclosureGroup {
                        ForEach(country.regions, id: \.name) { region in
                            regionRow(region, country: country.code)
                        }
                    } label: {
                        ChoiceRow(title: countryName(country.code), count: country.count,
                                 isSelected: filter.places.contains(.country(country.code))) {
                            toggle(.country(country.code), inside: [])
                        }
                    }
                }
            }
        } header: {
            Text("Location")
        } footer: {
            Text("Choose whole countries, mountain regions or single peaks. Open a country to see its regions.")
        }
    }

    @ViewBuilder
    private func regionRow(_ region: TourFilter.Region, country: String?) -> some View {
        let place = TourFilter.Place.region(region.name, country: country)
        let row = ChoiceRow(title: region.name ?? String(localized: "Other places"), count: region.count,
                           isSelected: filter.places.contains(place)) {
            toggle(place, inside: [.country(country)])
        }
        if region.peaks.isEmpty {
            row
        } else {
            DisclosureGroup {
                ForEach(region.peaks, id: \.id) { peak in
                    ChoiceRow(title: peak.name, count: peak.count, isSelected: filter.places.contains(.peak(peak.id))) {
                        toggle(.peak(peak.id), inside: [.country(country), place])
                    }
                }
            } label: {
                row
            }
        }
    }

    private func countryName(_ code: String?) -> String {
        code.map { CountryDisplay.name(for: $0, locale: locale) } ?? String(localized: "Other places")
    }

    /// Choosing a place inside a chosen one narrows it: the outer one goes.
    private func toggle(_ place: TourFilter.Place, inside outer: [TourFilter.Place]) {
        if filter.places.remove(place) == nil {
            filter.places.subtract(outer)
            filter.places.insert(place)
        }
    }
}

extension TourFilter.Edited {
    var title: String {
        switch self {
        case .any: String(localized: "Any")
        case .today: String(localized: "Today")
        case .last7Days: String(localized: "Last 7 days")
        case .last30Days: String(localized: "Last 30 days")
        }
    }
}

private struct ChoiceRow: View {
    let title: String
    let count: Int
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.alpine) : AnyShapeStyle(.secondary))
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text(verbatim: "\(count)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
