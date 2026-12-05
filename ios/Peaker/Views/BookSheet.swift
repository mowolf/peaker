import PeakerKit
import SwiftUI

/// Docked to the map's bottom edge at all three heights. The grabber resizes the panel
/// without taking vertical scrolling away from the book, the editor, or search results.
struct BookSheet: View {
    @Environment(AppModel.self) private var model
    @GestureState private var drag: CGFloat = 0

    private static let barHeight: CGFloat = 108

    var body: some View {
        GeometryReader { geometry in
            let full = geometry.size.height
            let bar = min(Self.barHeight, full)
            let peek = min(full, max(bar, full * 0.42))
            let restingHeight = switch model.bookDetent {
            case .bar: bar
            case .peek: peek
            case .full: full
            }
            let height = min(full, max(bar, restingHeight - drag))
            VStack(spacing: 0) {
                grabber
                PeakBookView()
            }
            .frame(maxWidth: .infinity)
            .frame(height: height, alignment: .top)
            .clipped()
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                    .fill(Color(.systemGroupedBackground))
                    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                model.bookSheetTop = $0
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.smooth(duration: 0.28), value: model.bookDetent)
            .animation(drag == 0 ? .smooth(duration: 0.28) : nil, value: drag)
        }
        .modifier(AppSheets())
    }

    private var grabber: some View {
        Button {
            resize(up: model.bookDetent != .full)
        } label: {
            Capsule()
                .fill(.secondary.opacity(0.55))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("book.resize")
        .accessibilityLabel(model.bookDetent == .full ? Text("Collapse peak book") : Text("Expand peak book"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: resize(up: true)
            case .decrement: resize(up: false)
            @unknown default: break
            }
        }
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($drag) { value, state, _ in state = value.translation.height }
                .onEnded { value in
                    let distance = value.predictedEndTranslation.height
                    if abs(distance) > 32 { resize(up: distance < 0) }
                }
        )
    }

    private func resize(up: Bool) {
        let next: AppModel.BookDetent
        switch (model.bookDetent, up) {
        case (.bar, true), (.full, false): next = .peek
        case (.peek, true): next = .full
        case (.peek, false): next = .bar
        case (.full, true), (.bar, false): return
        }
        if !up { model.bookPath = [] }
        model.bookDetent = next
    }
}

/// Top of the book sheet, at every size: settings on the left, the search field, a new entry on the right.
/// (Importing history is in Settings.)
struct BookHeader: View {
    @Environment(AppModel.self) private var model
    let onNewEntry: () -> Void

    var body: some View {
        let bar = model.bookDetent == .bar
        HStack(spacing: 10) {
            circleButton("Settings", icon: "gearshape") { model.showSettings = true }
            Button { model.bookPath.append(.search); model.bookDetent = .full } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Peaks and entries").lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: Self.fieldHeight)
                .background(Color(.tertiarySystemFill), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search peaks and entries")
            circleButton("New Entry", icon: "plus", action: onNewEntry)
        }
        .padding(.horizontal, 16)
        .padding(.top, bar ? 12 : 4)
        .padding(.bottom, bar ? 12 : 6)
        .background(Color(.systemGroupedBackground))
        .animation(.smooth, value: model.bookDetent)
    }

    private static let fieldHeight: CGFloat = 44

    private func circleButton(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { circleIcon(icon) }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel(title)
    }

    private func circleIcon(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .background(Color(.tertiarySystemFill), in: .circle)
            .contentShape(.circle)
    }
}

/// What the map is waiting for or missing, as the first row of the book: no position yet, no offline data
/// here, or the start view's country still to download.
struct MapStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let map = model.map
        if let missing = model.missingCountry, map.mode == .flat {
            Section {
                Button { model.showDownloads = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Color.alpine)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(missing.name) isn't downloaded yet").font(.subheadline.weight(.semibold))
                            Text("Download it to see its mountains in 3D.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        } else if map.mode == .flat && map.regional == nil {
            Section {
                Label("Waiting for your position…", systemImage: "location")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else if map.mode == .flat && map.regional?.hasData == false {
            Section {
                Button { model.showDownloads = true } label: {
                    Label("No offline data here. Download a country…", systemImage: "square.dashed")
                        .font(.subheadline)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Search on the map, pushed in the book sheet: entries of your peak book and peaks (downloaded countries and
/// the worldwide list) in one list. An entry opens in the sheet; a peak opens its card while the map circles it.
struct BookSearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var peaks: [PeakInfo] = []
    @FocusState private var focused: Bool

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        let entries = text.isEmpty ? [] : model.peakBook.entries.filter { PeakBookView.matches($0, text) }
        List {
            if !entries.isEmpty {
                Section("In your peak book") {
                    ForEach(entries.prefix(20)) { stored in
                        NavigationLink(value: AppModel.BookRoute.entry(stored.fileName)) { BookRow(stored: stored) }
                    }
                }
            }
            if !peaks.isEmpty {
                Section("Peaks") {
                    ForEach(peaks, id: \.id) { peak in
                        Button { model.showPeakCard(peak, circle: true) } label: { PeakResultRow(peak: peak) }
                    }
                }
            }
        }
        .overlay {
            if text.isEmpty {
                ContentUnavailableView("Search the map", systemImage: "magnifyingglass",
                                       description: Text("Peaks all over the world, and the entries of your peak book."))
            } else if entries.isEmpty && peaks.isEmpty {
                ContentUnavailableView.search(text: text)
            }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Peaks and entries")
        .searchFocused($focused)
        .autocorrectionDisabled()
        .task(id: query) { await search() }
        .onAppear { focused = true }
    }

    /// Peaks in all installed peak data (debounced while typing).
    private func search() async {
        let text = query
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { peaks = []; return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let databases = model.packs.snapshot().peakDatabases
        let found = await Task.detached(priority: .userInitiated) {
            PeakDatabase.search(text, in: databases, limit: 30, includeWorld: true)
        }.value
        guard !Task.isCancelled else { return }
        peaks = found
    }
}

/// A peak found in search: name, height, distance from here; a tick when climbed.
private struct PeakResultRow: View {
    @Environment(AppModel.self) private var model
    let peak: PeakInfo

    var body: some View {
        let settings = model.settings
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(peak.displayName(language: settings.peakLanguage)).foregroundStyle(.primary)
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            switch model.peakBook.mark(of: peak.id) {
            case .climbed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .wishlist: Image(systemName: "heart.fill").foregroundStyle(.pink)
            default: EmptyView()
            }
        }
        .contentShape(.rect)
    }

    private var detail: String {
        var parts: [String] = []
        if let e = peak.elevation { parts.append(model.settings.elevation(e)) }
        if let here = model.currentViewpoint { parts.append(model.settings.distance(Geo.distance(here, peak.coordinate))) }
        return parts.joined(separator: " · ")
    }
}
