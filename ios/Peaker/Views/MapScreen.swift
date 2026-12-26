import PeakerKit
import RealityKit
import SwiftUI
import UIKit

/// The 3D map: our own terrain from the elevation tiles, peaks labelled where they can be seen.
/// Drag to move, pinch to zoom, twist to turn, drag two fingers up or down to tilt; 2D/3D switches between a
/// flat map and a bird's-eye view.
/// With a mouse or trackpad: the wheel zooms, two fingers move, and ⌥ or the right button turns and tilts.
/// Zoomed out past the flat map's range it becomes a globe of the whole Earth.
struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isRoomy) private var isRoomy
    @State private var dragStart: MapCamera?
    @State private var globeDragStart: GlobeCamera?
    /// Zoom value (flat: distance; globe: altitude) and magnification when the pinch started or changed mode.
    @State private var pinchBase: (value: Float, magnification: CGFloat)?
    @State private var rotateStart: Float?
    /// Pitch when a two-finger tilt started; while set, one-finger panning pauses.
    @State private var tiltStart: Float?
    /// Heading and pitch when dragging with the right mouse button (or ⌥) started; panning pauses then too.
    @State private var turnStart: (heading: Float, pitch: Float)?
    /// Drag translation when panning resumed after a tilt, so the map doesn't jump.
    @State private var dragOrigin: CGSize = .zero
    @State private var labelMemory = MapLabelMemory()
    @State private var labelRows = LabelRows()
    @State private var trackMemory = MapTrackMemory()
    @State private var hutMemory = MapHutMemory()

    var body: some View {
        // The peak book: beside the map where there is room (iPad), else a sheet on it. Always there, except while the
        // interface is hidden. The map stays the same view in both, so resizing the window keeps it.
        HStack(spacing: 0) {
            if isRoomy && !model.hidesInterface {
                BookPanel().transition(.move(edge: .leading))
            }
            mapArea
        }
        .animation(.smooth, value: model.hidesInterface)
        .sheet(isPresented: Binding(get: { !model.hidesInterface && !isRoomy }, set: { _ in })) { BookSheet() }
        // The start view the first time (waits for a position), afterwards just what changed meanwhile.
        .task {
            model.map.setLines(contours: model.settings.mapContours, rivers: model.settings.mapRivers)
            await model.showStartView()
            refresh()
        }
        .onChange(of: model.map.isStarting) { _, starting in
            if !starting { model.map.prepareStartupGlobe(style: model.settings.mapStyle) }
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

    /// The map with its gestures and floating controls.
    private var mapArea: some View {
        let map = model.map
        return GeometryReader { geo in
            let size = geo.size
            let entities = map.renderedEntities
            let isStarting = map.isStarting  // covered: nothing to draw on it yet
            let labels = isStarting ? [] : layoutLabels(size: size)
            let huts = isStarting ? [] : layoutHuts(size: size, labels: labels)
            let hutArea = model.settings.mapHuts ? MapHuts.area(for: map, packVersion: model.packs.version) : nil
            // Read here, not only in the Canvas (whose drawing isn't observed): tracks loaded or toggled after the
            // first frame show at once, not after the map next moves.
            let trackState = (model.mapTracks.version, model.settings.mapTracks)
            let position = model.ownPosition  // here too: the dot moves with you while the map rests
            let showsBookMarkers = model.settings.mapPeakFilter != .hidden
            ZStack {
                MapSceneView(camera: map.sceneCamera, entities: entities,
                             background: map.mode == .globe || entities.isEmpty ? Self.space : backgroundColor,
                             savesPower: model.power.savesPower)
                    .allowsHitTesting(false)
                Canvas(rendersAsynchronously: false) { context, _ in
                    _ = trackState
                    guard !isStarting else { return }
                    drawTracks(&context, size: size)
                    for hut in huts { hut.draw(&context) }
                    drawLeaders(&context, labels: labels)
                    // Labelled peaks show their peak book symbol in the label; the rest get a marker at the summit.
                    if showsBookMarkers {
                        drawBookMarkers(&context, size: size, skipping: Set(labels.filter { $0.mark != nil }.map(\.peak.id)))
                    }
                    drawPosition(&context, size: size, here: position)
                    drawLabels(&context, labels: labels)
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(size: size))
                .simultaneousGesture(pinchGesture)
                .simultaneousGesture(rotateGesture)
                .gesture(TiltGesture(onChanged: tilt, onEnded: endTilt))
                .modifier(MapPointerGestures(size: size, onTurn: turn, onTurnEnded: endTurn))
                .onTapGesture(coordinateSpace: .local) { point in
                    model.map.stopCinematic()
                    if let hit = labels.first(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }) {
                        select(hit.peak)
                    } else if let hit = huts.first(where: { $0.contains(point) }) {
                        model.showHutCard(hit.hut)
                    } else if let entry = trackHit(at: point, size: size) {
                        // A track: its entry in the book sheet.
                        model.bookPath = [.entry(entry)]
                        if model.bookDetent == .bar { model.bookDetent = .peek }
                    }
                }
                if isStarting {
                    // Also keeps gestures off the map that can't be seen yet.
                    MapStartCover(visibleHeight: isRoomy ? size.height : model.bookSheetTop ?? size.height * 0.6)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.45), value: isStarting)
            .task(id: hutArea) {
                await model.mapHuts.load(hutArea, databases: model.packs.snapshot().peakDatabases)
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
                MapBottomControls(besideBook: isRoomy).transition(.opacity)
            }
        }
    }

    /// The style's sea colour, so whatever lies beyond the loaded area reads as open water.
    private var backgroundColor: UIColor {
        let w = model.settings.mapStyle.style.water
        return UIColor(red: CGFloat(w.r), green: CGFloat(w.g), blue: CGFloat(w.b), alpha: 1)
    }

    private static let space = UIColor(red: 0.01, green: 0.012, blue: 0.03, alpha: 1)

    private func refresh() { model.refreshMap() }

    private func refreshWhileMoving() { model.refreshMapWhileMoving() }

    private func select(_ peak: PeakInfo) {
        model.showPeakCard(peak, circle: false)
    }

    // MARK: - Gestures

    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let map = model.map
                map.stopCinematic()
                if tiltStart != nil || turnStart != nil {
                    // Tilting: no panning; start afresh from here once the tilt ends.
                    dragStart = nil
                    dragOrigin = value.translation
                    return
                }
                if map.mode == .globe ? dragStart != nil : globeDragStart != nil {
                    // A pinch turned the map into the globe or back: go on from here.
                    dragStart = nil
                    globeDragStart = nil
                    dragOrigin = value.translation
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
                if pinchBase == nil { model.map.settleOnGround() }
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
                let base = pinchBase ?? (model.mapZoom, m)
                if pinchBase == nil { pinchBase = base }
                // Turned into the globe or back: go on from there.
                if model.zoomMap(to: base.value * Float(base.magnification / m)) { pinchBase = (model.mapZoom, m) }
            }
            .onEnded { _ in
                pinchBase = nil
                if dragStart == nil { model.map.settleOnGround() }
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

    /// Right mouse button or ⌥: sideways turns, up and down tilts.
    private func turn(_ moved: CGSize) {
        let map = model.map
        map.stopCinematic()
        let start = turnStart ?? (map.mode == .globe ? map.globe.heading : map.camera.heading, map.camera.pitch)
        if turnStart == nil { turnStart = start }
        model.turnMap(heading: start.heading + Float(moved.width) * 0.3, pitch: start.pitch + Float(moved.height) * 0.3)
    }

    private func endTurn() {
        guard turnStart != nil else { return }
        turnStart = nil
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
        /// Found by search, tapped or shown on the map: always labelled, but drawn like the others.
        let pinned = map.pinnedPeakID
        var candidates: [LabelLayout.Candidate] = []
        var byID: [String: (MapLabelMemory.Entry, PeakMark?)] = [:]
        var visibilityChecks = 0
        let density = model.settings.labelDensity
        // Few: the highest peaks in view, so look at the highest first.
        let ordered = density == .few
            ? entries.sorted { ($0.peak.elevation ?? 0) > ($1.peak.elevation ?? 0) } : entries
        for e in ordered {
            let mark = marks[e.peak.id]
            let isPinned = e.peak.id == pinned
            guard model.settings.mapPeakFilter.shows(mark: mark, pinned: isPinned) else { continue }
            guard let s = camera.project(e.point, width: w, height: h),
                  s.x > -20, s.x < w + 20, s.y > topInset, s.y < h - bottomInset else { continue }
            // Visibility tests cost a few hundred samples each: plenty for the labels that can fit.
            if mark == nil && !isPinned {
                if visibilityChecks >= 220 { continue }
                visibilityChecks += 1
            }
            let layer = layers[e.layer]
            guard layer.grid.isVisible(e.point, from: eye, frame: layer.frame) else { continue }
            let dot = camera.project(e.ground, width: w, height: h) ?? s
            // Peaks from the peak book come first (after a search result), so they keep their names.
            let priority = e.peak.importance + (mark == nil ? 0 : 2) + (isPinned ? 100 : 0)
            candidates.append(.init(id: e.peak.id, x: Double(dot.x), y: Double(dot.y),
                                    width: e.width + (mark == nil ? 0 : PeakLabelText.markWidth),
                                    priority: priority))
            byID[e.peak.id] = (e, mark)
            // Few: highest first, so a handful more than will be shown is enough.
            if density == .few && candidates.count >= density.maxLabels * 3 { break }
        }
        if density == .few {
            candidates = LabelLayout.highest(candidates, count: density.maxLabels,
                                             pinned: pinned.map { [$0] } ?? []) { id in
                byID[id]?.0.peak.elevation
            }
        }
        let maxLabels = switch density { case .few: candidates.count; case .normal: 16; case .many: 36 }
        let placed = labelRows.place(candidates, rows: 3, gap: 12, minY: Double(topInset), maxX: Double(size.width) - 4,
                                     maxLabels: maxLabels)
        return placed.compactMap { p in
            guard let found = byID[p.id] else { return nil }
            let e = found.0
            return MapLabel(peak: e.peak, name: e.name, detail: e.detail, summit: CGPoint(x: p.summitX, y: p.summitY),
                            frame: CGRect(x: p.x, y: p.y + 2, width: p.width, height: p.height - 4),
                            mark: found.1)
        }
    }

    /// Leader lines and summit dots: drawn first, so peak book markers and labels lie on top of them.
    private func drawLeaders(_ context: inout GraphicsContext, labels: [MapLabel]) {
        for label in labels {
            var leader = Path()
            leader.move(to: label.summit)
            leader.addLine(to: CGPoint(x: label.summit.x, y: label.frame.capsuleBottom(at: label.summit.x)))
            context.stroke(leader, with: .color(.white.opacity(0.9)), lineWidth: 1)
            context.fill(Path(ellipseIn: CGRect(x: label.summit.x - 3, y: label.summit.y - 3, width: 6, height: 6)),
                         with: .color(.white))
        }
    }

    /// Peak book peaks start their label with a tick (climbed) or heart (wishlist).
    private func drawLabels(_ context: inout GraphicsContext, labels: [MapLabel]) {
        for label in labels {
            let background = Path(roundedRect: label.frame, cornerRadius: label.frame.height / 2)
            context.fill(background, with: .color(.black.opacity(0.55)))
            let text = PeakLabelText.text(name: label.name, detail: label.detail, mark: label.mark, color: .white,
                                          detailOpacity: 0.75)
            context.draw(text, at: CGPoint(x: label.frame.minX + 9, y: label.frame.midY), anchor: .leading)
        }
    }

    // MARK: - Huts

    /// Huts in view (L-15), when zoomed in; the highlighted one always.
    private func layoutHuts(size: CGSize, labels: [MapLabel]) -> [HutMarker] {
        let map = model.map
        guard map.mode == .flat, model.settings.mapHuts || model.mapHuts.highlighted != nil else { return [] }
        let camera = map.camera, eye = camera.eye, layers = map.layers
        let w = Float(size.width), h = Float(size.height)
        let highlighted = model.mapHuts.highlighted?.id
        var candidates: [HutMarker.Candidate] = []
        var visibilityChecks = 0
        for e in hutMemory.entries(map: map, huts: model.mapHuts, language: model.settings.peakLanguage) {
            let isHighlighted = e.hut.id == highlighted
            guard isHighlighted || (model.settings.mapHuts && MapHuts.shows(e.hut.kind, at: camera.distance)),
                  let s = camera.project(e.point, width: w, height: h),
                  s.x > 0, s.x < w, s.y > 0, s.y < h else { continue }
            // Seen from (nearly) straight above, nothing is hidden.
            if !isHighlighted, camera.pitch < 80 {
                if visibilityChecks >= 80 { break }
                visibilityChecks += 1
                guard layers[e.layer].grid.isVisible(e.point, from: eye, frame: layers[e.layer].frame) else { continue }
            }
            candidates.append(.init(hut: e.hut, name: e.name, width: e.width, point: CGPoint(x: CGFloat(s.x), y: CGFloat(s.y)),
                                    isHighlighted: isHighlighted))
        }
        return HutMarker.place(candidates, avoiding: labels.map(\.frame), width: Double(size.width), maxCount: 40)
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
                    // On the drawn terrain, like the labels' dots (`MapLabelMemory.Entry.ground`).
                    if let y = map.groundHeight(x: p.x, z: p.z) { p.y = peak.elevation == nil ? y : min(y, p.y) }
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

    /// Your position (GPS, not the place the finder looks from): a blue dot.
    private func drawPosition(_ context: inout GraphicsContext, size: CGSize, here: GeoCoordinate?) {
        guard let here else { return }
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

/// Label data per set of layers (names, widths, summit points), built once per layer change, units or language.
@MainActor
final class MapLabelMemory {
    struct Entry {
        var peak: PeakInfo
        /// The summit at its official height: decides whether it can be seen.
        var point: SIMD3<Float>
        /// Where the dot goes: on the drawn terrain, which can be tens of metres lower on sharp summits. At the
        /// official height the dot would float beside the tracks that reach the summit.
        var ground: SIMD3<Float>
        var name: String
        var detail: String
        var width: Double
        /// Index of the layer to test visibility against.
        var layer: Int
    }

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
                let point = layer.point(of: peak)
                var ground = point
                if let y = layers.lazy.compactMap({ $0.groundHeight(x: point.x, z: point.z) }).first { ground.y = min(y, point.y) }
                entries.append(Entry(peak: peak, point: point, ground: ground, name: name, detail: detail,
                                     width: PeakLabelText.width(name: name, detail: detail),
                                     layer: index))
            }
        }
        cached = entries.sorted { $0.peak.importance > $1.peak.importance }
        key = (ids, settings.units, language)
        return cached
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

/// Mouse and trackpad on the map. (Apart from the touch gestures: one long chain is slow to type-check.)
private struct MapPointerGestures: ViewModifier {
    @Environment(AppModel.self) private var model
    let size: CGSize
    let onTurn: (CGSize) -> Void
    let onTurnEnded: () -> Void

    func body(content: Content) -> some View {
        content
            .gesture(PointerTurnGesture(onChanged: onTurn, onEnded: onTurnEnded))
            .gesture(ScrollGesture(isWheel: true, onChanged: scroll, onEnded: model.refreshMap))
            .gesture(ScrollGesture(isWheel: false, onChanged: scroll, onEnded: model.refreshMap))
    }

    private func scroll(_ action: ScrollGesture.Action, _ moved: CGSize) {
        let map = model.map
        map.stopCinematic()
        switch action {
        case .zoom:
            model.zoomMap(to: model.mapZoom / Float(ScrollGesture.magnification(moved.height)))
        case .move:
            model.moveMap(by: moved, size: size)
        case .turn:
            let heading = map.mode == .globe ? map.globe.heading : map.camera.heading
            model.turnMap(heading: heading + Float(moved.width) * 0.3, pitch: map.camera.pitch + Float(moved.height) * 0.3)
        }
    }
}
