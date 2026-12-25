import PeakerKit
import SwiftUI
import UIKit

/// Draws the ridge lines and peak labels for the current camera pose, and handles touch navigation.
struct PanoramaView: View {
    @Environment(AppModel.self) private var model
    @State private var dragStart: (yaw: Double, pitch: Double, heading: Double, pitchOffset: Double, byHand: Bool)?
    @State private var zoomStart: Double?
    /// Over the camera: where the drag began that turned out to be part of a pinch.
    @State private var pinchedDrag: CGPoint?
    /// How far a trackpad has scrolled since its fingers went down.
    @State private var scrolled = CGSize.zero
    /// Per-result label data and the label rows of the last frame (not observed: no redraws).
    @State private var labelMemory = LabelMemory()
    @State private var labelRows = LabelRows()
    @State private var slantedMemory = SlantedLabelMemory()
    @State private var hutMemory = FinderHutMemory()
    @State private var snapshotter = FinderSnapshotter()
    @Environment(\.displayScale) private var displayScale

    /// A visible peak's label, prepared once per horizon result (or units/language change), not every frame.
    struct LabelEntry {
        var visible: VisiblePeak
        var name: String
        var detail: String
        /// Label width for `LabelLayout` (text plus padding).
        var width: Double
        /// Priority before the per-frame stickiness bonus: important and close peaks first.
        var priority: Double
        /// Climbed or on the wishlist (peak book): a symbol before the name.
        var mark: PeakMark?
    }

    @MainActor
    final class LabelMemory {
        struct EntriesKey: Equatable {
            var result: Int
            var units: UnitSystem
            var language: String?
            var marks: Int
            var slanted: Bool
        }
        private var entriesKey: EntriesKey?
        private var cachedEntries: [LabelEntry] = []
        /// Peak ID → index in `cachedEntries` (to find the search target without a scan every frame).
        private(set) var entryIndex: [String: Int] = [:]

        /// Label data for the current result, most important peak first.
        func entries(for key: EntriesKey, make: () -> [LabelEntry]) -> [LabelEntry] {
            if key != entriesKey {
                cachedEntries = make().sorted { $0.visible.peak.importance > $1.visible.peak.importance }
                entryIndex = Dictionary(cachedEntries.enumerated().map { ($1.visible.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
                entriesKey = key
            }
            return cachedEntries
        }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let pose = model.cameraPose(size: size)
            let aimed = model.aimPeak()
            let labels = layoutLabels(pose: pose, size: size, aimed: aimed)
            let huts = layoutHuts(pose: pose, size: size, labels: labels)
            let terrainCamera = sceneCamera(pose: pose, size: size)
            // Read here, not only in the Canvas (whose drawing isn't observed): a new sun day, time zone or tick of
            // the sun's clock redraws.
            let store = model.horizonStore
            let sun = SunState(day: store.sunDay, moment: store.sunDate ?? store.sunClock, zone: store.timeZone)
            let relief = shownRelief(terrainShown: terrainCamera != nil)
            ZStack {
                // "3D terrain": the landscape itself instead of the outlines, once built.
                if let terrainCamera {
                    FinderSceneView(camera: terrainCamera, entities: model.finderScene.entities,
                                    savesPower: model.power.savesPower, snapshotter: snapshotter)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if let relief {
                    ReliefView(relief: relief, pose: pose).transition(.opacity)
                }
                Canvas(rendersAsynchronously: false) { context, size in
                    drawOverlay(&context, size: size, pose: pose, labels: labels, huts: huts, sun: sun,
                                terrainShown: terrainCamera != nil, fillsTerrain: !cameraVisible && relief == nil, reliefShown: relief != nil)
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(size: size))
                .simultaneousGesture(zoomGesture)
                .gesture(scrollGesture(isWheel: true, size: size))
                .gesture(scrollGesture(isWheel: false, size: size))
                .onTapGesture(coordinateSpace: .local) { point in
                    if let hit = labels.first(where: { $0.contains(point) }) {
                        model.selectedPeak = hit.peak
                    } else if let hit = huts.first(where: { $0.contains(point) }) {
                        model.selectedHut = hit.hut
                    }
                }
                if model.showsLoupe {
                    loupe(pose: pose, size: size, aimed: aimed, relief: relief, terrainShown: terrainCamera != nil)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.3), value: terrainCamera == nil)
            .animation(.easeOut(duration: 0.3), value: relief == nil)
            .animation(.smooth(duration: 0.25), value: model.showsLoupe)
            .onChange(of: model.pictureRequest) { Task { await savePicture(size: size) } }
        }
        // Build the 3D terrain for each new result (new place, view distance or downloads) and when the style or
        // the camera changes.
        .onAppear {
            model.mapTracks.update(from: model.peakBook)
            model.updateFinderScene()
        }
        .onChange(of: model.horizonStore.resultID) { model.updateFinderScene() }
        .onChange(of: model.settings.finderStyle) { model.updateFinderScene() }
        .onChange(of: model.showsCamera) { model.updateFinderScene() }
        .onChange(of: model.settings.mapContours) { model.updateFinderScene() }
        .onChange(of: model.settings.mapRivers) { model.updateFinderScene() }
        .modifier(FinderTracks())
        // The sun path and disc follow the 3D terrain's light (its chosen day and time); now otherwise.
        .onChange(of: model.finderScene.lightDate, initial: true) { model.updateSunDate() }
        .onChange(of: model.settings.finderStyle) { model.updateSunDate() }
        .onChange(of: model.showsCamera) { model.updateSunDate() }
        // The sun moves on (and its path turns over at midnight) while the view rests.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                model.horizonStore.tickSun()
            }
        }
    }

    /// Everything drawn over the landscape: the sun, the outlines (unless the 3D terrain shows the landscape; filled
    /// in when nothing else shows it), the labels and the search target.
    private func drawOverlay(_ context: inout GraphicsContext, size: CGSize, pose: CameraPose, labels: [PlacedLabel],
                             huts: [HutMarker], sun: SunState, terrainShown: Bool, fillsTerrain: Bool,
                             reliefShown: Bool) {
        if let horizon = model.horizonStore.horizon {
            if let day = sun.day {
                if reliefShown, let terrain = terrainPath(horizon: horizon, pose: pose, size: size) {
                    // The shaded landscape lies below this drawing: it can't cover the sun as the plain fill does.
                    context.drawLayer { layer in
                        layer.clip(to: terrain, options: .inverse)
                        drawSun(&layer, day: day, at: sun, horizon: horizon, pose: pose, size: size)
                    }
                } else {
                    drawSun(&context, day: day, at: sun, horizon: horizon, pose: pose, size: size)
                }
            }
            if !terrainShown {
                if fillsTerrain {
                    drawTerrain(&context, horizon: horizon, pose: pose, size: size)
                }
                drawRidges(&context, horizon: horizon, pose: pose, size: size)
            }
        }
        for hut in huts { hut.draw(&context) }
        drawLabels(&context, labels: labels)
        if let target = model.searchTarget {
            drawSearchTarget(&context, target: target, pose: pose, size: size)
        }
    }

    /// The shaded landscape, when the outlines are drawn without the camera and it is ready.
    private func shownRelief(terrainShown: Bool) -> FinderRelief? {
        guard model.settings.finderShading, !terrainShown, !cameraVisible else { return nil }
        return model.horizonStore.relief
    }

    // MARK: - Loupe

    /// What the top bar takes (shorter in landscape): no labels there, summits under it couldn't get one anyway.
    private static func topInset(_ size: CGSize) -> Double { size.width > size.height ? 100 : 150 }

    /// The camera's image and the 3D terrain can't be enlarged here; the drawn landscape can.
    private func loupeFrame(size: CGSize, terrainShown: Bool) -> FinderLoupe {
        FinderLoupe(size: size, topInset: Self.topInset(size), magnifies: !cameraVisible && !terrainShown)
    }

    private func loupe(pose: CameraPose, size: CGSize, aimed: VisiblePeak?, relief: FinderRelief?,
                       terrainShown: Bool) -> some View {
        let loupe = loupeFrame(size: size, terrainShown: terrainShown)
        let near = loupe.pose(pose)
        let store = model.horizonStore
        let reading = FinderLoupe.reading(pose: pose, aimed: aimed, horizon: store.horizon, ground: store.observerGround)
        return ZStack {
            if loupe.magnifies {
                SkyBackground()
                if let relief { ReliefView(relief: relief, pose: near) }
            }
            Canvas { context, size in
                if loupe.magnifies, let horizon = store.horizon {
                    if relief == nil { drawTerrain(&context, horizon: horizon, pose: near, size: size) }
                    drawRidges(&context, horizon: horizon, pose: near, size: size)
                }
                loupe.draw(&context, pose: near, peaks: store.visiblePeaks, aimed: aimed, reading: reading,
                           settings: model.settings)
            }
        }
        .frame(width: loupe.radius * 2, height: loupe.radius * 2)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white, lineWidth: 3))
        .shadow(color: .black.opacity(0.35), radius: 6)
        .position(loupe.center)
        .allowsHitTesting(false)  // drags and pinches go to the view below
        .accessibilityHidden(true)  // the card below names the peak
    }

    // MARK: - Picture (R-6)

    /// The view as it is (the camera's photo, the 3D terrain or the drawn landscape, with the same sun, outlines and
    /// labels on top, and the place and time below), saved to Photos with the viewpoint as its place. Composed from
    /// its parts: a screenshot of the window shows neither the camera nor the 3D terrain.
    private func savePicture(size: CGSize) async {
        guard model.pictureState != .saving, size.width > 0, size.height > 0 else { return }
        model.pictureState = .saving
        let pose = model.cameraPose(size: size)
        let terrainCamera = sceneCamera(pose: pose, size: size)
        let labels = layoutLabels(pose: pose, size: size, aimed: nil)  // without the loupe
        let huts = layoutHuts(pose: pose, size: size, labels: labels)
        let store = model.horizonStore
        let sun = SunState(day: store.sunDay, moment: store.sunDate ?? store.sunClock, zone: store.timeZone)
        var photo: UIImage?
        if terrainCamera != nil {
            photo = await snapshotter.image()
        } else if cameraVisible {
            photo = await model.camera.capturePhoto(rotationAngle: model.cameraRotationAngle).flatMap { UIImage(data: $0) }
        }
        // Without the photo or the 3D terrain's picture (it failed): the drawn landscape instead.
        let terrainShown = terrainCamera != nil && photo != nil
        var shaded: UIImage?
        if photo == nil, model.settings.finderShading, let relief = store.relief {
            shaded = await relief.picture(pose: pose, size: size, scale: min(2, displayScale))
        }
        let fillsTerrain = photo == nil && shaded == nil
        let picture = ZStack {
            if let photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()  // as the preview shows it
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                SkyBackground()
                if let shaded { Image(uiImage: shaded).resizable() }
            }
            Canvas { context, size in
                drawOverlay(&context, size: size, pose: pose, labels: labels, huts: huts, sun: sun,
                            terrainShown: terrainShown, fillsTerrain: fillsTerrain, reliefShown: shaded != nil)
            }
            PictureCaption(place: pictureCaptionPlace, moment: sun.moment, zone: sun.zone)
        }
        .frame(width: size.width, height: size.height)

        let renderer = ImageRenderer(content: picture)
        renderer.scale = displayScale
        guard let jpeg = renderer.uiImage?.jpegData(compressionQuality: 0.9) else {
            return showPictureState(.failed(String(localized: "The picture couldn't be made.")))
        }
        do {
            try await PictureSaver.save(jpeg, place: store.observer)
            showPictureState(.saved)
        } catch {
            showPictureState(.failed(error.localizedDescription))
        }
    }

    /// The viewpoint's name when one from Settings is used, else its coordinates; with the ground's height.
    private var pictureCaptionPlace: String {
        let store = model.horizonStore
        var place = ""
        if let viewpoint = model.fixedViewpoint, viewpoint.id != "picked" {
            place = viewpoint.name
        } else if let c = store.observer {
            place = String(format: "%.4f° %@, %.4f° %@", abs(c.latitude), c.latitude >= 0 ? "N" : "S",
                           abs(c.longitude), c.longitude >= 0 ? "E" : "W")
        }
        if let ground = store.observerGround, !place.isEmpty {
            place += " · " + model.settings.elevation(ground)
        }
        return place
    }

    /// The confirmation or the error shows for a moment.
    private func showPictureState(_ state: AppModel.PictureState) {
        model.pictureState = state
        Task {
            try? await Task.sleep(for: .seconds(state == .saved ? 2 : 5))
            if model.pictureState == state { model.pictureState = .idle }
        }
    }

    /// The scene camera of the "3D terrain" style when it is chosen, the camera is off and the terrain is built;
    /// otherwise nil (the outlines are drawn).
    private func sceneCamera(pose: CameraPose, size: CGSize) -> SceneCamera? {
        guard model.settings.finderStyle == .terrain, !model.showsCamera,
              let viewpoint = model.horizonStore.observer, let horizon = model.horizonStore.horizon else { return nil }
        return model.finderScene.camera(pose: pose, size: size, viewpoint: viewpoint, eyeHeight: horizon.observerHeight)
    }

    /// Camera frames are actually on screen (not just requested and still starting).
    private var cameraVisible: Bool { model.showsCamera && model.camera.isRunning }

    // MARK: - Gestures

    // Gesture handlers are plain methods: big multi-statement closures inside gesture chains are slow
    // for the type checker.
    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if model.showsCamera && zoomStart != nil { pinchedDrag = value.startLocation }
                // The rest of that drag too: a finger left on the screen after the pinch.
                if model.showsCamera && pinchedDrag == value.startLocation { return }
                handleDrag(translation: value.translation, size: size)
            }
            .onEnded { _ in dragStart = nil }
    }

    /// Drag always works: it turns the view by hand. While following the device it hands control
    /// back to the finger (like Apple Maps); with the camera shown it aligns the lines with the image instead.
    private func handleDrag(translation: CGSize, size: CGSize) {
        if dragStart == nil, model.isFollowingDevice, !model.showsCamera {
            model.setFollowing(false)  // keeps the current direction
        }
        let pose = model.cameraPose(size: size)
        let halfPixelAngle: Double = atan(0.5 / pose.focalLength)
        let degreesPerPoint: Double = 2.0 * halfPixelAngle * 180.0 / Double.pi
        if dragStart == nil {
            dragStart = (model.touchYaw, model.touchPitch, model.headingOffset, model.pitchOffset, model.isAlignedByHand)
        }
        guard let start = dragStart else { return }
        let dx: Double = Double(translation.width) * degreesPerPoint
        let dy: Double = Double(translation.height) * degreesPerPoint
        if model.showsCamera {
            // Move the overlay with the finger: dragging right moves the lines right.
            model.isAlignedByHand = true
            model.headingOffset = start.heading - dx
            model.pitchOffset = start.pitchOffset + dy
        } else {
            model.touchYaw = Geo.normalizedDegrees(start.yaw - dx)
            let pitch: Double = start.pitch + dy
            model.touchPitch = Swift.max(-45.0, Swift.min(45.0, pitch))
        }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in handleZoom(magnification: Double(value.magnification)) }
            .onEnded { _ in zoomStart = nil }
    }

    /// Pinch always zooms the one shared zoom level (camera zoom follows it while the camera is shown).
    private func handleZoom(magnification: Double) {
        guard magnification > 0 else { return }
        if zoomStart == nil {
            zoomStart = model.fieldOfView
            // Over the camera, its first finger may have moved the lines already: put them back.
            if model.showsCamera, let start = dragStart {
                model.headingOffset = start.heading
                model.pitchOffset = start.pitchOffset
                model.isAlignedByHand = start.byHand
                dragStart = nil
            }
        }
        let start: Double = zoomStart ?? 65
        model.hasZoomed = true
        model.setFieldOfView(start / magnification)
    }

    /// Mouse and trackpad: the wheel (or ⌘) zooms, two fingers turn the view as a drag does.
    private func scrollGesture(isWheel: Bool, size: CGSize) -> ScrollGesture {
        ScrollGesture(isWheel: isWheel, onChanged: { action, moved in
            if action == .zoom {
                model.zoom(by: ScrollGesture.magnification(moved.height))
            } else {
                scrolled.width += moved.width
                scrolled.height += moved.height
                handleDrag(translation: scrolled, size: size)
            }
        }, onEnded: {
            scrolled = .zero
            dragStart = nil
        })
    }

    // MARK: - Drawing

    /// Fill below the skyline so the rendered view reads as mountains against the sky.
    private func drawTerrain(_ context: inout GraphicsContext, horizon: HorizonResult, pose: CameraPose, size: CGSize) {
        guard let path = terrainPath(horizon: horizon, pose: pose, size: size) else { return }
        context.fill(path, with: .linearGradient(
            Gradient(colors: [Color(red: 0.16, green: 0.20, blue: 0.28), Color(red: 0.05, green: 0.06, blue: 0.09)]),
            startPoint: CGPoint(x: 0, y: size.height * 0.35), endPoint: CGPoint(x: 0, y: size.height)))
    }

    /// Everything below the skyline; nil when none of it is in front of the camera.
    private func terrainPath(horizon: HorizonResult, pose: CameraPose, size: CGSize) -> Path? {
        var path = Path()
        var started = false
        let step: CGFloat = 3
        // Columns well beyond both screen edges: while the phone is rolled (e.g. swung quickly sideways) the
        // skyline points of the edge columns land inside the screen, and a fill ending there left a light
        // wedge of sky at the side.
        let overscan: CGFloat = Swift.max(size.width, size.height) / 2
        var x: CGFloat = -overscan
        // Far below the screen, so the fill also covers the corners while the phone is rolled.
        let bottom: CGFloat = 2 * Swift.max(size.width, size.height)
        var lastX: CGFloat = 0
        while x <= size.width + overscan {
            let az = pose.direction(x: Double(x), y: pose.centerY).azimuthAltitude.azimuth
            let alt = horizon.skylineAltitude(azimuth: az)
            if let p = pose.project(azimuth: az, altitude: alt) {
                // Use the projected point (not the column's x): with roll they differ.
                let pt = CGPoint(x: p.x, y: p.y)
                if started {
                    path.addLine(to: pt)
                } else {
                    path.move(to: CGPoint(x: pt.x, y: bottom))
                    path.addLine(to: pt)
                    started = true
                }
                lastX = pt.x
            }
            x += step
        }
        guard started else { return nil }
        path.addLine(to: CGPoint(x: lastX, y: bottom))
        path.closeSubpath()
        return path
    }

    private func drawRidges(_ context: inout GraphicsContext, horizon: HorizonResult, pose: CameraPose, size: CGSize) {
        let viewAz = pose.azimuth
        let maxOff = pose.maxVisibleAngle(width: size.width, height: size.height) + 2
        let camera = cameraVisible
        // Rays closer than about two points on screen: every other one will do (half the work each frame).
        let rayWidth: Double = pose.focalLength * horizon.settings.azimuthStep * Double.pi / 180
        let every = rayWidth < 2 ? 2 : 1
        let gapLimit = horizon.settings.azimuthStep * (Double(every) + 1.5)

        // Ridges come far-first, so near ones draw on top.
        for ridge in horizon.ridges {
            // Skip lines entirely outside the view without touching their points.
            let range = ridge.azimuthRange
            if abs(Geo.angleDifference(range.center, viewAz)) > range.halfWidth + maxOff { continue }
            var path = Path()
            var penDown = false
            var previousAz: Double?
            let points = ridge.points
            for i in stride(from: 0, to: points.count + every - 1, by: every) {
                let p = points[Swift.min(i, points.count - 1)]  // up to the very end of the line
                guard abs(Geo.angleDifference(p.azimuth, viewAz)) <= maxOff,
                      let s = pose.project(azimuth: p.azimuth, altitude: p.altitude) else {
                    penDown = false
                    previousAz = nil
                    continue
                }
                let pt = CGPoint(x: s.x, y: s.y)
                if penDown, let previousAz, abs(Geo.angleDifference(p.azimuth, previousAz)) <= gapLimit {
                    path.addLine(to: pt)
                } else {
                    path.move(to: pt)
                }
                penDown = true
                previousAz = p.azimuth
            }
            guard !path.isEmpty else { continue }
            // Aerial perspective: distant ridges are thinner and fainter.
            let t: Double = min(1, ridge.meanDistance / 120_000)
            let baseWidth: Double = ridge.isSkyline ? 2.6 : 2.0
            let width = CGFloat(baseWidth - 1.3 * t)
            let baseOpacity: Double = ridge.isSkyline ? 1.0 : 0.9
            let opacity: Double = baseOpacity - 0.55 * t
            let red: Double = 0.75 + 0.2 * t
            let green: Double = 0.82 + 0.13 * t
            let color: Color = camera ? .white : Color(red: red, green: green, blue: 0.95)
            if camera {
                let shadow = StrokeStyle(lineWidth: width + 1.5, lineCap: .round, lineJoin: .round)
                context.stroke(path, with: .color(.black.opacity(0.35 * opacity)), style: shadow)
            }
            let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            context.stroke(path, with: .color(color.opacity(opacity)), style: style)
        }
    }

    /// Search result / selected peak: blue label with white text, blue ring and edge marker.
    private static let targetColor = Color.blue
    private static let targetText = Color.white

    private func drawLabels(_ context: inout GraphicsContext, labels: [PlacedLabel]) {
        for label in labels {
            let summit = label.summit
            var leader = Path()
            leader.move(to: summit)
            leader.addLine(to: CGPoint(x: summit.x, y: label.leaderTop))
            context.stroke(leader, with: .color(label.isTarget ? Self.targetColor : .white.opacity(0.8)),
                           lineWidth: label.isTarget || label.isAimed ? 2 : 1)
            context.fill(Path(ellipseIn: CGRect(x: summit.x - 2.5, y: summit.y - 2.5, width: 5, height: 5)),
                         with: .color(.white))

            // A slanted label is drawn like a flat one, on paper turned around its start.
            var paper = context
            var frame = label.frame
            if let slanted = label.slanted {
                paper.translateBy(x: slanted.x, y: slanted.y)
                paper.rotate(by: .degrees(-45))
                let r = slanted.height / 2
                frame = CGRect(x: -r, y: -r, width: slanted.length + 2 * r, height: slanted.height)
            }
            let background = Path(roundedRect: frame, cornerRadius: frame.height / 2)
            if label.isTarget {
                paper.fill(background, with: .color(Self.targetColor))
            } else if label.isAimed {
                paper.fill(background, with: .color(.white))
            } else {
                paper.fill(background, with: .color(.black.opacity(0.38)))
                paper.stroke(background, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
            }

            let color: Color = label.isTarget ? Self.targetText : label.isAimed ? .black : .white
            let text = PeakLabelText.text(name: label.name, detail: label.detail, mark: label.mark, color: color,
                                          detailOpacity: label.isTarget ? 0.75 : 0.7)
            let start: CGFloat = label.slanted == nil ? 9 : SlantedLabelMemory.textInset
            paper.draw(text, at: CGPoint(x: frame.minX + start, y: frame.midY), anchor: .leading)
        }
    }

    /// The search target: a ring around its summit when on screen, else a marker at the screen edge pointing
    /// the way to turn.
    private func drawSearchTarget(_ context: inout GraphicsContext, target: VisiblePeak, pose: CameraPose, size: CGSize) {
        let width = Double(size.width), height = Double(size.height)
        // Clear of the top bar (compass, location) and the bottom bar (chip, buttons).
        let landscape = width > height
        if let marker = PeakSearch.edgeMarker(azimuth: target.azimuth, altitude: target.altitude, pose: pose,
                                              width: width, height: height, inset: 34,
                                              topInset: landscape ? 110 : 160, bottomInset: landscape ? 120 : 160) {
            let center = CGPoint(x: marker.x, y: marker.y)
            let radius: CGFloat = 20
            context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                width: radius * 2, height: radius * 2)),
                         with: .color(Self.targetColor))
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                  width: radius * 2, height: radius * 2)),
                           with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            // Arrow pointing towards the peak.
            var arrow = context
            arrow.translateBy(x: center.x, y: center.y)
            arrow.rotate(by: .radians(marker.angle))
            var head = Path()
            head.move(to: CGPoint(x: 9, y: 0))
            head.addLine(to: CGPoint(x: -5, y: -8))
            head.addLine(to: CGPoint(x: -1, y: 0))
            head.addLine(to: CGPoint(x: -5, y: 8))
            head.closeSubpath()
            arrow.fill(head, with: .color(Self.targetText))
            return
        }
        guard let s = pose.project(azimuth: target.azimuth, altitude: target.altitude) else { return }
        let center = CGPoint(x: s.x, y: s.y)
        for (radius, opacity) in [(CGFloat(11), 1.0), (CGFloat(17), 0.45)] {
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                  width: radius * 2, height: radius * 2)),
                           with: .color(Self.targetColor.opacity(opacity)), lineWidth: 2.5)
        }
    }

    // MARK: - Sun

    /// What the sun drawing needs: its day, the moment the sun is shown for, and the place's clock (the phone's
    /// for the GPS position).
    private struct SunState {
        var day: Sun.Day?
        var moment: Date
        var zone: TimeZone
    }

    /// Sun path (only where it's above the terrain), hour marks, the sun at `sun.moment`, and where it rises and
    /// sets behind the mountains with times (on the place's clock, 24 h or 12 h as the user prefers).
    private func drawSun(_ context: inout GraphicsContext, day: Sun.Day, at sun: SunState, horizon: HorizonResult,
                         pose: CameraPose, size: CGSize) {
        let sunColor = Color(red: 1.0, green: 0.78, blue: 0.25)
        var path = Path()
        var penDown = false
        var calendar = Calendar.current
        calendar.timeZone = sun.zone
        let hourStyle = Date.FormatStyle(timeZone: sun.zone).hour()
        let timeStyle = Date.FormatStyle(timeZone: sun.zone).hour().minute()
        for sample in day.samples {
            let p = sample.position
            let aboveTerrain: Bool = p.altitude + Sun.semiDiameter > horizon.skylineAltitude(azimuth: p.azimuth)
            guard aboveTerrain, let s = pose.project(azimuth: p.azimuth, altitude: p.altitude) else {
                penDown = false
                continue
            }
            let pt = CGPoint(x: s.x, y: s.y)
            if penDown { path.addLine(to: pt) } else { path.move(to: pt) }
            penDown = true
            // Hour marks
            let minute = calendar.component(.minute, from: sample.date)
            if minute == 0 {
                context.fill(Path(ellipseIn: CGRect(x: pt.x - 2.5, y: pt.y - 2.5, width: 5, height: 5)),
                             with: .color(sunColor.opacity(0.9)))
                let hour = Text(sample.date.formatted(hourStyle))
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(sunColor)
                context.draw(hour, at: CGPoint(x: pt.x, y: pt.y - 10))
            }
        }
        // Solid: a dash pattern starts wherever the visible part of the path starts, so the dashes seemed to
        // crawl along the line whenever the view moved.
        context.stroke(path, with: .color(sunColor.opacity(0.55)),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

        // The sun now (or at the chosen time of the 3D terrain's light): a glowing disc, faded when it is behind
        // the mountains or below the horizon.
        let now = Sun.position(at: sun.moment, coordinate: horizon.observer)
        if let s = pose.project(azimuth: now.azimuth, altitude: now.altitude) {
            let visible: Bool = now.altitude + Sun.semiDiameter > horizon.skylineAltitude(azimuth: now.azimuth)
            let discRadius = CGFloat(Swift.max(9, pose.focalLength * tan(Sun.semiDiameter * Double.pi / 180)))
            let center = CGPoint(x: s.x, y: s.y)
            let glow = Path(ellipseIn: CGRect(x: center.x - discRadius * 3, y: center.y - discRadius * 3,
                                              width: discRadius * 6, height: discRadius * 6))
            context.fill(glow, with: .radialGradient(Gradient(colors: [sunColor.opacity(visible ? 0.55 : 0.15), .clear]),
                                                     center: center, startRadius: discRadius * 0.5,
                                                     endRadius: discRadius * 3))
            let disc = Path(ellipseIn: CGRect(x: center.x - discRadius, y: center.y - discRadius,
                                              width: discRadius * 2, height: discRadius * 2))
            if visible {
                context.fill(disc, with: .color(Color(red: 1.0, green: 0.92, blue: 0.6)))
            } else {
                context.stroke(disc, with: .color(sunColor.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            }
        }

        // Where the sun really rises / sets over the terrain, with the time.
        for event in day.terrainEvents {
            guard let s = pose.project(azimuth: event.position.azimuth, altitude: event.position.altitude) else {
                continue
            }
            let pt = CGPoint(x: s.x, y: s.y)
            context.fill(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)), with: .color(sunColor))
            let icon = event.kind == .rise ? "sunrise.fill" : "sunset.fill"
            let label = Text("\(Image(systemName: icon)) \(event.date.formatted(timeStyle))")
                .font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
            let resolved = context.resolve(label)
            let textSize = resolved.measure(in: CGSize(width: 200, height: 40))
            let box = CGRect(x: pt.x - textSize.width / 2 - 7, y: pt.y - textSize.height - 16,
                             width: textSize.width + 14, height: textSize.height + 6)
            context.fill(Path(roundedRect: box, cornerRadius: box.height / 2), with: .color(sunColor))
            context.draw(resolved, at: CGPoint(x: box.midX, y: box.midY))
        }
    }

    // MARK: - Labels

    struct PlacedLabel {
        var peak: VisiblePeak
        var name: String
        var detail: String
        var summit: CGPoint
        var frame: CGRect
        var isTarget = false
        /// The loupe points at it.
        var isAimed = false
        var mark: PeakMark?
        /// Where it is when turned 45° (`frame` is unused then).
        var slanted: SlantedLabels.Placed?

        /// Where the leader line meets it.
        var leaderTop: CGFloat {
            if let slanted { return slanted.leaderTop }
            return frame.capsuleBottom(at: summit.x)
        }

        func contains(_ point: CGPoint) -> Bool {
            if let slanted { return slanted.contains(x: point.x, y: point.y, margin: 4) }
            return frame.insetBy(dx: -8, dy: -8).contains(point)
        }

        /// Upright boxes over the label, for the huts to keep clear of.
        var boxes: [CGRect] {
            slanted?.boxes.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) } ?? [frame]
        }
    }

    private func layoutLabels(pose: CameraPose, size: CGSize, aimed: VisiblePeak?) -> [PlacedLabel] {
        let density = model.settings.labelDensity
        let isSlanted = model.settings.slantedLabels
        // Zoom relative to the default framing (camera's native angle). Zoomed in, peaks spread out,
        // so show more and smaller peaks; zoomed out, only the most important ones.
        let longSide: Double = Double(Swift.max(size.width, size.height))
        let fieldOfView: Double = 2 * atan(longSide / 2 / pose.focalLength) * 180 / Double.pi
        let zoom: Double = Swift.max(0.4, Swift.min(4.0, model.camera.fieldOfView / fieldOfView))
        // Few: always just the highest few in view, however far zoomed in.
        // Slanted ones take less room: more of them.
        let most: Double = Double(density.maxLabels) * (isSlanted ? 1.5 : 1)
        let maxLabels: Int = density == .few ? density.maxLabels : Int((most * Swift.min(2.5, zoom)).rounded())
        let minImportance: Double = density.minImportance / zoom * (isSlanted ? 0.7 : 1)
        let topInset = Self.topInset(size)
        let entries = labelEntries()
        var candidates: [LabelLayout.Candidate] = []
        var entryIndex: [String: Int] = [:]
        let viewAz = pose.azimuth
        let maxOff = pose.maxVisibleAngle(width: size.width, height: size.height)
        let screenWidth = Double(size.width), screenHeight = Double(size.height)
        // The search target and the loupe's peak always get a label, placed first, whatever their importance.
        let targetID = model.searchTarget?.id
        let pinned = [targetID, aimed?.id].compactMap { $0 }
        for (rank, id) in pinned.enumerated() where entryIndex[id] == nil {
            guard let i = labelMemory.entryIndex[id] else { continue }
            let e = entries[i]
            if let s = pose.project(azimuth: e.visible.azimuth, altitude: e.visible.altitude),
               s.x > -20, s.x < screenWidth + 20, s.y > topInset, s.y < screenHeight {
                entryIndex[id] = i
                candidates.append(.init(id: id, x: s.x, y: s.y, width: e.width, priority: 1_000 - Double(rank)))
            }
        }
        // The peak filter (the map's setting): "Peak book only" labels climbed and wishlist peaks however small;
        // "No peaks" only the search target above.
        let filter = model.settings.mapPeakFilter
        for (i, e) in entries.enumerated() {
            let v = e.visible
            guard filter.shows(mark: e.mark, pinned: false) else { continue }
            if filter == .all && v.peak.importance < minImportance {
                break  // sorted by importance: the rest are smaller
            }
            guard !pinned.contains(v.id), abs(Geo.angleDifference(v.azimuth, viewAz)) <= maxOff,
                  let s = pose.project(azimuth: v.azimuth, altitude: v.altitude),
                  s.x > -20, s.x < screenWidth + 20, s.y > topInset, s.y < screenHeight else { continue }
            entryIndex[v.id] = i
            candidates.append(.init(id: v.id, x: s.x, y: s.y, width: e.width, priority: e.priority))
        }
        if density == .few {
            candidates = LabelLayout.highest(candidates, count: maxLabels, pinned: Set(pinned)) { id in
                entryIndex[id].flatMap { entries[$0].visible.peak.elevation }
            }
        }
        if isSlanted {
            let baseline = slantedBaseline(size: size, topInset: topInset)
            let slanted = slantedMemory.place(candidates, baseline: baseline, minY: topInset,
                                              maxX: Double(size.width) - 8, maxLabels: maxLabels + pinned.count)
            return slanted.compactMap { p in
                guard let i = entryIndex[p.id] else { return nil }
                let e = entries[i]
                return PlacedLabel(peak: e.visible, name: e.name, detail: e.detail,
                                   summit: CGPoint(x: p.summitX, y: p.summitY), frame: .zero, isTarget: p.id == targetID,
                                   isAimed: p.id == aimed?.id, mark: e.mark, slanted: p)
            }
        }
        let placed = labelRows.place(candidates, rows: 5, gap: 18, minY: topInset, maxX: Double(size.width) - 4,
                                     maxLabels: maxLabels)
        return placed.compactMap { p in
            guard let i = entryIndex[p.id] else { return nil }
            let e = entries[i]
            return PlacedLabel(peak: e.visible, name: e.name, detail: e.detail, summit: CGPoint(x: p.summitX, y: p.summitY),
                               frame: CGRect(x: p.x, y: p.y + 2, width: p.width, height: p.height - 4),
                               isTarget: p.id == targetID, isAimed: p.id == aimed?.id, mark: e.mark)
        }
    }

    /// The line the slanted names start on: fixed on screen, so they stay put while the view tilts, with room for
    /// most names below the top bar; above the loupe.
    private func slantedBaseline(size: CGSize, topInset: Double) -> Double {
        let height = Double(size.height)
        let line = Swift.min(Swift.max(topInset + 130, height * 0.36), height * 0.5)
        guard model.showsLoupe else { return line }
        let top = Double(loupeFrame(size: size, terrainShown: false).top)
        return Swift.max(topInset, Swift.min(line, top - 24))
    }

    /// Huts in line of sight (L-15), if switched on: more of them zoomed in, where they spread out.
    private func layoutHuts(pose: CameraPose, size: CGSize, labels: [PlacedLabel]) -> [HutMarker] {
        guard model.settings.finderHuts else { return [] }
        let topInset = Self.topInset(size)
        let maxOff = pose.maxVisibleAngle(width: size.width, height: size.height)
        var candidates: [HutMarker.Candidate] = []
        for e in hutMemory.entries(store: model.horizonStore, language: model.settings.peakLanguage) {
            let v = e.visible
            guard abs(Geo.angleDifference(v.azimuth, pose.azimuth)) <= maxOff,
                  let s = pose.project(azimuth: v.azimuth, altitude: v.altitude),
                  s.x > 0, s.x < Double(size.width), s.y > topInset, s.y < Double(size.height) else { continue }
            candidates.append(.init(hut: v.hut, name: e.name, width: e.width, point: CGPoint(x: s.x, y: s.y)))
        }
        return HutMarker.place(candidates, avoiding: labels.flatMap(\.boxes), width: Double(size.width), maxCount: 20)
    }

    /// Names, detail texts, measured widths and priorities of the visible peaks: built once per result.
    private func labelEntries() -> [LabelEntry] {
        let settings = model.settings
        let store = model.horizonStore
        let book = model.peakBook
        let key = LabelMemory.EntriesKey(result: store.resultID, units: settings.units, language: settings.peakLanguage,
                                         marks: book.marksVersion, slanted: settings.slantedLabels)
        return labelMemory.entries(for: key) {
            let marks = book.marks
            return store.visiblePeaks.map { v in
                let name = v.peak.displayName(language: key.language)
                var detailParts: [String] = []
                if let elevation = v.peak.elevation { detailParts.append(settings.elevation(elevation)) }
                // Slanted names are as short as can be; the distance is in the loupe and on the peak's page.
                if !key.slanted || detailParts.isEmpty { detailParts.append(settings.distance(v.distance)) }
                let detail = detailParts.joined(separator: " · ")
                let mark = marks[v.id]
                let flat = PeakLabelText.width(name: name, detail: detail, mark: mark)
                let width = key.slanted ? SlantedLabelMemory.length(labelWidth: flat) : flat
                let closeness = 1 - min(1, v.distance / 100_000)
                return LabelEntry(visible: v, name: name, detail: detail, width: width,
                                  priority: v.peak.importance + 0.15 * closeness, mark: mark)
            }
        }
    }
}

/// The place and time along the bottom of a saved picture, with the app's name.
private struct PictureCaption: View {
    let place: String
    let moment: Date
    let zone: TimeZone

    var body: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    if !place.isEmpty { Text(place).font(.subheadline.weight(.semibold)) }
                    Text(moment, format: Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
                        .font(.caption)
                        .opacity(0.85)
                }
                Spacer()
                Text(verbatim: "Peaker").font(.caption.weight(.bold)).opacity(0.85)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 3)
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 16)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom))
        }
    }
}

/// The peak book's tracks on the finder's 3D terrain. (Apart from `PanoramaView`'s body, whose long modifier chain is
/// slow to type-check.)
private struct FinderTracks: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onChange(of: model.settings.mapTracks) { model.updateFinderScene() }
            .onChange(of: model.mapTracks.version) { model.updateFinderScene() }
            .onChange(of: model.peakBook.entries) { model.mapTracks.update(from: model.peakBook) }
    }
}
