import PeakerKit
import SwiftUI

// Building blocks of the entry editor (`EntryEditorView`): bubbles in rows that wrap, a number tile, a card.

/// Lays its views out in rows, starting a new row when the next one doesn't fit; each row centred vertically.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (index, size) in line.items {
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var items: [(Int, CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            size.width = min(size.width, width)
            if !line.items.isEmpty, line.width + spacing + size.width > width {
                lines.append(line)
                line = Line()
            }
            line.width += (line.items.isEmpty ? 0 : spacing) + size.width
            line.height = max(line.height, size.height)
            line.items.append((index, size))
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }
}

/// A value in a bubble with a remove button: a peak, grade, hut or companion (with initials in their colour).
struct TagBubble: View {
    let text: String
    var systemImage: String? = nil
    /// Companions: a circle with the initials in this colour, the bubble tinted with it.
    var person: Color? = nil
    /// Tags: text and bubble in this colour (as on the entry page).
    var tint: Color? = nil
    /// Nil on the entry page: the bubble only shows the value.
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let person {
                Text(Self.initials(text))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(person, in: Circle())
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint ?? .primary)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color(.tertiarySystemFill), in: Circle())
                        // A bigger target than the drawn circle.
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-4)
                .accessibilityLabel("Remove \(text)")
            }
        }
        .padding(.leading, person == nil ? 12 : 4)
        .padding(.trailing, onRemove == nil ? 12 : 6)
        .frame(minHeight: 32)
        .background((person ?? tint).map { $0.opacity(0.14) } ?? Color(.tertiarySystemFill), in: Capsule())
    }

    /// "LB" for "Laura Brunner", "M" for "Mama".
    static func initials(_ name: String) -> String {
        String(name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }

    /// A colour per name, the same every time.
    static func color(for name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.18, green: 0.37, blue: 0.55), Color(red: 0.55, green: 0.18, blue: 0.37),
            Color(red: 0.18, green: 0.42, blue: 0.31), Color(red: 0.55, green: 0.29, blue: 0.18),
            Color(red: 0.36, green: 0.27, blue: 0.58), Color(red: 0.13, green: 0.45, blue: 0.50),
        ]
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[sum % palette.count]
    }
}

/// A dashed "+" bubble that adds something; just the "+" when the title is empty.
struct AddBubble: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if title.isEmpty {
                    Image(systemName: "plus")
                } else {
                    Label(title, systemImage: "plus")
                }
            }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, title.isEmpty ? 10 : 12)
                .frame(minHeight: 32)
                .overlay {
                    Capsule().strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.alpine)
    }
}

/// A horizontal line, drawn dashed under editable values.
struct HLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

extension View {
    /// The dashed underline that marks a value as editable.
    func editableUnderline() -> some View {
        padding(.bottom, 4).overlay(alignment: .bottom) {
            HLine().stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(.tertiary)
                .frame(height: 1.5)
        }
    }

    /// A white rounded card on the grouped background.
    func editorCard(cornerRadius: CGFloat = 18) -> some View {
        background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: cornerRadius))
    }

    /// A section's card on the entry page and in the editor: full width, inset from the screen's edges.
    func entryCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .editorCard()
            .padding(.horizontal, 16)
    }
}

/// A titled part of an entry (Tour, Route, Photos, Notes…), the same on the entry page and in the editor, so the
/// two line up: a small caps title, maybe an action on its right (the editor's), then the content.
struct EntrySection<Content: View, Accessory: View>: View {
    let title: String
    let content: Content
    let accessory: Accessory

    init(_ title: String, @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.5)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                accessory
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.alpine)
                    .buttonStyle(.plain)
            }
            // The same height with or without an action, so the editor and the page line up.
            .frame(height: 24)
            .padding(.horizontal, 20)
            content
        }
    }
}

extension EntrySection where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, content: content, accessory: { EmptyView() })
    }
}

/// A row in an entry's card: the symbol in a small box, then the content (a value and what it is, bubbles).
struct IconRow<Content: View>: View {
    let systemImage: String
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
    }
}

/// A number with its unit, typed in place in the tour card's row of numbers; empty = not recorded.
struct StatField: View {
    let title: LocalizedStringKey
    let systemImage: String
    let unit: String
    let decimals: Int
    @Binding var value: Double?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        // As the entry page shows the number: symbol, value, unit in one line (the title for VoiceOver).
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.alpine)
            TextField("–", text: $text)
                .keyboardType(decimals == 0 ? .numberPad : .decimalPad)
                .font(.headline.monospacedDigit())
                .focused($focused)
                .accessibilityLabel(Text(title))
            Text(unit).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .editableUnderline()
        .padding(.horizontal, 8)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { text = Self.format(value, decimals) }
        .onChange(of: text) {
            // Only typing changes the value (not showing it: rounding for display must not rewrite the file).
            guard focused else { return }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            value = trimmed.isEmpty ? nil : Double(trimmed.replacingOccurrences(of: ",", with: "."))
                ?? TourValues.metres(trimmed)
        }
        // Changed elsewhere (a track import, the unit setting): show it, unless the user is typing.
        .onChange(of: value) { if !focused { text = Self.format(value, decimals) } }
        .onChange(of: focused) { if !focused { text = Self.format(value, decimals) } }
    }

    private static func format(_ value: Double?, _ decimals: Int) -> String {
        value.map { TourValues.plain($0, decimals: decimals) } ?? ""
    }
}
