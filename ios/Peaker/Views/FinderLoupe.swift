import PeakerKit
import SwiftUI

/// The finder's loupe: a round window in the middle of the view with a crosshair, all summits marked, and what it
/// points at. Over the drawn outlines it magnifies; over the camera and the 3D terrain it only marks and measures.
struct FinderLoupe {
    static let magnification = 2.5
    let center: CGPoint
    let radius: CGFloat
    let magnifies: Bool

    /// - Parameter topInset: what the top bar takes; the names need some room below it.
    init(size: CGSize, topInset: Double, magnifies: Bool) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        let room: CGFloat = size.height / 2 - CGFloat(topInset) - 40
        let wanted: CGFloat = min(size.width, size.height) * 0.34
        radius = max(80, min(200, wanted, room))
        self.magnifies = magnifies
    }

    var top: CGFloat { center.y - radius }

    /// The camera for what the window shows, in its own coordinates.
    func pose(_ pose: CameraPose) -> CameraPose {
        var p = pose
        p.focalLength *= magnifies ? Self.magnification : 1
        p.centerX = radius
        p.centerY = radius
        return p
    }

    /// What it points at: a peak, else the terrain in the middle; `distance` and `climb` (from the ground at the
    /// viewpoint) are nil in the sky.
    struct Reading {
        var azimuth: Double
        var altitude: Double
        var distance: Double?
        var climb: Double?
    }

    static func reading(pose: CameraPose, aimed: VisiblePeak?, horizon: HorizonResult?, ground: Double?) -> Reading {
        if let aimed {
            var climb: Double?
            if let elevation = aimed.peak.elevation, let ground { climb = elevation - ground }
            return Reading(azimuth: aimed.azimuth, altitude: aimed.altitude, distance: aimed.distance, climb: climb)
        }
        let azimuth = pose.azimuth, altitude = pose.pitch
        let spot = horizon?.terrain(azimuth: azimuth, altitude: altitude)
        var climb: Double?
        if let spot, let ground { climb = spot.height - ground }
        return Reading(azimuth: azimuth, altitude: altitude, distance: spot?.distance, climb: climb)
    }

    private static let peakColor = Color(red: 0.95, green: 0.24, blue: 0.50)
    private static let crossColor = Color(red: 0.35, green: 0.78, blue: 1.0)

    /// The summits, the crosshair (on the peak it has caught) and the reading, in the window's own coordinates.
    @MainActor
    func draw(_ context: inout GraphicsContext, pose: CameraPose, peaks: [VisiblePeak], aimed: VisiblePeak?,
              reading: Reading, settings: AppSettings) {
        let width = Double(radius) * 2
        let reach = pose.maxVisibleAngle(width: width, height: width)
        for peak in peaks where abs(Geo.angleDifference(peak.azimuth, pose.azimuth)) <= reach {
            guard let s = pose.project(azimuth: peak.azimuth, altitude: peak.altitude),
                  s.x >= 0, s.x <= width, s.y >= 0, s.y <= width else { continue }
            let r: CGFloat = peak.id == aimed?.id ? 5 : 3
            context.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)),
                         with: .color(Self.peakColor))
        }

        var cross = CGPoint(x: radius, y: radius)
        if let aimed, let s = pose.project(azimuth: aimed.azimuth, altitude: aimed.altitude) {
            cross = CGPoint(x: s.x, y: s.y)
        }
        let ring: CGFloat = 16
        var lines = Path(ellipseIn: CGRect(x: cross.x - ring, y: cross.y - ring, width: ring * 2, height: ring * 2))
        for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
            lines.move(to: CGPoint(x: cross.x + dx * 10, y: cross.y + dy * 10))
            lines.addLine(to: CGPoint(x: cross.x + dx * 30, y: cross.y + dy * 30))
        }
        context.stroke(lines, with: .color(.black.opacity(0.35)), lineWidth: 4)
        context.stroke(lines, with: .color(Self.crossColor), lineWidth: 2)

        let across = Text("\(Image(systemName: "arrow.left.and.right")) \(Self.degrees(reading.azimuth))")
        let upward = Text("\(Image(systemName: "arrow.up.and.down")) \(Self.degrees(reading.altitude))")
        drawLine(&context, Text("\(across)   \(upward)"), y: radius * 0.42)
        if let distance = reading.distance {
            let far = Text("\(Image(systemName: "arrow.right")) \(settings.distance(distance))")
            if let climb = reading.climb {
                let sign = climb < 0 ? "−" : "+"
                let icon = climb < 0 ? "arrow.down" : "arrow.up"
                let height = Text("\(Image(systemName: icon)) \(sign + settings.elevation(abs(climb)))")
                drawLine(&context, Text("\(far)   \(height)"), y: radius * 1.58)
            } else {
                drawLine(&context, far, y: radius * 1.58)
            }
        }
    }

    private static func degrees(_ value: Double) -> String { String(format: "%.1f°", value) }

    private func drawLine(_ context: inout GraphicsContext, _ text: Text, y: CGFloat) {
        let resolved = context.resolve(text.font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white))
        let size = resolved.measure(in: CGSize(width: radius * 2, height: 40))
        let box = CGRect(x: radius - size.width / 2 - 9, y: y - size.height / 2 - 3, width: size.width + 18,
                         height: size.height + 6)
        context.fill(Path(roundedRect: box, cornerRadius: box.height / 2), with: .color(.black.opacity(0.45)))
        context.draw(resolved, at: CGPoint(x: radius, y: y))
    }
}

/// The peak in the loupe, by name; tap for its details.
struct LoupeCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let peak = model.aimPeak() {
            Button { model.selectedPeak = peak } label: {
                HStack(spacing: 12) {
                    Image(systemName: "scope").font(.title3)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(peak.peak.displayName(language: model.settings.peakLanguage))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(verbatim: detail(peak))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .contentShape(Capsule())
                .glassEffect(.regular, in: .capsule)
            }
            .buttonStyle(PressScaleStyle())
            .sensoryFeedback(.selection, trigger: peak.id)
        }
    }

    private func detail(_ peak: VisiblePeak) -> String {
        [peak.peak.elevation.map { model.settings.elevation($0) }, model.settings.distance(peak.distance)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
