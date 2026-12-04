import PeakerKit
import SwiftUI
import UniformTypeIdentifiers

// The tour log part of an entry (docs/tour-log-plan.md, phase 1): weather, ascent/descent, distance, times,
// difficulty, huts. Values are stored in metres/km/°C/minutes and shown in the unit setting.

/// What the tour parts of the editor have open (sheets, alerts, the file importer). Kept by the entry editor and
/// presented from its root (`TourSheets`), not from inside a row: a sheet presented from a list row closed again at
/// once and took the editor with it.
struct TourUI {
    var importsTrack = false
    var importing = false
    var imported: IdentifiedImport?
    var importError: String?
    var showsWeather = false
    var showsDifficulty = false
    var editsTime: TimeField?
    var showsHutPicker = false

    enum TimeField: String, Identifiable {
        case total, moving
        var id: String { rawValue }
    }

    struct IdentifiedImport: Identifiable {
        let id = UUID()
        let value: TrackImport
    }
}

/// The tour parts' sheets, alerts and file importer, attached to the editor's root.
struct TourSheets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var entry: PeakEntry
    @Binding var ui: TourUI
    /// The entry's file name without ".md", for the track copy.
    let stem: String

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $ui.importsTrack, allowedContentTypes: [.gpx, .kml, .tcx, .fit, .gzip, .xml]) { result in
                switch result {
                case .success(let url): read(url)
                case .failure(let error): ui.importError = error.localizedDescription
                }
            }
            .sheet(item: $ui.imported) { item in
                TrackImportSheet(result: item.value, entry: $entry, stem: stem)
                    .environment(model)
            }
            .sheet(isPresented: $ui.showsWeather) {
                WeatherPickerView(weather: $entry.tour.weather, temperature: $entry.tour.temperature)
                    .environment(model)
            }
            .sheet(isPresented: $ui.showsDifficulty) {
                DifficultyPickerView { entry.tour.difficulty.append($0) }
                    .environment(model)
            }
            .sheet(isPresented: $ui.showsHutPicker) {
                HutPickerView(near: entry.peaks.compactMap(\.coordinate) + (model.currentViewpoint.map { [$0] } ?? []),
                              trackPath: entry.tour.track, taken: entry.tour.huts) { entry.tour.huts.append($0) }
                    .environment(model)
            }
            .sheet(item: $ui.editsTime) { field in
                DurationPicker(title: field == .total ? "Total time" : "Moving time",
                               minutes: field == .total ? $entry.tour.time : $entry.tour.movingTime)
            }
            .modifier(TourAlerts(entry: $entry, ui: $ui))
    }

    private func read(_ url: URL) {
        ui.importing = true
        let packs = model.packs.snapshot()
        Task {
            defer { ui.importing = false }
            do {
                ui.imported = TourUI.IdentifiedImport(value: try await TrackImport.read(url, packs: packs))
            } catch {
                ui.importError = error.localizedDescription
            }
        }
    }
}

/// Import errors (apart from `TourSheets` to keep each modifier chain short to type-check).
private struct TourAlerts: ViewModifier {
    @Binding var entry: PeakEntry
    @Binding var ui: TourUI

    func body(content: Content) -> some View {
        content
            .alert("Couldn't import the track", isPresented: Binding(get: { ui.importError != nil },
                                                                     set: { if !$0 { ui.importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(ui.importError ?? "")
            }
    }
}

/// Hours and minutes wheels.
private struct DurationPicker: View {
    let title: LocalizedStringKey
    @Binding var minutes: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var hours = 0
    @State private var mins = 0

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                Picker("Hours", selection: $hours) {
                    ForEach(0..<48, id: \.self) { Text("\($0) h").tag($0) }
                }
                Picker("Minutes", selection: $mins) {
                    ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { Text("\($0) min").tag($0) }
                }
            }
            .pickerStyle(.wheel)
            .padding(.horizontal)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear", role: .destructive) {
                        minutes = nil
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        minutes = hours * 60 + mins
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(300)])
        .onAppear {
            let m = minutes ?? 0
            hours = min(47, m / 60)
            mins = (m % 60) / 5 * 5
        }
    }
}

/// Weather symbols (tap to add, again to remove; the order is kept) and the temperature.
struct WeatherPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var weather: [String]
    @Binding var temperature: ClosedRange<Double>?
    @State private var low = 10.0
    @State private var high = 10.0
    @State private var hasTemperature = false
    @State private var isRange = false

    var body: some View {
        let settings = model.settings
        NavigationStack {
            Form {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                        ForEach(WeatherCondition.allCases) { condition in
                            conditionButton(condition)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Weather")
                } footer: {
                    Text(weather.isEmpty ? String(localized: "Pick one or more, in the order the day went.")
                         : TourSummary.weather(PeakEntry.Tour(weather: weather), settings: settings, names: true) ?? "")
                }

                Section("Temperature") {
                    Toggle("Temperature", isOn: $hasTemperature)
                    if hasTemperature {
                        Toggle("Range (low – high)", isOn: $isRange)
                        Stepper(value: $low, in: -60...60) {
                            LabeledContent(isRange ? "Low" : "Temperature",
                                           value: "\(Int(low)) \(settings.temperatureUnit)")
                        }
                        if isRange {
                            Stepper(value: $high, in: -60...60) {
                                LabeledContent("High", value: "\(Int(high)) \(settings.temperatureUnit)")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Weather")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        saveTemperature(settings)
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            hasTemperature = temperature != nil
            if let t = temperature {
                low = settings.temperatureValue(t.lowerBound).rounded()
                high = settings.temperatureValue(t.upperBound).rounded()
                isRange = t.lowerBound != t.upperBound
            } else {
                low = settings.temperatureValue(10).rounded()
                high = settings.temperatureValue(18).rounded()
            }
        }
    }

    private func conditionButton(_ condition: WeatherCondition) -> some View {
        let index = weather.firstIndex { WeatherCondition(word: $0) == condition }
        return Button {
            if let index { weather.remove(at: index) } else { weather.append(condition.rawValue) }
        } label: {
            VStack(spacing: 4) {
                Text(condition.emoji).font(.title)
                Text(condition.localizedName).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(index == nil ? Color.clear : Color.accentColor.opacity(0.25), in: .rect(cornerRadius: 12))
            .overlay(alignment: .topTrailing) {
                if let index, weather.count > 1 {
                    Text(verbatim: "\(index + 1)").font(.caption2.bold()).padding(4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == nil ? [] : .isSelected)
    }

    private func saveTemperature(_ settings: AppSettings) {
        guard hasTemperature else { temperature = nil; return }
        let a = settings.celsius(fromTemperature: low)
        let b = isRange ? settings.celsius(fromTemperature: high) : a
        // One decimal in °C, so a °F value survives the round trip to the file and back.
        let lo = (min(a, b) * 10).rounded() / 10, hi = (max(a, b) * 10).rounded() / 10
        temperature = lo...hi
    }
}

/// Pick a grade from one of the scales, one used before, or type one.
struct DifficultyPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onPick: (String) -> Void
    @State private var query = ""
    @State private var known: [String] = []

    var body: some View {
        NavigationStack {
            List {
                let typed = Companions.clean(query)
                if !typed.isEmpty {
                    Section {
                        Button {
                            pick(Difficulty(typed).text)
                        } label: {
                            Label("Add “\(Difficulty(typed).localizedText)”", systemImage: "plus.circle")
                        }
                    }
                }
                let recent = known.filter { typed.isEmpty || $0.localizedCaseInsensitiveContains(typed) }
                if !recent.isEmpty {
                    Section("Used before") {
                        ForEach(recent, id: \.self) { text in
                            Button(Difficulty(text).localizedText) { pick(text) }
                        }
                    }
                }
                ForEach(DifficultyScale.allCases) { scale in
                    let grades = scale.grades.filter {
                        typed.isEmpty || $0.localizedCaseInsensitiveContains(typed)
                            || scale.localizedName.localizedCaseInsensitiveContains(typed)
                    }
                    if !grades.isEmpty {
                        Section(scale.localizedName) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                                ForEach(grades, id: \.self) { grade in
                                    Button(grade) { pick(Difficulty(scale: scale, grade: grade).text) }
                                        .buttonStyle(.bordered)
                                        .font(.subheadline.monospacedDigit())
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Difficulty")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Grade or description, e.g. easy")
            .autocorrectionDisabled()
            .onSubmit(of: .search) {
                let typed = Companions.clean(query)
                if !typed.isEmpty { pick(Difficulty(typed).text) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .onAppear { known = model.peakBook.knownDifficulties }
        }
    }

    private func pick(_ text: String) {
        onPick(text)
        dismiss()
    }
}

// MARK: - Display

/// One-line texts for the tour values, in the unit setting.
enum TourSummary {
    /// "☀️⛈ 2–14 °C"; with `names`: "☀️ Sunny, ⛈ Thunderstorm · 2–14 °C". Nil when nothing is recorded.
    @MainActor
    static func weather(_ tour: PeakEntry.Tour, settings: AppSettings, names: Bool = false) -> String? {
        let words = tour.weather.map { word in
            WeatherCondition(word: word).map { names ? "\($0.emoji) \($0.localizedName)" : $0.emoji } ?? word
        }
        var parts: [String] = []
        if !words.isEmpty { parts.append(words.joined(separator: names ? ", " : "")) }
        if let t = tour.temperature { parts.append(settings.temperature(t)) }
        return parts.isEmpty ? nil : parts.joined(separator: names ? " · " : " ")
    }

    /// "☀️ 14 °C · ⬆️1400 m ⬇️1400 m · 14.2 km · 6:30 (moving 5:10) · T4", or nil when the tour is empty.
    @MainActor
    static func line(_ tour: PeakEntry.Tour, settings: AppSettings) -> String? {
        var parts: [String] = []
        if let weather = weather(tour, settings: settings) { parts.append(weather) }
        let climb = [tour.ascent.map { "⬆️" + settings.ascent($0) }, tour.descent.map { "⬇️" + settings.ascent($0) }]
            .compactMap { $0 }
        if !climb.isEmpty { parts.append(climb.joined(separator: " ")) }
        if let d = tour.distance { parts.append(settings.tourDistance(d)) }
        switch (tour.time, tour.movingTime) {
        case let (t?, m?): parts.append(String(localized: "\(TourValues.formatMinutes(t)) (moving \(TourValues.formatMinutes(m)))"))
        case let (t?, nil): parts.append(TourValues.formatMinutes(t))
        case let (nil, m?): parts.append(String(localized: "moving \(TourValues.formatMinutes(m))"))
        case (nil, nil): break
        }
        if !tour.difficulty.isEmpty {
            parts.append(tour.difficulty.map { Difficulty($0).shortText }.joined(separator: ", "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// Stored in English, shown in the user's language: the names go through the string catalog (Localizable.xcstrings).
extension WeatherCondition {
    var localizedName: String { String(localized: String.LocalizationValue(name)) }
}

extension DifficultyScale {
    var localizedName: String { String(localized: String.LocalizationValue(name)) }
    var localizedPrefix: String { String(localized: String.LocalizationValue(prefix)) }
}

extension Difficulty {
    /// "Via ferrata B" in the user's language; free text as written.
    var localizedText: String { scale.map { "\($0.localizedPrefix) \(grade)" } ?? grade }
    /// Compact, for the list: "T4", "Via ferrata B", "WS+".
    var shortText: String {
        switch scale {
        case .hiking?, .snowshoe?, .mtb?, nil: grade
        case let scale?: "\(scale.localizedPrefix) \(grade)"
        }
    }
}
