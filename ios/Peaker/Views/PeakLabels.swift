import PeakerKit
import SwiftUI
import UIKit

/// What the peak finder's and the map's peak labels share: how a label reads (name, detail, the peak book symbol),
/// its measured width for `LabelLayout`, and which peaks the peak filter labels.
enum PeakLabelText {
    private static let nameFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
    private static let detailFont = UIFont.systemFont(ofSize: 11, weight: .regular)

    /// Width of the climbed/wishlist symbol and its space, as drawn by `text`.
    static let markWidth = 17.0

    /// Label width for `LabelLayout`: the text starts 9 pt into the frame, which is `width + 8` wide; plus the
    /// peak book symbol.
    static func width(name: String, detail: String, mark: PeakMark? = nil) -> Double {
        textWidth(name: name, detail: detail) + 10 + (mark == nil ? 0 : markWidth)
    }

    /// Width of a label's text as drawn by `text` (name + " " + detail).
    /// Character counts are far off for non-Latin scripts and wide letters.
    private static func textWidth(name: String, detail: String) -> Double {
        let nameWidth = (name as NSString).size(withAttributes: [.font: nameFont]).width
        let detailWidth = ((" " + detail) as NSString).size(withAttributes: [.font: detailFont]).width
        return Double((nameWidth + detailWidth).rounded(.up))
    }

    /// The label's text: the peak book symbol (tick: climbed, heart: wishlist), the name, then the detail.
    static func text(name: String, detail: String, mark: PeakMark?, color: Color, detailOpacity: Double) -> Text {
        var title = Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
        if let mark {
            let symbol = Text(Image(systemName: mark == .climbed ? "checkmark.circle.fill" : "heart.fill"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(mark == .climbed ? Color.green : Color.pink)
            title = Text("\(symbol) \(title)")
        }
        let detailText = Text(" " + detail).font(.system(size: 11, weight: .regular))
            .foregroundStyle(color.opacity(detailOpacity))
        return Text("\(title)\(detailText)")
    }
}

/// The label rows of the last frame, so labels keep their row (and stay put) while the view moves.
@MainActor
final class LabelRows {
    private var rows: [String: Int] = [:]

    /// `LabelLayout.place` (26 pt rows) preferring each label's row of the last frame; remembers this frame's rows.
    func place(_ candidates: [LabelLayout.Candidate], rows count: Int, gap: Double, minY: Double, maxX: Double,
               maxLabels: Int) -> [LabelLayout.Placed] {
        let placed = LabelLayout.place(candidates, rowHeight: 26, rows: count, gap: gap, minY: minY, maxX: maxX,
                                       maxLabels: maxLabels, previous: rows)
        rows = Dictionary(placed.map { ($0.id, $0.row) }, uniquingKeysWith: { first, _ in first })
        return placed
    }
}

/// The slanted labels of the last frame, so the same peaks stay labelled while the view moves.
@MainActor
final class SlantedLabelMemory {
    private var shown: Set<String> = []
    private static let height = 20.0
    /// Space between a label's rounded end and its text.
    static let textInset: CGFloat = 7

    /// Length between the centres of the rounded ends, from the width a flat label of the text takes
    /// (`PeakLabelText.width`: the text plus 10 pt).
    static func length(labelWidth: Double) -> Double { max(0, labelWidth - 10 + 2 * Double(textInset) - height) }

    func place(_ candidates: [LabelLayout.Candidate], baseline: Double, minY: Double, maxX: Double,
               maxLabels: Int) -> [SlantedLabels.Placed] {
        let placed = SlantedLabels.place(candidates, height: Self.height, baseline: baseline, minY: minY, maxX: maxX,
                                         maxLabels: maxLabels, previous: shown)
        shown = Set(placed.map(\.id))
        return placed
    }
}

extension MapPeakFilter {
    /// Whether a peak gets a label: a pinned one (the search target, the highlighted peak) always.
    func shows(mark: PeakMark?, pinned: Bool) -> Bool {
        switch self {
        case .all: true
        case .peakBook: mark != nil || pinned
        case .hidden: pinned
        }
    }
}
