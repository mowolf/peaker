import PeakerKit
import SwiftUI
import UIKit

/// The shaded landscape around the viewpoint (`ReliefPanorama`), ready to draw.
struct FinderRelief {
    let panorama: ReliefPanorama
    let image: Image

    init?(_ panorama: ReliefPanorama) {
        guard let picture = Self.image(panorama.pixels, width: panorama.width, height: panorama.height,
                                       alpha: .noneSkipLast) else { return nil }
        self.panorama = panorama
        image = Image(decorative: picture, scale: 1)
    }

    /// What `pose` sees, drawn without the GPU: for saved pictures.
    func picture(pose: CameraPose, size: CGSize, scale: Double) async -> UIImage? {
        let panorama = panorama
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        let pixels = await Task.detached(priority: .userInitiated) {
            Data(panorama.render(pose: pose, width: width, height: height, scale: scale))
        }.value
        return Self.image(pixels, width: width, height: height, alpha: .premultipliedLast)
            .map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
    }

    private static func image(_ pixels: Data, width: Int, height: Int, alpha: CGImageAlphaInfo) -> CGImage? {
        guard let provider = CGDataProvider(data: pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Draws the shaded landscape for a camera pose, on the GPU; the sky stays clear.
struct ReliefView: View {
    let relief: FinderRelief
    let pose: CameraPose

    var body: some View {
        Rectangle()
            .fill(.white)
            .colorEffect(ShaderLibrary.reliefPanorama(
                Self.vector(pose.forward), Self.vector(pose.right), Self.vector(pose.up),
                .float(pose.focalLength), .float2(pose.centerX, pose.centerY), .image(relief.image)))
            .allowsHitTesting(false)
    }

    private static func vector(_ v: Vec3) -> Shader.Argument { .float3(v.x, v.y, v.z) }
}
