import PeakerKit
import SwiftUI

/// The sheet that always lies on the map, holding the peak book (`PeakBookView`), peak cards and search.
/// Three sizes: a search bar (just the map), a card with the stats (the start), the whole book. It can't be
/// swiped away, and the map stays usable under the two smaller sizes. The peak finder's button rides on its
/// top edge (`bookSheetTop`).
struct BookSheet: View {
    @Environment(AppModel.self) private var model

    static let barDetent = PresentationDetent.height(80)
    static let peekDetent = PresentationDetent.fraction(0.42)

    var body: some View {
        PeakBookView()
            .presentationBackground(Color(.systemGroupedBackground))
            .presentationDetents([Self.barDetent, Self.peekDetent, .large], selection: detent)
            .presentationBackgroundInteraction(.enabled(upThrough: Self.peekDetent))
            .presentationContentInteraction(.resizes)
            .interactiveDismissDisabled()
            .presentationDragIndicator(.visible)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { model.bookSheetTop = $0 }
            .modifier(AppSheets(screen: .map))
    }

    private var detent: Binding<PresentationDetent> {
        Binding(get: {
            switch model.bookDetent {
            case .bar: Self.barDetent
            case .peek: Self.peekDetent
            case .full: .large
            }
        }, set: { detent in
            model.bookDetent = detent == Self.barDetent ? .bar : detent == .large ? .full : .peek
        })
    }
}

/// The peak book beside the map, where the window has room for both (iPad): the same pages as in the sheet, always
/// at full height.
struct BookPanel: View {
    static let width: CGFloat = 380

    var body: some View {
        PeakBookView()
            .environment(\.isInBookPanel, true)
            .frame(width: Self.width)
            .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
            .overlay(alignment: .trailing) { Divider().ignoresSafeArea() }
            .modifier(AppSheets(screen: .map))
    }
}

extension EnvironmentValues {
    /// Inside `BookPanel`, which has no sizes: `AppModel.bookDetent` is only the sheet's.
    @Entry var isInBookPanel = false

    /// Room for two things side by side: an iPad's window, unless it is narrow. Not a large iPhone in landscape, which
    /// is wide but low. For views that fill the window: a sheet has its own size classes.
    var isRoomy: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }
}

/// The book overview's navigation bar: settings on the left, the search field in the middle, a new entry on the
/// right, as `BookHeader` shows them when the sheet is collapsed.
struct BookToolbar: ToolbarContent {
    let onSettings: () -> Void
    let onNewEntry: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape", action: onSettings)
        }
        ToolbarItem(placement: .principal) {
            BookSearchField(identifier: "book.search")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .topBarTrailing) {
            Button("New Entry", systemImage: "plus", action: onNewEntry)
        }
    }
}

/// The search field of the book sheet (a button: search opens as its own page).
struct BookSearchField: View {
    @Environment(AppModel.self) private var model
    let identifier: String

    var body: some View {
        Button {
            if model.bookPath.last != .search { model.bookPath.append(.search) }
            model.bookDetent = .full
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Peaks and entries").lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.body)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Search peaks and entries")
        .accessibilityIdentifier(identifier)
    }
}

/// Top of the book sheet when it is collapsed to a bar: settings on the left, the search field, a new entry on the right.
/// (Importing history is in Settings.)
struct BookHeader: View {
    @Environment(AppModel.self) private var model
    var collapsed = false
    let onNewEntry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            circleButton("Settings", icon: "gearshape") { model.showSettings = true }
            BookSearchField(identifier: collapsed ? "book.collapsedSearch" : "book.search")
            circleButton("New Entry", icon: "plus", action: onNewEntry)
        }
        .padding(.horizontal, 16)
    }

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

/// Search on the map, pushed in the book sheet: entries of your peak book and peaks (downloaded countries and
/// the worldwide list) in one list. An entry opens in the sheet; a peak opens its card while the map circles it.
struct BookSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isInBookPanel) private var isInPanel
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
        // An iPad shows no cancel button for a search in the panel: keep the bar with the back button.
        .searchPresentationToolbarBehavior(isInPanel ? .avoidHidingContent : .automatic)
        .autocorrectionDisabled()
        .task(id: query) { await search() }
        .onAppear { focused = isInPanel || model.bookDetent != .bar }
        .onChange(of: model.bookDetent) { _, detent in
            if !isInPanel { focused = detent == .full }
        }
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
                PeakSearchPlaceLabel(peak: peak)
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
