import PeakerKit
import SwiftUI
import UIKit

/// A peak's page, laid out like an entry's (`EntryView`): its name and 3D picture on top, its facts (place, height,
/// prominence, distance, position), then its entries in the peak book, or a button to add one. Top right: the
/// map, the peak finder, and the peak's state in the peak book (+ to add it, a green tick once climbed, a heart on the
/// wishlist) with the actions for it.
struct PeakDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let visible: VisiblePeak
    /// Pushed in the book sheet on the map (back button there) instead of being its own sheet in the finder.
    var inSheet = false
    @State private var about: (lang: String, title: String, text: String)?
    /// The entry open in the editor.
    @State private var editing: StoredEntry?
    /// The climb whose date is being picked.
    @State private var dating: StoredEntry?
    @State private var pendingRemoval: StoredEntry?
    @State private var error: String?

    var body: some View {
        if inSheet {
            content
        } else {
            NavigationStack { content }
        }
    }

    private var peak: PeakInfo { visible.peak }
    private var language: String? { model.settings.peakLanguage }

    private var content: some View {
        let entries = model.peakBook.entries(forPeak: peak.id)
        return ScrollView {
            VStack(spacing: 0) {
                DetailHeader(title: peak.displayName(language: language),
                             subtitle: otherNames.isEmpty ? nil : otherNames.joined(separator: " · "),
                             subject: peak.coordinate)
                PeakFactsCard(peak: peak)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                if entries.isEmpty {
                    Button(action: addFirstEntry) {
                        Label("Add to your peak book", systemImage: "plus")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.alpine)
                    .controlSize(.large)
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .accessibilityIdentifier("peak.addEntry")
                }
                ForEach(entries) { stored in
                    entrySection(stored)
                }
                aboutSection
                    .padding(.horizontal, 16)
                    .padding(.top, 28)
            }
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(entries) }
        .sensoryFeedback(.success, trigger: entries.count)
        .task(id: peak.id) { loadAbout() }
        .sheet(item: $editing) { stored in
            NavigationStack {
                EntryEditorView(stored: stored, onClose: { _ in })
            }
            .environment(model)
        }
        .sheet(item: $dating) { stored in
            DayPickerSheet(title: "Date of the climb", day: nil, allowsFuture: false) { day in
                guard let day else { return }
                var entry = stored.entry
                entry.date = day
                perform { try model.peakBook.save(stored, as: entry) }
            }
        }
        .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .alert("Remove from wishlist?", isPresented: Binding(get: { pendingRemoval != nil },
                                                             set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { stored in
            Button("Delete", role: .destructive) { perform { try model.peakBook.delete(stored) } }
            Button("Cancel", role: .cancel) {}
        } message: { stored in
            Text("\(stored.fileName) will be deleted, with any notes in it.")
        }
    }

    /// The Wikipedia intro, else a link to the article.
    @ViewBuilder
    private var aboutSection: some View {
        if let about {
            AboutSection(about: about)
        } else if let url = wikipediaURL {
            Link(destination: url) {
                Label("Wikipedia", systemImage: "book")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
    }

    // MARK: Entries

    /// One entry of the peak: its state and date (with Edit), then what it tells, as on the entry's page.
    private func entrySection(_ stored: StoredEntry) -> some View {
        let entry = stored.entry
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: entry.status.symbol)
                    .foregroundStyle(entry.status.color)
                Text(entry.status == .planned ? String(localized: "On your wishlist") : entry.eyebrow)
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.6)
                    .foregroundStyle(Color.alpine)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if entry.status != .planned && entry.date == nil {
                    Button("Set date", systemImage: "calendar.badge.plus") { dating = stored }
                        .font(.subheadline)
                }
                Button("Edit") { editing = stored }
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 20)
            if let title = entry.title, title != peak.displayName(language: language) {
                Text(title)
                    .font(.title3.bold())
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
            }
            EntryStory(stored: stored) { editing = stored }
        }
        .padding(.top, 28)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ entries: [StoredEntry]) -> some ToolbarContent {
        if !inSheet {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark", role: .close) { dismiss() }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            // On the map, and in the finder: switch to the map with this page in the book sheet.
            Button("Show on Map", systemImage: "map") {
                if !inSheet { dismiss() }
                model.showPeakCard(peak, circle: true)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Peaker", systemImage: "binoculars") {
                model.findInPeakFinder(visible)
                if !inSheet { dismiss() }  // in the book sheet, the card stays for when you come back
            }
            .accessibilityLabel("Find in the peak finder")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            statusMenu(entries)
        }
    }

    /// + while the peak isn't in the peak book, a green tick once climbed, a heart while on the wishlist.
    private func statusMenu(_ entries: [StoredEntry]) -> some View {
        let book = model.peakBook
        let climbed = entries.contains { $0.entry.status == .summited }
        let planned = entries.first { $0.entry.status == .planned }
        // A climb without a date is waiting for its date: "Mark as climbed" would not add a second one.
        let undatedClimb = entries.contains { $0.entry.status == .summited && $0.entry.date == nil }
        return Menu {
            if !undatedClimb {
                Button(climbed ? "Climbed again" : "Mark as climbed", systemImage: "checkmark.circle") {
                    perform { try book.markClimbed(peak, on: nil, language: language) }
                }
            }
            if let planned {
                Button("Remove from wishlist", systemImage: "heart.slash", role: .destructive) { removeWish(planned) }
            } else if !climbed {
                Button("Add to wishlist", systemImage: "heart") {
                    perform { try book.addToWishlist(peak, language: language) }
                }
            }
            Button("Write an entry", systemImage: "square.and.pencil", action: writeEntry)
        } label: {
            if climbed {
                Label("Climbed", systemImage: "checkmark")
            } else if planned != nil {
                Label("On your wishlist", systemImage: "heart.fill")
            } else {
                Label("Add to your peak book", systemImage: "plus")
            }
        }
        .tint(statusTint(climbed: climbed, planned: planned != nil))
        .accessibilityIdentifier("peak.status")
    }

    private func statusTint(climbed: Bool, planned: Bool) -> Color? {
        if climbed { return .green }
        return planned ? .pink : nil
    }

    /// The button below the facts: the peak as climbed (date to pick in the editor), open in the editor.
    private func addFirstEntry() {
        perform { editing = try model.peakBook.markClimbed(peak, on: nil, language: language) }
    }

    /// A new entry about the peak (another climb, or the first), open in the editor.
    private func writeEntry() {
        let entry = PeakEntry(date: nil, status: .summited, peaks: [PeakEntry.Peak(peak, language: language)])
        perform { editing = try model.peakBook.create(entry, resolvedIDs: [peak.id]) }
    }

    /// Off the wishlist: an entry without notes goes right away, one with notes asks first.
    private func removeWish(_ planned: StoredEntry) {
        if planned.entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            perform { try model.peakBook.delete(planned) }
        } else {
            pendingRemoval = planned
        }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try withAnimation(.smooth) { try change() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: About

    /// The Wikipedia intro stored with the peak data: in your language, else English, else the local one.
    private func loadAbout() {
        let texts = PeakDatabase.texts(peakID: peak.id, in: model.packs.snapshot().peakDatabases)
        about = texts.first { $0.lang == language } ?? texts.first { $0.lang == "en" } ?? texts.first
    }

    private var otherNames: [String] {
        let shown: String = peak.displayName(language: language)
        var seen: Set<String> = [shown]
        var candidates: [String] = [peak.name]
        for language in ["local", "de", "fr", "it", "en"] {
            if let n = peak.names[language] { candidates.append(n) }
        }
        var result: [String] = []
        for name in candidates where seen.insert(name).inserted {
            result.append(name)
        }
        return result
    }

    private var wikipediaURL: URL? {
        guard let w = peak.wikipedia, let colon = w.firstIndex(of: ":") else { return nil }
        let lang = w[..<colon], title = w[w.index(after: colon)...].replacingOccurrences(of: " ", with: "_")
        return URL(string: "https://\(lang).wikipedia.org/wiki/\(title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title)")
    }
}

// MARK: - Shared with the entry page

/// The top of a peak's or an entry's page: a small coloured line (state and date), the name, other names or the
/// height, tags, and the peak's 3D picture beside it.
struct DetailHeader: View {
    @Environment(AppModel.self) private var model
    var eyebrow: String?
    let title: String
    var subtitle: String?
    var elevation: Double?
    var tags: [String] = []
    let subject: GeoCoordinate?

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                if let eyebrow {
                    Text(eyebrow)
                        .font(.footnote.weight(.semibold))
                        .textCase(.uppercase)
                        .kerning(0.6)
                        .foregroundStyle(Color.alpine)
                }
                Text(title)
                    .font(.system(size: 32, weight: .heavy))
                    .kerning(-0.8)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let elevation {
                    Text(model.settings.elevation(elevation))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                if !tags.isEmpty {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(EntryTags.display(tag))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.alpine)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.alpine.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 10)
            .accessibilityElement(children: .combine)
            if let subject, let image = model.portraits.image(for: subject) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 140, height: 140)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
        .task(id: "\(subject.map(PeakPortraits.key) ?? "")-\(model.packs.version)") {
            if let subject { model.portraits.request(subject) }
        }
    }
}

/// A peak's facts in one card, like the peak book's summary: range and country (as in search), then height,
/// prominence and the distance and direction from where you are side by side, then the position.
struct PeakFactsCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    let peak: PeakInfo
    @State private var place: String?

    private struct Request: Equatable {
        var peak: PeakInfo
        var locale: Locale
    }

    var body: some View {
        let metrics = self.metrics
        VStack(spacing: 0) {
            if let place {
                row(icon: "mappin.and.ellipse") {
                    Text(place)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
            }
            if !metrics.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(metrics.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(item.value)
                                .font(.headline.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, index == 0 ? 18 : 14)
                        .padding(.vertical, 12)
                        .accessibilityElement(children: .combine)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            row(icon: "location") {
                Text("Position").font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: coordinates)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .textSelection(.enabled)
            }
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = coordinates }
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
        .clipShape(.rect(cornerRadius: 22))
        .task(id: Request(peak: peak, locale: locale)) {
            let label = await model.map.peakSearchPlace(for: peak, locale: locale)
            if !Task.isCancelled { place = label }
        }
    }

    private func row(icon: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.alpine)
                .frame(width: 22)
            content()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var coordinates: String {
        String(format: "%.5f°, %.5f°", peak.coordinate.latitude, peak.coordinate.longitude)
    }

    private var metrics: [(title: String, value: String)] {
        let settings = model.settings
        var items: [(title: String, value: String)] = []
        if let e = peak.elevation { items.append((String(localized: "Elevation"), settings.elevation(e))) }
        if let p = peak.prominence, p > 0 { items.append((String(localized: "Prominence"), settings.elevation(p))) }
        if let here = model.currentViewpoint {
            let distance = Geo.distance(here, peak.coordinate)
            if distance > 50 {
                let bearing = Int(Geo.bearing(from: here, to: peak.coordinate).rounded()) % 360
                items.append((String(localized: "From here"),
                              "\(settings.distance(distance)) \(CompassRibbon.cardinal(bearing))"))
            }
        }
        return items
    }
}

/// The peak's Wikipedia intro, readable offline; source and licence (CC BY-SA 4.0) below it, as required.
private struct AboutSection: View {
    let about: (lang: String, title: String, text: String)
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("About").font(.headline)
            Text(about.text)
                .font(.callout)
                .lineLimit(expanded ? nil : 6)
                .textSelection(.enabled)
            if about.text.count > 320 {
                Button(expanded ? "Show less" : "Show more") { withAnimation(.smooth) { expanded.toggle() } }
                    .font(.footnote.weight(.semibold))
            }
            HStack(spacing: 4) {
                Text("From Wikipedia,")
                if let url = articleURL {
                    Link(about.title, destination: url)
                }
                Text("· CC BY-SA 4.0")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }

    private var articleURL: URL? {
        let title = about.title.replacingOccurrences(of: " ", with: "_")
        return URL(string: "https://\(about.lang).wikipedia.org/wiki/\(title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title)")
    }
}
