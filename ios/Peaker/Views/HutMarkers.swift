import PeakerKit
import SwiftUI
import UIKit

/// A hut placed on the map or in the finder: a round symbol, with its name beside it where there is room.
struct HutMarker {
    var hut: HutInfo
    var name: String
    var center: CGPoint
    var nameFrame: CGRect?
    var isHighlighted = false

    static let size = 20.0
    private static let nameHeight = 18.0
    private static let font = UIFont.systemFont(ofSize: 11, weight: .semibold)
    private static let color = Color(red: 0.45, green: 0.27, blue: 0.13)

    /// Width of a name's box.
    static func width(of name: String) -> Double {
        Double((name as NSString).size(withAttributes: [.font: font]).width.rounded(.up)) + 12
    }

    struct Candidate {
        var hut: HutInfo
        var name: String
        /// `width(of: name)`, measured once.
        var width: Double
        var point: CGPoint
        var isHighlighted = false
    }

    /// The markers that fit, the most important first, clear of the peak labels.
    static func place(_ candidates: [Candidate], avoiding labels: [CGRect], width: Double, maxCount: Int) -> [HutMarker] {
        let byID = Dictionary(candidates.map { ($0.hut.id, $0) }, uniquingKeysWith: { first, _ in first })
        let placed = SymbolLayout.place(
            candidates.map { .init(id: $0.hut.id, x: $0.point.x, y: $0.point.y, nameWidth: $0.width) },
            avoiding: labels.map { .init(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) },
            size: size, nameHeight: nameHeight, maxX: width - 4, maxCount: maxCount)
        return placed.compactMap { p in
            guard let c = byID[p.id] else { return nil }
            let frame = p.nameX.map { CGRect(x: $0, y: p.y - nameHeight / 2, width: c.width, height: nameHeight) }
            return HutMarker(hut: c.hut, name: c.name, center: CGPoint(x: p.x, y: p.y), nameFrame: frame,
                             isHighlighted: c.isHighlighted)
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        if hypot(point.x - center.x, point.y - center.y) <= 22 { return true }
        return nameFrame?.insetBy(dx: -4, dy: -8).contains(point) ?? false
    }

    func draw(_ context: inout GraphicsContext) {
        let r = CGFloat(Self.size / 2)
        let tint = isHighlighted ? Color.blue : Self.color
        if let nameFrame {
            context.fill(Path(roundedRect: nameFrame, cornerRadius: nameFrame.height / 2), with: .color(.white.opacity(0.82)))
            let text = Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            context.draw(text, at: CGPoint(x: nameFrame.midX, y: nameFrame.midY))
        }
        context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
        context.fill(Path(ellipseIn: CGRect(x: center.x - r + 1.5, y: center.y - r + 1.5, width: 2 * r - 3, height: 2 * r - 3)),
                     with: .color(tint))
        var symbol = context.resolve(Image(systemName: hut.systemImage))
        symbol.shading = .color(.white)
        // Fitted, not stretched: the hut is wider than high, the cutlery the other way round.
        let full = symbol.size
        guard full.width > 0, full.height > 0 else { return }
        let scale = 11 / max(full.width, full.height)
        let w = full.width * scale, h = full.height * scale
        context.draw(symbol, in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
    }
}

/// The map's huts in the scene, on the ground of the built layers: computed once per frame, layers and set of huts, not
/// every time the map moves.
@MainActor
final class MapHutMemory {
    struct Entry {
        var hut: HutInfo
        var name: String
        var width: Double
        var point: SIMD3<Float>
        /// Index of the layer to test visibility against.
        var layer: Int
    }

    private struct Key: Equatable {
        var frame: MapFrame
        var layers: [UUID]
        var version: Int
        var highlighted: String?
        var language: String?
    }

    private var key: Key?
    private var cached: [Entry] = []
    /// Widths by name: the entries are made anew with every layer built, measuring over a thousand names each time.
    private var widths: [String: Double] = [:]

    /// The highlighted hut first, then as in `MapHuts.huts`.
    func entries(map: MapModel, huts: MapHuts, language: String?) -> [Entry] {
        let layers = map.layers
        guard let frame = map.frame, !layers.isEmpty else { return [] }
        let key = Key(frame: frame, layers: layers.map(\.id), version: huts.version, highlighted: huts.highlighted?.id,
                      language: language)
        if key == self.key { return cached }
        self.key = key
        let all = (huts.highlighted.map { [$0] } ?? []) + huts.huts.filter { $0.id != huts.highlighted?.id }
        cached = all.compactMap { hut -> Entry? in
            var p = frame.point(hut.coordinate, height: 0)
            for (index, layer) in layers.enumerated() {
                guard let ground = layer.groundHeight(x: p.x, z: p.z) else { continue }
                p.y = ground
                let name = hut.displayName(language: language)
                let width = widths[name] ?? HutMarker.width(of: name)
                widths[name] = width
                return Entry(hut: hut, name: name, width: width, point: p, layer: index)
            }
            return nil
        }
        return cached
    }
}

/// The finder's visible huts with their measured names, once per result and language.
@MainActor
final class FinderHutMemory {
    struct Entry {
        var visible: VisibleHut
        var name: String
        var width: Double
    }

    private var key: (result: Int, language: String?)?
    private var cached: [Entry] = []

    /// Huts before places to eat, then the nearest first.
    func entries(store: HorizonStore, language: String?) -> [Entry] {
        if let key, key.result == store.resultID, key.language == language { return cached }
        key = (store.resultID, language)
        cached = store.visibleHuts.sorted {
            let (a, b) = ($0.hut.kind == .restaurant, $1.hut.kind == .restaurant)
            return a == b ? $0.distance < $1.distance : b
        }
        .map { visible in
            let name = visible.hut.displayName(language: language)
            return Entry(visible: visible, name: name, width: HutMarker.width(of: name))
        }
        return cached
    }
}
