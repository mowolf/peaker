import PeakerKit
import SwiftUI

extension Effort.Level {
    var title: String {
        switch self {
        case .easy: String(localized: "Easy", comment: "Effort")
        case .medium: String(localized: "Medium", comment: "Effort")
        case .hard: String(localized: "Hard", comment: "Effort")
        }
    }

    var color: Color {
        switch self {
        case .easy: .green
        case .medium: .orange
        case .hard: .red
        }
    }
}

/// Nine rising bars in three groups (easy, medium, hard), filled up to the value.
struct EffortBars: View {
    let value: Int?
    var height: CGFloat = 44
    var spacing: CGFloat = 4

    var body: some View {
        HStack(alignment: .bottom, spacing: spacing * 2.5) {
            ForEach(Effort.Level.allCases, id: \.self) { level in
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(Array(level.range), id: \.self) { step in
                        let isFilled = step <= (value ?? 0)
                        Capsule()
                            .fill(isFilled ? level.color : Color(.tertiarySystemFill))
                            .frame(height: height * (0.3 + 0.7 * CGFloat(step) / CGFloat(Effort.range.upperBound)))
                    }
                }
            }
        }
        .frame(height: height, alignment: .bottom)
        .animation(.snappy(duration: 0.2), value: value)
    }
}

/// How hard the tour felt, to set by tapping or dragging across the bars.
struct EffortSlider: View {
    @Binding var value: Int?
    @State private var width: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Effort").font(.subheadline.weight(.semibold))
                Spacer()
                if let value, let level = Effort.level(of: value) {
                    Text(verbatim: "\(level.title) · \(value)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(level.color)
                        .contentTransition(.numericText(value: Double(value)))
                    Button("Remove effort", systemImage: "xmark.circle.fill") { self.value = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                } else {
                    Text("How hard did it feel?").font(.footnote).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 6) {
                EffortBars(value: value)
                HStack(spacing: 10) {
                    ForEach(Effort.Level.allCases, id: \.self) { level in
                        Text(level.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .contentShape(.rect)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onTapGesture(coordinateSpace: .local) { set(at: $0.x) }
            // Not from the first touch: scrolling the page may start here too.
            .gesture(DragGesture(minimumDistance: 8).onChanged { drag in
                set(at: drag.location.x)
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Effort")
            .accessibilityValue(accessibilityValue)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: value = Effort.clamped((value ?? 0) + 1)
                case .decrement: value = Effort.clamped((value ?? 2) - 1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("tour.effort")
        }
        .sensoryFeedback(.selection, trigger: value)
    }

    private var accessibilityValue: String {
        guard let value, let level = Effort.level(of: value) else { return String(localized: "Not set") }
        return "\(level.title), \(value)"
    }

    private func set(at x: CGFloat) {
        let step = Int((x / max(width, 1) * CGFloat(Effort.range.count)).rounded(.down)) + 1
        let new = Effort.clamped(step)
        if new != value { value = new }
    }
}

/// The effort on an entry's page.
struct EffortRow: View {
    let value: Int

    var body: some View {
        if let level = Effort.level(of: value) {
            IconRow(systemImage: "flame", tint: level.color) {
                HStack(spacing: 14) {
                    EntryLayout.valueLabel("\(level.title) · \(value)", subtitle: String(localized: "Effort"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    EffortBars(value: value, height: 24, spacing: 2).frame(width: 84)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
