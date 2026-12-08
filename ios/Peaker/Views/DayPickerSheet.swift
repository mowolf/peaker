import PeakerKit
import SwiftUI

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
