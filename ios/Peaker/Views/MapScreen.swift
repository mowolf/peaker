import PeakerKit
import RealityKit
import SwiftUI
import UIKit

/// The 3D map: our own terrain from the elevation tiles, peaks labelled where they can be seen.
/// Drag to move, pinch to zoom, twist to turn, drag two fingers up or down to tilt; 2D/3D switches between a
/// flat map and a bird's-eye view.
/// Zoomed out past the flat map's range it becomes a globe of the whole Earth.
struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @State private var dragStart: MapCamera?
    @State private var globeDragStart: GlobeCamera?
    /// Zoom value (flat: distance; globe: altitude) and magnification when the pinch started or changed mode.
    @State private var pinchBase: (value: Float, magnification: CGFloat)?
    @State private var rotateStart: Float?
    /// Pitch when a two-finger tilt started; while set, one-finger panning pauses.
    @State private var tiltStart: Float?
    /// Drag translation when panning resumed after a tilt, so the map doesn't jump.
    @State private var dragOrigin: CGSize = .zero
    @State private var labelMemory = MapLabelMemory()
    @State private var trackMemory = MapTrackMemory()

    var body: some View {
        let map = model.map
        GeometryReader { geo in
            let size = geo.size
            let usesGlobe = map.sceneUsesGlobe
            let entities = map.renderedEntities
            let startupOverview = usesGlobe && map.mode == .flat
            let labels = startupOverview ? [] : layoutLabels(size: size)
            // Read here, not only in the Canvas (whose drawing isn't observed): tracks loaded or toggled after the
            // first frame show at once, not after the map next moves.
            let trackState = (model.mapTracks.version, model.settings.mapTracks)
            let showsBookMarkers = model.settings.mapPeakFilter != .hidden
            ZStack {
                MapSceneView(camera: map.sceneCamera, entities: entities,
                             background: usesGlobe || entities.isEmpty ? Self.space : backgroundColor)
                    .allowsHitTesting(false)
                Canvas(rendersAsynchronously: false) { context, _ in
                    _ = trackState
                    guard !startupOverview else { return }
                    drawTracks(&context, size: size)
                    drawLeaders(&context, labels: labels)
                    // Labelled peaks show their peak book symbol in the label; the rest get a marker at the summit.
                    if showsBookMarkers {
                        drawBookMarkers(&context, size: size, skipping: Set(labels.filter { $0.mark != nil }.map(\.peak.id)))
                    }
                    drawPosition(&context, size: size)
                    drawLabels(&context, labels: labels)
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(size: size))
                .simultaneousGesture(pinchGesture)
                .simultaneousGesture(rotateGesture)
                .gesture(TiltGesture(onChanged: tilt, onEnded: endTilt))
                .onTapGesture(coordinateSpace: .local) { point in
                    model.map.stopCinematic()
                    if let hit = labels.first(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }) {
                        select(hit.peak)
                    } else if !startupOverview, let entry = trackHit(at: point, size: size) {
                        // A track: its entry in the book sheet.
                        model.bookPath = [.entry(entry)]
                        if model.bookDetent == .bar { model.bookDetent = .peek }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .overlay {
            if model.isPickingViewpoint && !model.hidesInterface { PickCrosshair() }
        }
        .overlay(alignment: .top) {
            if !model.hidesInterface {
                VStack(spacing: 10) {
                    if model.isPickingViewpoint {
                        PickPlaceCard().transition(.move(edge: .top).combined(with: .opacity))
                    }
                    MapTopControls()
                }
                .animation(.smooth, value: model.isPickingViewpoint)
                .transition(.opacity)
            }
        }
        .overlay {
            if model.hidesInterface {
                ShowInterfaceButton()
            } else {
                MapBottomControls().transition(.opacity)
            }
        }
        .animation(.smooth, value: model.hidesInterface)
        // The book sheet is always there, except while the interface is hidden.
        .sheet(isPresented: Binding(get: { !model.hidesInterface }, set: { _ in })) { BookSheet() }
        // The start view the first time (waits for a position), afterwards just what changed meanwhile.
        .task {
            model.map.setLines(contours: model.settings.mapContours, rivers: model.settings.mapRivers)
            await model.showStartView()
            refresh()
        }
        .onChange(of: model.settings.mapStyle) { refresh() }
        .onChange(of: model.settings.mapExaggeration) { refresh() }
        .onChange(of: model.packs.version) { refresh() }
        .onChange(of: model.settings.mapContours) {
            model.map.setLines(contours: model.settings.mapContours, rivers: model.settings.mapRivers)
        }
        .onChange(of: model.settings.mapRivers) {
            model.map.setLines(contours: model.settings.mapContours, rivers: model.settings.mapRivers)
        }
        .task { model.mapTracks.update(from: model.peakBook) }
        .onChange(of: model.peakBook.entries) { model.mapTracks.update(from: model.peakBook) }
        .preferredColorScheme(.light)
    }

    /// The style's sea colour, so whatever lies beyond the loaded area reads as open water.
    private var backgroundColor: UIColor {
        let w = model.settings.mapStyle.style.water
        return UIColor(red: CGFloat(w.r), green: CGFloat(w.g), blue: CGFloat(w.b), alpha: 1)
    }

    private static let space = UIColor(red: 0.01, green: 0.012, blue: 0.03, alpha: 1)

    private func refresh() {
        let map = model.map, packs = model.packs.snapshot()
        if map.mode == .globe {
            map.buildGlobe(style: model.settings.mapStyle, packs: packs, packVersion: model.packs.version)
        } else {
            map.update(settings: model.settings, packs: packs, packVersion: model.packs.version)
        }
    }

    /// During a gesture: start building where the view is going before the finger lifts (throttled in the model).
    private func refreshWhileMoving() {
        model.map.updateWhileMoving(settings: model.settings, packs: model.packs.snapshot(),
                                    packVersion: model.packs.version)
    }

    private func select(_ peak: PeakInfo) {
        model.showPeakCard(peak, circle: false)
    }

    // MARK: - Gestures

    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let map = model.map
                map.stopCinematic()
                if tiltStart != nil {
                    // Tilting: no panning; start afresh from here once the tilt ends.
                    dragStart = nil
                    dragOrigin = value.translation
                    return
                }
                let dx = Float(value.translation.width - dragOrigin.width)
                let dy = Float(value.translation.height - dragOrigin.height)
                if map.mode == .globe {
                    let start = globeDragStart ?? map.globe
                    if globeDragStart == nil { globeDragStart = start }
                    var moved = start.panned(dx: dx, dy: dy, height: Float(size.height))
                    moved.altitude = map.globe.altitude  // keep a simultaneous pinch
                    moved.heading = map.globe.heading
                    map.globe = moved.clamped()
                } else {
                    let start = dragStart ?? map.camera
                    if dragStart == nil { dragStart = start }
                    var moved = start.panned(dx: dx, dy: dy, width: Float(size.width), height: Float(size.height))
                    // Keep pinch and rotation of a simultaneous gesture.
                    moved.distance = map.camera.distance
                    moved.heading = map.camera.heading
                    moved.pitch = map.camera.pitch
                    map.camera = moved.clamped()
                    refreshWhileMoving()
                }
            }
            .onEnded { _ in
                dragStart = nil
                globeDragStart = nil
                dragOrigin = .zero
                refresh()
            }
    }

    /// Pinch zooms; past the flat map's farthest distance it turns into the globe, and back below
    /// `MapModel.globeExitAltitude`.
    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let map = model.map
                map.stopCinematic()
                let m = max(0.05, value.magnification)
                if tiltStart != nil { pinchBase = nil; return }  // two fingers tilting: no zoom
                let current = map.mode == .globe ? map.globe.altitude : map.camera.distance
                let base = pinchBase ?? (current, m)
                if pinchBase == nil { pinchBase = base }
                let wanted = base.value * Float(base.magnification / m)
                if map.mode == .flat {
                    if wanted > MapCamera.distanceRange.upperBound {
                        map.enterGlobe(settings: model.settings, packs: model.packs.snapshot(),
                                       packVersion: model.packs.version)
                        pinchBase = (map.globe.altitude, m)
                        return
                    }
                    var camera = map.camera
                    camera.distance = wanted
                    map.camera = camera.clamped()
                    map.cameraDidChange()
                    refreshWhileMoving()
                } else {
                    if wanted < MapModel.globeExitAltitude {
                        map.leaveGlobe(settings: model.settings, packs: model.packs.snapshot(),
                                       packVersion: model.packs.version)
                        pinchBase = (map.camera.distance, m)
                        return
                    }
                    var globe = map.globe
                    globe.altitude = wanted
                    map.globe = globe.clamped()
                }
            }
            .onEnded { _ in
                pinchBase = nil
                refresh()
            }
    }

    private var rotateGesture: some Gesture {
        RotateGesture()
            .onChanged { value in
                let map = model.map
                map.stopCinematic()
                let start = rotateStart ?? (map.mode == .globe ? map.globe.heading : map.camera.heading)
                if rotateStart == nil { rotateStart = start }
                let heading = start - Float(value.rotation.degrees)
                if map.mode == .globe {
                    map.globe.heading = heading
                    map.globe = map.globe.clamped()
                } else {
                    var camera = map.camera
                    camera.heading = heading
                    map.camera = camera.clamped()
                    refreshWhileMoving()
                }
            }
            .onEnded { _ in
                rotateStart = nil
                refresh()
            }
    }

    /// Two fingers dragged up tilt towards the horizon, down towards the flat map (flat map only).
    private func tilt(_ dy: CGFloat) {
        let map = model.map
        guard map.mode == .flat else { return }
        map.stopCinematic()
        let start = tiltStart ?? map.camera.pitch
        if tiltStart == nil { tiltStart = start }
        var camera = map.camera
        camera.pitch = start + Float(dy) * 0.3
        map.camera = camera.clamped()
        refreshWhileMoving()
    }

    private func endTilt() {
        guard tiltStart != nil else { return }
        tiltStart = nil
        refresh()
    }

    // MARK: - Labels

    struct MapLabel {
        var peak: PeakInfo
        var name: String
        var detail: String
        var summit: CGPoint
        var frame: CGRect
        var mark: PeakMark?
        var isHighlighted: Bool
    }

    private func layoutLabels(size: CGSize) -> [MapLabel] {
        let map = model.map
        let layers = map.layers
        guard map.mode == .flat, !layers.isEmpty else { return [] }
        let entries = labelMemory.entries(for: layers, settings: model.settings)
        let camera = map.camera
        let eye = camera.eye
        let w = Float(size.width), h = Float(size.height)
        let topInset: Float = 140, bottomInset: Float = 110
        let marks = model.peakBook.marks
        let highlighted = map.highlightedPeakID
        var candidates: [LabelLayout.Candidate] = []
        var byID: [String: (MapLabelMemory.Entry, PeakMark?)] = [:]
        var visibilityChecks = 0
        let density = model.settings.labelDensity
        // Few: the highest peaks in view, so look at the highest first.
        let ordered = density == .few
            ? entries.sorted { ($0.peak.elevation ?? 0) > ($1.peak.elevation ?? 0) } : entries
        for e in ordered {
            let mark = marks[e.peak.id]
            let isHighlighted = e.peak.id == highlighted
            switch model.settings.mapPeakFilter {
            case .all: break
            case .peakBook: if mark == nil && !isHighlighted { continue }
            case .hidden: if !isHighlighted { continue }
            }
            guard let s = camera.project(e.point, width: w, height: h),
                  s.x > -20, s.x < w + 20, s.y > topInset, s.y < h - bottomInset else { continue }
            // Visibility tests cost a few hundred samples each: plenty for the labels that can fit.
            if mark == nil && !isHighlighted {
                if visibilityChecks >= 220 { continue }
                visibilityChecks += 1
            }
            let layer = layers[e.layer]
            guard layer.grid.isVisible(e.point, from: eye, frame: layer.frame) else { continue }
            // Peaks from the peak book come first (after a search result), so they keep their names.
            let priority = e.peak.importance + (mark == nil ? 0 : 2) + (isHighlighted ? 100 : 0)
            candidates.append(.init(id: e.peak.id, x: Double(s.x), y: Double(s.y),
                                    width: e.width + (mark == nil ? 0 : PanoramaView.LabelMemory.markWidth),
                                    priority: priority))
            byID[e.peak.id] = (e, mark)
            // Few: highest first, so a handful more than will be shown is enough.
            if density == .few && candidates.count >= density.maxLabels * 3 { break }
        }
        if density == .few {
            candidates = LabelLayout.highest(candidates, count: density.maxLabels,
                                             pinned: highlighted.map { [$0] } ?? []) { id in
                byID[id]?.0.peak.elevation
            }
        }
        let maxLabels = switch density { case .few: candidates.count; case .normal: 16; case .many: 36 }
        let placed = LabelLayout.place(candidates, rowHeight: 26, rows: 3, gap: 12, minY: Double(topInset),
                                       maxX: Double(size.width) - 4, maxLabels: maxLabels, previous: labelMemory.rows)
        labelMemory.rows = Dictionary(placed.map { ($0.id, $0.row) }, uniquingKeysWith: { first, _ in first })
        return placed.compactMap { p in
            guard let found = byID[p.id] else { return nil }
            let e = found.0
            return MapLabel(peak: e.peak, name: e.name, detail: e.detail, summit: CGPoint(x: p.summitX, y: p.summitY),
                            frame: CGRect(x: p.x, y: p.y + 2, width: p.width, height: p.height - 4),
                            mark: found.1, isHighlighted: p.id == highlighted)
        }
    }

    /// Leader lines and summit dots: drawn first, so peak book markers and labels lie on top of them.
    private func drawLeaders(_ context: inout GraphicsContext, labels: [MapLabel]) {
        for label in labels {
            var leader = Path()
            leader.move(to: label.summit)
            leader.addLine(to: CGPoint(x: label.summit.x, y: label.frame.capsuleBottom(at: label.summit.x)))
            let color: Color = label.isHighlighted ? .blue : .white
            context.stroke(leader, with: .color(color.opacity(0.9)), lineWidth: label.isHighlighted ? 2 : 1)
            context.fill(Path(ellipseIn: CGRect(x: label.summit.x - 3, y: label.summit.y - 3, width: 6, height: 6)),
                         with: .color(color))
        }
    }

    /// Peak book peaks start their label with a tick (climbed) or heart (wishlist).
    private func drawLabels(_ context: inout GraphicsContext, labels: [MapLabel]) {
        for label in labels {
            let background = Path(roundedRect: label.frame, cornerRadius: label.frame.height / 2)
            // The selected peak (search result, "Show on map"): blue.
            context.fill(background, with: .color(label.isHighlighted ? .blue : .black.opacity(0.55)))
            var title = Text(label.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            if let mark = label.mark {
                let symbol = Text(Image(systemName: mark == .climbed ? "checkmark.circle.fill" : "heart.fill"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(mark == .climbed ? Color.green : Color.pink)
                title = Text("\(symbol) \(title)")
            }
            let detail = Text(" " + label.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
            context.draw(Text("\(title)\(detail)"), at: CGPoint(x: label.frame.minX + 9, y: label.frame.midY),
                         anchor: .leading)
        }
    }

    // MARK: - Tracks

    /// The peak book's tracks on the flat map, on the ground: red for tours done, pink dashes for planned routes.
    /// Drawn over the terrain (a ridge in front doesn't hide them), under the labels and markers.
    private func drawTracks(_ context: inout GraphicsContext, size: CGSize) {
        let map = model.map
        guard model.settings.mapTracks, map.mode == .flat else { return }
        var done = Path(), planned = Path()
        for line in visibleTrackLines(size: size) {
            for segment in line.screen {
                guard let first = segment.first else { continue }
                if line.isPlanned {
                    planned.move(to: first)
                    for p in segment.dropFirst() { planned.addLine(to: p) }
                } else {
                    done.move(to: first)
                    for p in segment.dropFirst() { done.addLine(to: p) }
                }
            }
        }
        let halo = StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
        let line = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        context.stroke(done, with: .color(.white.opacity(0.85)), style: halo)
        context.stroke(done, with: .color(Color(red: 0.86, green: 0.16, blue: 0.12)), style: line)
        context.stroke(planned, with: .color(.white.opacity(0.85)), style: halo)
        context.stroke(planned, with: .color(.pink), style: StrokeStyle(lineWidth: 2.5, lineCap: .round,
                                                                        lineJoin: .round, dash: [6, 5]))
    }

    private struct ScreenTrack {
        var id: String
        var isPlanned: Bool
        /// Runs of points in front of the camera.
        var screen: [[CGPoint]]
    }

    /// Tracks in view, projected: whole lines off screen are skipped by their bounding sphere.
    private func visibleTrackLines(size: CGSize) -> [ScreenTrack] {
        let map = model.map
        guard map.mode == .flat else { return [] }
        let camera = map.camera
        let w = Float(size.width), h = Float(size.height)
        let focal = h / 2 / tan(camera.fieldOfView * .pi / 360)
        var out: [ScreenTrack] = []
        for line in trackMemory.lines(map: map, tracks: model.mapTracks) {
            if let c = camera.project(line.center, width: w, height: h) {
                let r = line.radius / c.depth * focal + 6
                if c.x + r < 0 || c.x - r > w || c.y + r < 0 || c.y - r > h { continue }
            }
            var runs: [[CGPoint]] = []
            for segment in line.points {
                var run: [CGPoint] = []
                for p in segment {
                    if let s = camera.project(p, width: w, height: h) {
                        run.append(CGPoint(x: CGFloat(s.x), y: CGFloat(s.y)))
                    } else if !run.isEmpty {
                        runs.append(run)
                        run = []
                    }
                }
                if run.count > 1 { runs.append(run) }
            }
            if !runs.isEmpty { out.append(ScreenTrack(id: line.id, isPlanned: line.isPlanned, screen: runs)) }
        }
        return out
    }

    /// The entry of the track nearest a tap, within a finger's width.
    private func trackHit(at point: CGPoint, size: CGSize) -> String? {
        guard model.settings.mapTracks else { return nil }
        var best: (id: String, distance: CGFloat)?
        for track in visibleTrackLines(size: size) {
            for run in track.screen {
                for (a, b) in zip(run, run.dropFirst()) {
                    let d = Self.distance(point, a, b)
                    if d < 16, d < (best?.distance ?? .infinity) { best = (track.id, d) }
                }
            }
        }
        return best?.id
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        let x = a.x + t * dx - p.x, y = a.y + t * dy - p.y
        return (x * x + y * y).squareRoot()
    }

    /// Climbed peaks (green, with a tick) and wishlist peaks (pink heart) from the peak book, wherever they are in
    /// view, on the flat map and on the globe: from the entries' own coordinates, so they show even where no
    /// peak data is loaded and when there is no room for their label.
    /// - Parameter skipping: peaks whose label already carries the symbol: they keep the plain leader and dot.
    private func drawBookMarkers(_ context: inout GraphicsContext, size: CGSize, skipping: Set<String> = []) {
        let map = model.map
        let w = Float(size.width), h = Float(size.height)
        var seen = skipping
        // Climbed first: a peak both climbed and on an old wishlist entry shows as climbed.
        let entries = model.peakBook.entries.filter { $0.entry.status == .summited }
            + model.peakBook.entries.filter { $0.entry.status == .planned }
        for stored in entries {
            let climbed = stored.entry.status == .summited
            for (peak, resolved) in zip(stored.entry.peaks, stored.resolvedIDs) {
                guard let coordinate = peak.coordinate else { continue }
                let key = resolved ?? peak.id ?? "\(coordinate.latitude),\(coordinate.longitude)"
                guard seen.insert(key).inserted else { continue }
                let screen: (x: Float, y: Float)?
                if map.mode == .globe {
                    screen = map.globe.project(Globe.point(coordinate), width: w, height: h)
                } else if let frame = map.frame {
                    var p = frame.point(coordinate, height: peak.elevation ?? 0)
                    if peak.elevation == nil { p.y = map.groundHeight(x: p.x, z: p.z) ?? 0 }
                    screen = map.camera.project(p, width: w, height: h).map { ($0.x, $0.y) }
                } else {
                    screen = nil
                }
                guard let s = screen, s.x > -20, s.x < w + 20, s.y > -20, s.y < h + 20 else { continue }
                drawMarker(&context, at: CGPoint(x: CGFloat(s.x), y: CGFloat(s.y)), climbed: climbed,
                           small: map.mode == .globe)
            }
        }
    }

    private func drawMarker(_ context: inout GraphicsContext, at p: CGPoint, climbed: Bool, small: Bool) {
        let r: CGFloat = small ? 6 : 9
        context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
        context.fill(Path(ellipseIn: CGRect(x: p.x - r + 2, y: p.y - r + 2, width: 2 * r - 4, height: 2 * r - 4)),
                     with: .color(climbed ? .green : .pink))
        var symbol = context.resolve(Image(systemName: climbed ? "checkmark" : "heart.fill"))
        symbol.shading = .color(.white)
        let s = r * 1.05
        context.draw(symbol, in: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s))
    }

    /// Your position (GPS or the fixed viewpoint): a blue dot.
    private func drawPosition(_ context: inout GraphicsContext, size: CGSize) {
        guard let here = model.currentViewpoint else { return }
        let map = model.map
        let screen: (x: Float, y: Float)?
        if map.mode == .globe {
            screen = map.globe.project(Globe.point(here), width: Float(size.width), height: Float(size.height))
        } else {
            guard let frame = map.frame else { return }
            var p = frame.point(here, height: 0)
            p.y = map.groundHeight(x: p.x, z: p.z) ?? 0
            screen = map.camera.project(p, width: Float(size.width), height: Float(size.height)).map { ($0.x, $0.y) }
        }
        guard let s = screen else { return }
        let center = CGPoint(x: CGFloat(s.x), y: CGFloat(s.y))
        context.fill(Path(ellipseIn: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20)),
                     with: .color(.white))
        context.fill(Path(ellipseIn: CGRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14)),
                     with: .color(.blue))
    }
}

/// Label data per set of layers (names, widths, summit points), built once per layer change, units or
/// language; and the rows of the last frame so labels stay put while the map moves.
@MainActor
final class MapLabelMemory {
    struct Entry {
        var peak: PeakInfo
        var point: SIMD3<Float>
        var name: String
        var detail: String
        var width: Double
        /// Index of the layer to test visibility against.
        var layer: Int
    }

    var rows: [String: Int] = [:]
    private var key: ([UUID], UnitSystem, String?)?
    private var cached: [Entry] = []

    func entries(for layers: [MapTerrain], settings: AppSettings) -> [Entry] {
        let language = settings.peakLanguage
        let ids = layers.map(\.id)
        if let key, key.0 == ids, key.1 == settings.units, key.2 == language { return cached }
        var seen = Set<String>()
        var entries: [Entry] = []
        for (index, layer) in layers.enumerated() {
            for peak in layer.peaks.prefix(3000) where seen.insert(peak.id).inserted {
                let name = peak.displayName(language: language)
                let detail = peak.elevation.map { settings.elevation($0) } ?? ""
                entries.append(Entry(peak: peak, point: layer.point(of: peak), name: name, detail: detail,
                                     width: PanoramaView.LabelMemory.textWidth(name: name, detail: detail) + 10,
                                     layer: index))
            }
        }
        cached = entries.sorted { $0.peak.importance > $1.peak.importance }
        key = (ids, settings.units, language)
        return cached
    }
}

/// RealityKit scene without the camera image: the terrain model and a camera that follows `MapCamera`.
struct MapSceneView: UIViewRepresentable {
    let camera: SceneCamera
    /// Terrain layers (or the globe) to show.
    let entities: [ModelEntity]
    let background: UIColor

    @MainActor
    final class Coordinator {
        let anchor = AnchorEntity(world: .zero)
        let cameraEntity = PerspectiveCamera()
        var shown: [ModelEntity] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableGroundingShadows,
                              .disablePersonOcclusion, .disableFaceMesh, .disableAREnvironmentLighting]
        view.isUserInteractionEnabled = false
        let c = context.coordinator
        c.cameraEntity.camera.near = 0.05
        c.cameraEntity.camera.far = 8000
        c.anchor.addChild(c.cameraEntity)
        view.scene.addAnchor(c.anchor)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        let c = context.coordinator
        view.environment.background = .color(background)
        let wanted = entities
        if wanted.map(ObjectIdentifier.init) != c.shown.map(ObjectIdentifier.init) {
            for entity in c.shown where !wanted.contains(where: { $0 === entity }) { entity.removeFromParent() }
            // Also entities still under the anchor of a scene view that is gone (the map's and the finder's layers
            // outlive their views).
            for entity in wanted where entity.parent !== c.anchor { c.anchor.addChild(entity) }
            c.shown = wanted
        }
        c.cameraEntity.camera.fieldOfViewInDegrees = camera.fieldOfView
        c.cameraEntity.camera.near = camera.near
        c.cameraEntity.camera.far = camera.far
        c.cameraEntity.look(at: camera.target, from: camera.eye, upVector: camera.up, relativeTo: nil)
    }
}

// MARK: - Controls

/// Right: 2D/3D, "my position" and the map style in one pill; north below it only while the map is turned.
/// Left: a spinner while an area is being built. Everything else (search, settings, status) is in the book sheet.
private struct MapTopControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let loading = model.map.isBuilding || model.map.renderedEntities.isEmpty
        HStack(alignment: .top) {
            if loading {
                ProgressView()
                    .padding(12)
                    .glassEffect(.regular, in: .circle)
                    .transition(.blurReplace)
            }
            Spacer()
            viewControls
        }
        .animation(.smooth, value: loading)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var heading: Float { model.map.mode == .globe ? model.map.globe.heading : model.map.camera.heading }

    /// Turned away from north by more than a degree: only then is the north button shown.
    private var isRotated: Bool { min(heading, 360 - heading) > 1 }

    private var viewControls: some View {
        let map = model.map
        return GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                VStack(spacing: 0) {
                    if map.mode == .flat {
                        pillButton(map.camera.pitch > 80 ? "3D view" : "Flat map", action: toggleTilt) {
                            Text(map.camera.pitch > 80 ? "3D" : "2D").font(.headline)
                        }
                        Divider().frame(width: 28)
                    }
                    pillButton("My position", action: locate) {
                        Image(systemName: "location.fill").font(.title3)
                    }
                    Divider().frame(width: 28)
                    MapStyleMenu()
                }
                .glassEffect(.regular, in: .capsule)
                if isRotated {
                    GlassCircleButton(title: "North up", action: northUp) {
                        Image(systemName: "location.north.line.fill")
                            .font(.title3)
                            .rotationEffect(.degrees(Double(-heading)))
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .animation(.smooth, value: isRotated)
        .animation(.smooth, value: map.mode == .flat)
    }

    private func pillButton(_ title: LocalizedStringKey, action: @escaping () -> Void,
                            @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 52, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
    }

    private func toggleTilt() {
        var camera = model.map.camera
        camera.pitch = camera.pitch > 80 ? 55 : 90
        withAnimation(.smooth) { model.map.camera = camera.clamped() }
    }

    private func northUp() {
        if model.map.mode == .globe {
            model.map.globe.heading = 0
        } else {
            model.map.camera.heading = 0
        }
    }

    private func locate() {
        if let here = model.currentViewpoint { model.showOnMap(coordinate: here, peakID: nil) }
    }
}

/// The map's look, right on the map (the layers button): which peaks are labelled, height lines, rivers, tracks,
/// height exaggeration. The peak finder shows which peaks are labelled and the height lines and rivers of its 3D
/// terrain. Both can hide the interface.
struct MapStyleMenu: View {
    @Environment(AppModel.self) private var model
    /// The peak finder's menu.
    var isFinder = false
    var height: CGFloat = 48
    private static let exaggerations: [Double] = [1, 1.3, 1.6, 2]

    var body: some View {
        @Bindable var settings = model.settings
        Menu {
            Picker("Peaks", selection: $settings.mapPeakFilter) {
                ForEach(MapPeakFilter.allCases) { Text($0.title).tag($0) }
            }
            if isFinder {
                // Drawn on the 3D terrain only, not on the outlines.
                Section("3D terrain") {
                    Toggle("Height lines", isOn: $settings.mapContours)
                    Toggle("Rivers", isOn: $settings.mapRivers)
                }
            } else {
                Toggle("Height lines", isOn: $settings.mapContours)
                Toggle("Rivers", isOn: $settings.mapRivers)
                Toggle("Tracks", isOn: $settings.mapTracks)
                Picker("Height exaggeration", selection: exaggeration) {
                    ForEach(Self.exaggerations, id: \.self) { Text(verbatim: $0.formatted(.number.precision(.fractionLength(1))) + "×").tag($0) }
                }
                .pickerStyle(.menu)
            }
            Section {
                Button("Hide interface", systemImage: "eye.slash") { model.hidesInterface = true }
            }
        } label: {
            Image(systemName: "square.3.layers.3d")
                .font(.title3)
                .frame(width: 52, height: height)
                .contentShape(Rectangle())
        }
        // Two Texts: a conditional of two plain strings could pick the unlocalized `StringProtocol` overload.
        .accessibilityLabel(isFinder ? Text("View style") : Text("Map style"))
    }

    /// The nearest of the offered steps (the setting used to be a slider in 0.1 steps).
    private var exaggeration: Binding<Double> {
        Binding(get: {
            let value = model.settings.mapExaggeration
            return Self.exaggerations.min { abs($0 - value) < abs($1 - value) } ?? value
        }, set: { model.settings.mapExaggeration = $0 })
    }
}

/// Keep the download hint and finder button just above the native book sheet.
private struct MapBottomControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @State private var countryCode: String?

    private var mapCenter: GeoCoordinate? {
        let map = model.map
        if map.mode == .globe {
            // A whole-world view has no single country to offer.
            return map.globe.altitude <= 1500 ? map.globe.center : nil
        }
        return map.frame?.coordinate(x: map.camera.target.x, z: map.camera.target.z)
    }

    var body: some View {
        let center = mapCenter
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            let top = min(model.bookSheetTop ?? frame.maxY, frame.maxY) - frame.minY
            let hasRoom = model.bookDetent != .full && top > geo.safeAreaInsets.top + 68
            let showFinder = hasRoom && !model.isPickingViewpoint
            VStack {
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 10) {
                    if let countryCode, center != nil, !model.packs.isDownloaded(countryCode) {
                        downloadPill(countryCode)
                    }
                    Spacer(minLength: 0)
                    if showFinder {
                        GlassCircleButton(title: "Peak finder", glass: .regular.tint(.alpine),
                                          action: { model.screen = .finder }) {
                            Image(systemName: "binoculars.fill").font(.title3).foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, max(0, frame.height - top + 12))
            .opacity(hasRoom ? 1 : 0)
            .allowsHitTesting(hasRoom)
            .accessibilityHidden(!hasRoom)
            // The finder's map button takes the same place.
            .onChange(of: showFinder && frame.height > 0 ? (top - 12 - 26) / frame.height : nil, initial: true) { _, fraction in
                if let fraction { model.finderButtonFraction = fraction }
            }
        }
        .ignoresSafeArea()
        .task(id: center) {
            guard let center else {
                countryCode = nil
                return
            }
            // Let a drag settle briefly before testing outlines. A newer camera position cancels this lookup.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let code = await model.map.countryCode(at: center)
            if !Task.isCancelled { countryCode = code?.uppercased() }
        }
    }

    private func downloadPill(_ code: String) -> some View {
        let fallback = model.packs.catalog?.countries.first { $0.code == code }?.name
        let name = CountryDisplay.name(for: code, fallback: fallback, locale: locale)
        return Button {
            model.downloadCountryCode = code
            model.showDownloads = true
        } label: {
            Label("\(name) isn't downloaded yet", systemImage: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(minHeight: 44)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
    }
}

// MARK: - Picking a place for the peak finder

/// Crosshair in the middle of the map, where the camera looks: the place to pick.
private struct PickCrosshair: View {
    var body: some View {
        ZStack {
            Circle().stroke(.white, lineWidth: 3).frame(width: 30, height: 30)
            Circle().stroke(Color.alpine, lineWidth: 1.5).frame(width: 30, height: 30)
            Image(systemName: "plus").font(.body.weight(.bold)).foregroundStyle(Color.alpine)
        }
        .shadow(color: .black.opacity(0.35), radius: 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// While picking: what to do, and the place under the crosshair once it has offline data (downloaded countries
/// are coloured on the map, the others black).
private struct PickPlaceCard: View {
    @Environment(AppModel.self) private var model
    @State private var noData = false
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "scope").font(.title3).foregroundStyle(Color.alpine)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick a place").font(.subheadline.weight(.semibold))
                    Text(noData ? "No offline data there. Pick a place in a downloaded country."
                                : "Move the map until the crosshair is on the place, in a downloaded country.")
                        .font(.caption)
                        .foregroundStyle(noData ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button("Cancel") { model.cancelPickingViewpoint() }
                    .buttonStyle(.glass)
                Spacer(minLength: 0)
                Button { Task { await pick() } } label: {
                    Label("View from here", systemImage: "binoculars.fill")
                }
                .buttonStyle(.glassProminent)
                .tint(Color.alpine)
                .disabled(checking)
            }
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onChange(of: model.map.camera.target) { noData = false }
        .onChange(of: model.map.globe.center) { noData = false }
    }

    /// The place under the crosshair, if its country is downloaded.
    private func pick() async {
        let map = model.map
        let place: GeoCoordinate
        if map.mode == .globe {
            place = map.globe.center
        } else if let frame = map.frame {
            place = frame.coordinate(x: map.camera.target.x, z: map.camera.target.z)
        } else {
            return
        }
        checking = true
        defer { checking = false }
        let code = await map.countryCode(at: place)
        if let code, model.packs.isDownloaded(code.uppercased()) {
            model.pickViewpoint(place)
        } else {
            withAnimation(.smooth) { noData = true }
        }
    }
}

/// Two-finger vertical drag (to tilt the map), recognised alongside the pinch and rotation: only when both
/// fingers lie side by side and start moving up or down together, so a pinch or twist doesn't tilt.
struct TiltGesture: UIGestureRecognizerRepresentable {
    /// Vertical translation (points) since the tilt started.
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, pan.numberOfTouches == 2, let view = pan.view else {
                return false
            }
            let a = pan.location(ofTouch: 0, in: view), b = pan.location(ofTouch: 1, in: view)
            // Fingers side by side (less than 40° from horizontal) …
            guard abs(b.y - a.y) < abs(b.x - a.x) * 0.84 else { return false }
            // … moving mostly vertically.
            let v = pan.velocity(in: view)
            return abs(v.y) > abs(v.x) * 1.5
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .changed:
            onChanged(pan.translation(in: pan.view).y)
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }
}

extension CGRect {
    /// Where a vertical line at `x` meets the bottom of a capsule (a label with fully rounded ends): higher up
    /// near the ends, so a leader line touches the label instead of stopping short of it.
    func capsuleBottom(at x: CGFloat) -> CGFloat {
        let r = height / 2
        let dx = x < minX + r ? minX + r - x : x > maxX - r ? x - (maxX - r) : 0
        return midY + (r * r - min(dx * dx, r * r)).squareRoot()
    }
}

/// The tracks' points in the scene, on the ground of the built layers: computed once per frame, layers and set of
/// tracks, not every time the map moves.
@MainActor
final class MapTrackMemory {
    struct Line {
        var id: String
        var isPlanned: Bool
        var points: [[SIMD3<Float>]]
        /// Bounding sphere, to skip lines off screen.
        var center: SIMD3<Float>
        var radius: Float
    }

    private struct Key: Equatable {
        var frame: MapFrame
        var layers: [UUID]
        var version: Int
    }

    private var key: Key?
    private var cached: [Line] = []

    /// Farther than this (km) from the frame's centre there is no terrain to put a track on.
    private static let reach: Float = 1000

    func lines(map: MapModel, tracks: MapTracks) -> [Line] {
        guard let frame = map.frame else { return [] }
        let key = Key(frame: frame, layers: MapTerrain.Level.allCases.compactMap { map.terrains[$0]?.id },
                      version: tracks.version)
        if key == self.key { return cached }
        self.key = key
        cached = tracks.lines.compactMap { track -> Line? in
            let b = track.line.bounds
            let middle = frame.point(GeoCoordinate(latitude: (b.south + b.north) / 2, longitude: (b.west + b.east) / 2),
                                     height: 0)
            guard (middle.x * middle.x + middle.z * middle.z).squareRoot() < Self.reach else { return nil }
            var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
            let points = track.line.segments.map { segment in
                segment.map { c -> SIMD3<Float> in
                    var p = frame.point(c, height: 0)
                    p.y = map.groundHeight(x: p.x, z: p.z) ?? 0
                    low = pointwiseMin(low, p)
                    high = pointwiseMax(high, p)
                    return p
                }
            }
            let center = (low + high) / 2
            let d = high - low
            return Line(id: track.id, isPlanned: track.isPlanned, points: points, center: center,
                        radius: (d * d).sum().squareRoot() / 2)
        }
        return cached
    }
}
