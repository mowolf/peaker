import Foundation

/// Placement of labels turned 45°, their text rising to the upper right from one common line above the peaks: side by
/// side they only need their height, not their width, so far more fit across a phone than lying flat.
public enum SlantedLabels {
    public struct Placed: Sendable, Hashable {
        public var id: String
        public var summitX: Double
        public var summitY: Double
        /// Where the text starts: the centre of the label's rounded left end, straight above the summit.
        public var x: Double
        public var y: Double
        /// Length of the text along the slant.
        public var length: Double
        public var height: Double

        /// Lower end of the label, where its leader line starts.
        public var leaderTop: Double { y + height / 2 }

        /// Whether a screen point is on the label (or within `margin` of it).
        public func contains(x px: Double, y py: Double, margin: Double = 0) -> Bool {
            let (u, v) = SlantedLabels.along(px - x, py - y)
            let r = height / 2 + margin
            return u >= -r && u <= length + r && abs(v) <= r
        }

        /// Upright boxes that together cover the label, for things that keep clear of it (`SymbolLayout`).
        public var boxes: [SymbolLayout.Box] {
            let r = height / 2
            let count = max(1, Int((length / height).rounded(.up)))
            return (0...count).map { i in
                let d = length * Double(i) / Double(count) * SlantedLabels.diagonal
                return SymbolLayout.Box(x: x + d - r, y: y - d - r, width: height, height: height)
            }
        }
    }

    /// sin 45° = cos 45°.
    public static let diagonal = 0.5.squareRoot()

    /// An offset on screen, along the slant (to the upper right) and across it (to the lower right).
    static func along(_ dx: Double, _ dy: Double) -> (u: Double, v: Double) {
        ((dx - dy) * diagonal, (dx + dy) * diagonal)
    }

    /// Most important first; a label that doesn't fit is left out.
    /// - Parameters:
    ///   - baseline: the line the labels start on; those of summits reaching up to it start higher
    ///   - gap: least distance between a summit and its label
    ///   - minY: labels don't start above this (summits higher up get none)
    ///   - maxX: right edge. Names running over it come after all complete ones, and only with at least half in view.
    ///   - previous: labels of the last frame; they get a priority bonus, so labels don't flicker while the view moves
    public static func place(_ candidates: [LabelLayout.Candidate], height: Double = 20, baseline: Double,
                             gap: Double = 16, spacing: Double = 0, minY: Double = 0, maxX: Double = .infinity,
                             maxLabels: Int = 40, previous: Set<String> = [], stickiness: Double = 0.25) -> [Placed] {
        func isCut(_ c: LabelLayout.Candidate) -> Bool { c.x + c.width * diagonal > maxX }
        func rank(_ c: LabelLayout.Candidate) -> Double {
            c.priority + (previous.contains(c.id) ? stickiness : 0) - (isCut(c) ? 1000 : 0)
        }
        var placed: [Placed] = []
        for c in candidates.sorted(by: { rank($0) > rank($1) }) {
            if placed.count >= maxLabels { break }
            let y = min(baseline, c.y - gap - height / 2)
            guard y >= minY, c.x + c.width * diagonal / 2 <= maxX else { continue }
            let label = Placed(id: c.id, summitX: c.x, summitY: c.y, x: c.x, y: y, length: c.width, height: height)
            if placed.allSatisfy({ !collide(label, $0, spacing: spacing) }) { placed.append(label) }
        }
        return placed
    }

    private static func collide(_ a: Placed, _ b: Placed, spacing: Double) -> Bool {
        // Both labels are upright boxes seen along the slant.
        let (u, v) = along(b.x - a.x, b.y - a.y)
        let r = (a.height + b.height) / 2
        if abs(v) < r + spacing, u < a.length + r, -u < b.length + r { return true }
        return crosses(leaderOf: a, b) || crosses(leaderOf: b, a)
    }

    /// Whether the leader line of `a` runs through label `b`.
    private static func crosses(leaderOf a: Placed, _ b: Placed) -> Bool {
        let dx = a.x - b.x
        let r = b.height / 2
        guard dx > -r, dx < b.length * diagonal + r else { return false }
        let middle = b.y - min(max(dx, 0), b.length * diagonal)
        let reach = r / diagonal  // half the label's thickness, measured straight down
        return middle + reach > a.leaderTop && middle - reach < a.summitY
    }
}
