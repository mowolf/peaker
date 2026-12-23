import PeakerKit
import SwiftUI

/// What was done and how hard it was, in one place: the activities to tick, and below each ticked one the grades of
/// its scales. A difficulty in the user's own words goes at the end. Changes apply at once.
struct ActivityPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var entry: PeakEntry
    @State private var typed = ""

    var body: some View {
        let graded = entry.gradedActivities
        let picked = graded.activities.map(\.kind)
        NavigationStack {
            List {
                Section {
                    ForEach(ActivityKind.choices) { kind in
                        let isPicked = picked.contains(kind)
                        activityRow(kind, isPicked: isPicked)
                        if isPicked {
                            ForEach(kind.scales) { scale in grades(of: scale, kind: kind) }
                        }
                    }
                } footer: {
                    Text("Choose one or more activities, then the difficulty below each.")
                }
                Section("In your own words") {
                    ForEach(graded.others, id: \.text) { difficulty in
                        HStack {
                            Text(difficulty.localizedText)
                            Spacer()
                            Button("Remove", systemImage: "xmark.circle.fill") {
                                entry.tour.difficulty.removeAll { Difficulty($0) == difficulty }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        TextField("Difficulty, e.g. easy", text: $typed)
                            .autocorrectionDisabled()
                            .onSubmit(addTyped)
                        if !Companions.clean(typed).isEmpty {
                            Button("Add", action: addTyped).buttonStyle(.borderless)
                        }
                    }
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", role: .confirm) {
                        addTyped()
                        dismiss()
                    }
                }
            }
        }
    }

    private func activityRow(_ kind: ActivityKind, isPicked: Bool) -> some View {
        Button {
            withAnimation { entry.setActivity(kind, !isPicked) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind.systemImage)
                    .foregroundStyle(Color.alpine)
                    .frame(width: 28)
                Text(kind.localizedSingularTitle).foregroundStyle(.primary)
                Spacer(minLength: 4)
                if isPicked { Image(systemName: "checkmark").foregroundStyle(Color.alpine).fontWeight(.semibold) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("activity.\(kind.rawValue)")
    }

    private func grades(of scale: DifficultyScale, kind: ActivityKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(scale.localizedName).font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                ForEach(scale.grades, id: \.self) { grade in
                    let difficulty = Difficulty(scale: scale, grade: grade)
                    let isPicked = entry.tour.difficulty.contains { Difficulty($0) == difficulty }
                    Button { entry.toggleGrade(difficulty, of: kind) } label: {
                        Text(grade)
                            .font(.subheadline.monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .foregroundStyle(isPicked ? Color.white : Color.primary)
                            .background(isPicked ? Color.alpine : Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func addTyped() {
        let text = Companions.clean(typed)
        typed = ""
        guard !text.isEmpty else { return }
        // "T4" typed here is a grade all the same.
        let difficulty = Difficulty(text)
        guard !entry.tour.difficulty.contains(where: { Difficulty($0) == difficulty }) else { return }
        if let scale = difficulty.scale {
            entry.toggleGrade(difficulty, of: entry.activities.first { $0.scales.contains(scale) } ?? scale.activity)
        } else {
            entry.tour.difficulty.append(difficulty.text)
        }
    }
}

extension ActivityKind {
    /// "Hike" in the user's language (the English name goes through the string catalog).
    var localizedSingularTitle: String { String(localized: String.LocalizationValue(singularTitle)) }

    /// As the title of a group of tours.
    var groupTitle: String { self == .other ? String(localized: "No activity") : localizedSingularTitle }
}

extension PeakEntry.GradedActivity {
    /// "T4", "UIAA V, French 6a": the scale is named where it isn't the activity's usual one.
    var gradesText: String? {
        guard !grades.isEmpty else { return nil }
        return grades.map { $0.scale == kind.scales.first ? $0.grade : $0.localizedText }.joined(separator: ", ")
    }

    /// "Ski tour WS+"
    var localizedText: String { [kind.localizedSingularTitle, gradesText].compactMap(\.self).joined(separator: " ") }
}
