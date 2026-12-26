import PeakerKit
import SwiftUI

/// Heading tape: degrees and cardinal directions around the current view direction.
struct CompassRibbon: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            let heading = model.heading
            Canvas { context, size in
                let width = Double(size.width), height = Double(size.height)
                let pointsPerDegree: Double = width / 90  // 90° visible across the ribbon
                let mid: Double = width / 2
                let first = Int((heading - 45).rounded(.down))
                for deg in first...(first + 91) {
                    let offset: Double = Double(deg) - heading
                    let x: Double = mid + offset * pointsPerDegree
                    let d = ((deg % 360) + 360) % 360
                    if d % 5 != 0 { continue }
                    let major = d % 45 == 0
                    // The current heading is written in the middle: no other labels next to it.
                    let nearCentre = abs(offset) < 11
                    let tickLength: Double = major ? 7 : 5
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: height - tickLength))
                    tick.addLine(to: CGPoint(x: x, y: height - 2))
                    context.stroke(tick, with: .color(.white.opacity(major ? 0.9 : 0.4)), lineWidth: major ? 1.5 : 1)
                    if nearCentre {
                        continue
                    } else if major {
                        let label = Self.cardinal(d)
                        context.draw(Text(label).font(.system(size: 10, weight: .bold)).foregroundStyle(.white),
                                     at: CGPoint(x: x, y: height / 2 - 3))
                    } else if d % 15 == 0 {
                        context.draw(Text(verbatim: "\(d)").font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.6)),
                                     at: CGPoint(x: x, y: height / 2 - 3))
                    }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .overlay {
                // The current heading, in line with the other labels, with a tick below it.
                let value = ((Int(heading.rounded()) % 360) + 360) % 360
                Canvas { context, size in
                    let mid = Double(size.width) / 2, height = Double(size.height)
                    context.draw(Text(verbatim: "\(value)° \(Self.cardinal(value))")
                        .font(.system(size: 11, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white), at: CGPoint(x: mid, y: height / 2 - 3))
                    var tick = Path()
                    tick.move(to: CGPoint(x: mid, y: height - 8))
                    tick.addLine(to: CGPoint(x: mid, y: height - 2))
                    context.stroke(tick, with: .color(.white), lineWidth: 2)
                }
                .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("Compass heading")
        .accessibilityValue("\(Int(model.heading.rounded())) degrees")
    }

    static func cardinal(_ degrees: Int) -> String {
        [String(localized: "N", comment: "Compass: north"), String(localized: "NE", comment: "Compass: north-east"),
         String(localized: "E", comment: "Compass: east"), String(localized: "SE", comment: "Compass: south-east"),
         String(localized: "S", comment: "Compass: south"), String(localized: "SW", comment: "Compass: south-west"),
         String(localized: "W", comment: "Compass: west"), String(localized: "NW", comment: "Compass: north-west")][((degrees + 22) / 45) % 8]
    }
}

/// The top of the peak finder: a thin compass, and where you are in small print below it (tap to update the position).
struct HeadingBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 3) {
            CompassRibbon()
                .frame(height: 26)
                .glassEffect(.clear.tint(.black.opacity(0.12)), in: .capsule)
            Button { if model.fixedViewpoint == nil { model.updatePositionNow() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.pickedViewpoint != nil && model.horizonStore.summit == nil ? "mappin"
                          : model.isOnSummit ? "mountain.2.fill" : "location.fill")
                        .imageScale(.small)
                    Text(model.viewpointName).fontWeight(.semibold)
                    if let detail = model.viewpointDetail {
                        Text(verbatim: "· " + detail + (model.isPositionRough ? " · " + String(localized: "improving…") : ""))
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.9))
                .shadow(color: .black.opacity(0.6), radius: 2)
                .lineLimit(1)
                // Up over the compass, which takes no taps itself.
                .contentShape(Rectangle().inset(by: -14))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Position: \(model.viewpointName). Update position")
        }
        .frame(maxWidth: 320)
    }
}
