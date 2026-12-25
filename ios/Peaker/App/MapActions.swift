import PeakerKit
import SwiftUI

/// Moving the map, for its gestures, its buttons and the keyboard (`PeakerCommands`).
extension AppModel {
    /// Distance from the ground: the flat map's camera distance, or the globe's altitude.
    var mapZoom: Float { map.mode == .globe ? map.globe.altitude : map.camera.distance }

    /// Zoom to a distance. Past the flat map's farthest it turns into the globe, and back below
    /// `MapModel.globeExitAltitude`; true when it did, at a distance of its own.
    @discardableResult
    func zoomMap(to wanted: Float) -> Bool {
        if map.mode == .flat {
            if wanted > MapCamera.distanceRange.upperBound {
                map.enterGlobe(settings: settings, packs: packs.snapshot(), packVersion: packs.version)
                return true
            }
            var camera = map.camera
            camera.distance = wanted
            map.camera = camera.clamped()
            map.cameraDidChange()
            refreshMapWhileMoving()
        } else {
            if wanted < MapModel.globeExitAltitude {
                map.leaveGlobe(settings: settings, packs: packs.snapshot(), packVersion: packs.version)
                return true
            }
            var globe = map.globe
            globe.altitude = wanted
            map.globe = globe.clamped()
        }
        return false
    }

    /// Move the map by some points on screen.
    func moveMap(by moved: CGSize, size: CGSize) {
        let dx = Float(moved.width), dy = Float(moved.height)
        if map.mode == .globe {
            map.globe = map.globe.panned(dx: dx, dy: dy, height: Float(size.height)).clamped()
        } else {
            map.camera = map.camera.panned(dx: dx, dy: dy, width: Float(size.width), height: Float(size.height)).clamped()
            refreshMapWhileMoving()
        }
    }

    /// Turn the map, and tilt it (the flat map only).
    func turnMap(heading: Float, pitch: Float) {
        if map.mode == .globe {
            var globe = map.globe
            globe.heading = heading
            map.globe = globe.clamped()
        } else {
            var camera = map.camera
            camera.heading = heading
            camera.pitch = pitch
            map.camera = camera.clamped()
            refreshMapWhileMoving()
        }
    }

    /// Build what the map shows now.
    func refreshMap() {
        if map.mode == .globe {
            map.buildGlobe(style: settings.mapStyle, packs: packs.snapshot(), packVersion: packs.version)
        } else {
            map.update(settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        }
    }

    /// During a gesture: start building where the view is going before the finger lifts (throttled in the model).
    func refreshMapWhileMoving() {
        map.updateWhileMoving(settings: settings, packs: packs.snapshot(), packVersion: packs.version)
    }

    /// Straight from above, or at an angle (the flat map only).
    func tiltMap(flat: Bool) {
        guard map.mode == .flat else { return }
        var camera = map.camera
        camera.pitch = flat ? 90 : 55
        withAnimation(.smooth) { map.camera = camera.clamped() }
    }

    func turnMapNorth() {
        if map.mode == .globe {
            map.globe.heading = 0
        } else {
            map.camera.heading = 0
        }
    }

    /// The map around where you really are, never the place the finder looks from. Without a position it says why;
    /// while it is still being found, the map goes there once it is, unless you move the map or leave it.
    func showMyPosition() {
        positionTask?.cancel()
        if !location.isDenied, let here = ownPosition {
            positionNotice = nil
            goToPosition(here)
        } else {
            positionTask = Task { await findMyPosition() }
        }
    }

    /// From far away also closer: centred on you already (the start view), the button would seem to do nothing.
    private func goToPosition(_ here: GeoCoordinate) {
        showOnMap(coordinate: here, peakID: nil, distance: positionDistance)
    }

    private var positionDistance: Float? { map.camera.distance > 40 ? 20 : nil }

    private func findMyPosition() async {
        guard !location.isDenied else { return await showPositionNotice(.denied) }
        location.requestAndStart()  // asks for access if you haven't been asked yet
        positionNotice = .locating
        let moves = map.userMoves
        // 20 s by the clock (a busy main thread stretches the steps), not counting the time the question about access
        // is open.
        let clock = ContinuousClock()
        var deadline = clock.now + .seconds(20)
        while clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard screen == .map, map.userMoves == moves else {
                positionNotice = nil
                return
            }
            if location.isDenied { return await showPositionNotice(.denied) }
            if let here = ownPosition {
                positionNotice = nil
                // Only the map moves: a sheet opened meanwhile stays.
                map.stopCinematic()
                return map.focus(on: here, distance: positionDistance, settings: settings, packs: packs.snapshot(),
                                 packVersion: packs.version)
            }
            if location.authorization == .notDetermined { deadline = clock.now + .seconds(20) }
        }
        await showPositionNotice(.notFound)
    }

    /// Show why there is no position, long enough to read it.
    private func showPositionNotice(_ notice: PositionNotice) async {
        positionNotice = notice
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        positionNotice = nil
    }

    /// One step closer (or, below 1, farther away) in the map or the finder, whichever shows.
    func zoom(by magnification: Double) {
        if screen == .finder {
            hasZoomed = true
            setFieldOfView(fieldOfView / magnification)
        } else {
            map.stopCinematic()
            zoomMap(to: mapZoom / Float(magnification))
            map.settleOnGround()
            refreshMap()
        }
    }
}
