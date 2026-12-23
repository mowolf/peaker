import PeakerKit
import SwiftUI

/// A hut's page (L-15), laid out like a peak's: its name, what is known about it (who runs it, sleeping places,
/// website), and the peak book entries that stopped there.
struct HutDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hut: HutInfo
    /// Pushed in the book sheet on the map instead of being its own sheet in the finder.
    var inSheet = false
    /// The entry opened from here, in the finder's sheet.
    @State private var openedEntry: String?

    var body: some View {
        if inSheet {
            content
        } else {
            NavigationStack {
                content
                    .navigationDestination(item: $openedEntry) { EntryView(fileName: $0) }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark", role: .close) { dismiss() }
                        }
                    }
            }
        }
    }

    private var content: some View {
        let entries = model.peakBook.entries.filter { $0.entry.tour.huts.contains { $0.id == hut.id } }
        let facts = self.facts
        return ScrollView {
            VStack(spacing: 24) {
                DetailHeader(eyebrow: String(localized: String.LocalizationValue(hut.kindName)),
                             title: hut.displayName(language: model.settings.peakLanguage),
                             elevation: hut.elevation, subject: nil)
                if !facts.isEmpty || website != nil {
                    VStack(spacing: 0) {
                        ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                            if index > 0 { Divider().padding(.leading, 44) }
                            RouteRow(systemImage: fact.icon, tint: Color.alpine, title: fact.value, subtitle: fact.title)
                        }
                        if let website {
                            if !facts.isEmpty { Divider().padding(.leading, 44) }
                            Link(destination: website) {
                                RouteRow(systemImage: "safari", tint: Color.alpine, title: website.host() ?? website.absoluteString,
                                         subtitle: String(localized: "Website"))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .entryCard()
                }
                if !entries.isEmpty {
                    EntrySection(String(localized: "In your peak book")) {
                        VStack(spacing: 0) {
                            ForEach(entries) { stored in
                                if stored.id != entries.first?.id { Divider() }
                                Button { open(stored) } label: {
                                    BookRow(stored: stored)
                                        .padding(.vertical, 8)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .entryCard()
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Show on Map", systemImage: "map") {
                    if !inSheet { dismiss() }
                    model.showHutOnMap(hut)
                }
            }
        }
    }

    private func open(_ stored: StoredEntry) {
        if inSheet { model.bookPath.append(.entry(stored.fileName)) } else { openedEntry = stored.fileName }
    }

    private var facts: [(icon: String, title: String, value: String)] {
        var facts: [(icon: String, title: String, value: String)] = []
        if let name = hut.operatorName, !name.isEmpty { facts.append(("person.2", String(localized: "Run by"), name)) }
        if let beds = hut.beds, beds > 0 { facts.append(("bed.double", String(localized: "Sleeping places"), beds.formatted())) }
        if let here = model.currentViewpoint {
            let distance = Geo.distance(here, hut.coordinate)
            if distance > 50 {
                let bearing = Int(Geo.bearing(from: here, to: hut.coordinate).rounded()) % 360
                facts.append(("location", String(localized: "From here"),
                              "\(model.settings.distance(distance)) \(CompassRibbon.cardinal(bearing))"))
            }
        }
        return facts
    }

    /// Web addresses only; the data sometimes leaves out "https://".
    private var website: URL? {
        guard let text = hut.website?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { return nil }
        return url
    }
}
