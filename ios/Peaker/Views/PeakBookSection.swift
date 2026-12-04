import PeakerKit
import SwiftUI

/// Peak detail: mark as climbed, wishlist, and this peak's entries.
struct PeakBookSection: View {
    @Environment(AppModel.self) private var model
    let peak: PeakInfo
    @State private var error: String?
    @State private var pendingRemoval: StoredEntry?

    var body: some View {
        let book = model.peakBook
        let entries = book.entries(forPeak: peak.id)
        let planned = entries.first { $0.entry.status == .planned }
        // A climb without a date is waiting for its date: no second one.
        let undatedClimb = entries.contains { $0.entry.status == .summited && $0.entry.date == nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { perform { try book.markClimbed(peak, on: nil, language: language) } } label: {
                    Label(undatedClimb ? "Climbed" : "Mark as climbed",
                          systemImage: undatedClimb ? "checkmark.circle.fill" : "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(.primary)  // a normal button, not in the orange accent
                .disabled(undatedClimb)

                Button { toggleWishlist(planned) } label: {
                    Label(planned == nil ? "Wishlist" : "On wishlist", systemImage: planned == nil ? "heart" : "heart.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(planned == nil ? .primary : .pink)
            }
            .controlSize(.large)
            .sensoryFeedback(.success, trigger: entries.count)

            ForEach(entries) { stored in
                EntryRow(stored: stored) { day in
                    var entry = stored.entry
                    entry.date = day
                    perform { try book.save(stored, as: entry) }
                } onDelete: {
                    pendingRemoval = stored
                }
            }
        }
        .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .alert(removalTitle, isPresented: Binding(get: { pendingRemoval != nil },
                                                  set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { stored in
            Button("Delete", role: .destructive) { perform { try book.delete(stored) } }
            Button("Cancel", role: .cancel) {}
        } message: { stored in
            Text("\(stored.fileName) will be deleted, with any notes in it.")
        }
    }

    private var language: String? { model.settings.peakLanguage }

    private var removalTitle: String {
        pendingRemoval?.entry.status == .planned ? String(localized: "Remove from wishlist?") : String(localized: "Delete this entry?")
    }

    /// Off the wishlist: an entry without notes goes right away, one with notes asks first.
    private func toggleWishlist(_ planned: StoredEntry?) {
        guard let planned else {
            perform { try model.peakBook.addToWishlist(peak, language: language) }
            return
        }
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
}

/// One entry of this peak: status, date (changeable), title or first line, companions.
private struct EntryRow: View {
    let stored: StoredEntry
    let onDateChange: (DayDate) -> Void
    @State private var picksDate = false
    let onDelete: () -> Void

    var body: some View {
        let entry = stored.entry
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(statusText).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    if entry.status != .planned {
                        if entry.date == nil {
                            Button("Set date", systemImage: "calendar.badge.plus") { picksDate = true }
                                .font(.subheadline)
                        } else {
                            DatePicker("Date", selection: dateBinding, in: ...Date(), displayedComponents: .date)
                                .labelsHidden()
                                .datePickerStyle(.compact)
                        }
                    }
                }
                if let line = summary {
                    Text(line).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                NavigationLink {
                    EntryView(fileName: stored.fileName)
                } label: {
                    Label(summary == nil ? "Write about it" : "Open notes", systemImage: "square.and.pencil")
                        .font(.footnote.weight(.semibold))
                }
                if !entry.companions.isEmpty {
                    Label(entry.companions.joined(separator: ", "), systemImage: "person.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .contextMenu {
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
        .sheet(isPresented: $picksDate) {
            DayPickerSheet(title: "Date of the climb", day: nil, allowsFuture: false) { day in
                if let day { onDateChange(day) }
            }
        }
    }

    private var icon: String {
        switch stored.entry.status {
        case .summited: "checkmark.circle.fill"
        case .attempted: "arrow.uturn.down.circle"
        case .planned: "heart.fill"
        }
    }

    private var color: Color {
        switch stored.entry.status {
        case .summited: .green
        case .attempted: .orange
        case .planned: .pink
        }
    }

    private var statusText: String {
        switch stored.entry.status {
        case .summited: String(localized: "Climbed")
        case .attempted: String(localized: "Attempted")
        case .planned: String(localized: "On your wishlist")
        }
    }

    /// The entry's heading, else its first line of text.
    private var summary: String? {
        if let title = stored.entry.title { return title }
        return EntryPhotos.text(of: stored.entry.body).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    private var dateBinding: Binding<Date> {
        Binding(get: { stored.entry.date?.noon ?? Date() },
                set: { onDateChange(DayDate($0)) })
    }
}

extension DayDate {
    /// Noon on this day in the current time zone (a safe `Date` for pickers around DST changes).
    var noon: Date? {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }
}

/// Pick a day (or clear it): a calendar in its own sheet, so a date is only stored once chosen.
struct DayPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    let day: DayDate?
    /// Climbs are in the past; planned dates may be in the future.
    let allowsFuture: Bool
    /// The chosen day, or nil for "no date".
    let onDone: (DayDate?) -> Void
    @State private var selection = Date()

    var body: some View {
        NavigationStack {
            Group {
                if allowsFuture {
                    DatePicker(title, selection: $selection, displayedComponents: .date)
                } else {
                    DatePicker(title, selection: $selection, in: ...Date(), displayedComponents: .date)
                }
            }
            .datePickerStyle(.graphical)
            .labelsHidden()
            .padding(.horizontal)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                if day != nil {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("No Date", role: .destructive) {
                            onDone(nil)
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        onDone(DayDate(selection))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { selection = day?.noon ?? Date() }
    }
}
