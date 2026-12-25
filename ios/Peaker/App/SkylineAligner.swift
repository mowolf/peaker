import Foundation
import Observation
import PeakerKit

/// Corrects the compass while the camera is shown: looks for the computed skyline in the camera image every now and
/// then (`SkylineMatcher`) and moves the lines onto it. Only a match found twice in a row counts, and only with the
/// phone held still; a correction made by hand is left alone (`AppModel.canAlignToSkyline`).
@MainActor
@Observable
final class SkylineAligner {
    /// The lines were lined up with the camera image.
    private(set) var isMatched = false

    func reset() { isMatched = false }

    /// Runs until cancelled (the camera goes off, or the user drags the lines).
    func run(_ model: AppModel) async {
        guard model.canAlignToSkyline else { return }
        /// The total correction the last match asked for.
        var last: (yaw: Double, pitch: Double)?
        while !Task.isCancelled {
            // Found: look again now and then, as the compass keeps drifting.
            try? await Task.sleep(for: .seconds(isMatched && last == nil ? 5 : 0.7))
            guard !Task.isCancelled else { return }
            guard let found = await match(model) else {
                last = nil
                continue
            }
            guard !Task.isCancelled else { return }
            // Zoomed in, a smaller difference shows.
            let scale = SkylineMatcher.scale(fieldOfView: model.fieldOfView)
            guard let previous = last, abs(previous.yaw - found.yaw) < 0.7 * scale,
                  abs(previous.pitch - found.pitch) < 0.5 * scale else {
                last = found
                continue
            }
            last = nil
            await move(model, yaw: (previous.yaw + found.yaw) / 2, pitch: (previous.pitch + found.pitch) / 2)
        }
    }

    /// The correction that puts the skyline onto the current camera image.
    private func match(_ model: AppModel) async -> (yaw: Double, pitch: Double)? {
        guard let horizon = model.horizonStore.horizon else { return nil }
        let probe = CGSize(width: 9, height: 16)
        let before = model.cameraPose(size: probe)
        let zoom = model.fieldOfView
        guard let image = await model.camera.grayFrame(rotationAngle: model.cameraRotationAngle) else { return nil }
        // Turning meanwhile, the image and the sensors belong to different directions.
        let pose = model.cameraPose(size: CGSize(width: image.width, height: image.height))
        let turned = acos(min(1, before.forward.dot(pose.forward))) * 180 / .pi
        guard turned < 0.25 * SkylineMatcher.scale(fieldOfView: zoom), zoom == model.fieldOfView else { return nil }
        let heading = model.headingOffset, pitch = model.pitchOffset
        let found = await Task.detached(priority: .utility) {
            SkylineMatcher.match(image, pose: pose, horizon: horizon)
        }.value
        guard let found else { return nil }
        // The search starts from the last correction: a wrong one must not add up with the next.
        let total = (yaw: heading + found.yaw, pitch: pitch + found.pitch)
        guard abs(total.yaw) <= SkylineMatcher.maxYaw, abs(total.pitch) <= SkylineMatcher.maxPitch else { return nil }
        return total
    }

    /// Glide there instead of jumping.
    private func move(_ model: AppModel, yaw: Double, pitch: Double) async {
        isMatched = true
        let scale = SkylineMatcher.scale(fieldOfView: model.fieldOfView)
        let from = (yaw: model.headingOffset, pitch: model.pitchOffset)
        guard abs(from.yaw - yaw) > 0.1 * scale || abs(from.pitch - pitch) > 0.1 * scale else { return }
        let steps = 15
        for i in 1...steps {
            guard !Task.isCancelled else { return }
            let t = Double(i) / Double(steps), ease = t * t * (3 - 2 * t)
            model.headingOffset = from.yaw + (yaw - from.yaw) * ease
            model.pitchOffset = from.pitch + (pitch - from.pitch) * ease
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
