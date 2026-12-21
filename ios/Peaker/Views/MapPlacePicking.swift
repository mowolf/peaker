import PeakerKit
import SwiftUI
import UIKit

// Picking a place on the map for the peak finder's panorama (`AppModel.startPickingViewpoint`).

/// Crosshair in the middle of the map, where the camera looks: the place to pick.
struct PickCrosshair: View {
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
struct PickPlaceCard: View {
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
