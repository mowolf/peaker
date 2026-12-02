import Foundation
import Testing
@testable import PeakerKit

struct PeakPortraitTests {
    /// A cone: renders, fills the middle, leaves the corners clear.
    @Test func rendersACone() throws {
        let image = try #require(PeakPortrait.render(latitude: 46, longitude: 8) { lat, lon in
            let dy = (lat - 46) * 111_320, dx = (lon - 8) * 111_320 * cos(46 * .pi / 180)
            return Float(max(1_500, 3_000 - (dx * dx + dy * dy).squareRoot() * 0.6))
        })
        #expect(image.width == 256 && image.rgba.count == 256 * 256 * 4)
        let centre = (128 * 256 + 128) * 4
        #expect(image.rgba[centre + 3] == 255)
        #expect(image.rgba[3] == 0)
    }

    /// Land cover decides the colour: the same cone as forest is green, as glacier white; unknown cells fall
    /// back to the height guess.
    @Test func landCoverColoursTheGround() throws {
        let cone: (Double, Double) -> Float? = { lat, lon in
            let dy = (lat - 46) * 111_320, dx = (lon - 8) * 111_320 * cos(46 * .pi / 180)
            return Float(max(1_500, 1_800 - (dx * dx + dy * dy).squareRoot() * 0.15))
        }
        func centre(_ kind: LandCoverClass?) throws -> [UInt8] {
            let image = try #require(PeakPortrait.render(latitude: 46, longitude: 8,
                                                         cover: kind.map { k in { _, _ in k.rawValue } },
                                                         height: cone))
            let i = (110 * 256 + 128) * 4
            return Array(image.rgba[i..<(i + 3)])
        }
        let forest = try centre(.tree), snow = try centre(.snow), guess = try centre(nil)
        #expect(forest[1] > forest[0] + 30 && forest[1] > forest[2] + 30)
        #expect(snow.allSatisfy { $0 > 200 })
        #expect(try centre(LandCoverClass.none) == guess)
    }

    @Test func missingDataGivesNothing() {
        #expect(PeakPortrait.render(latitude: 46, longitude: 8) { _, _ in nil } == nil)
    }

    /// Preview: with PEAK_PORTRAIT_DIR set to a folder of `.grid` height samples, writes a `.rgba` per grid.
    @Test func preview() throws {
        guard let dir = ProcessInfo.processInfo.environment["PEAK_PORTRAIT_DIR"] else { return }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".grid") }
        for file in files {
            let data = try Data(contentsOf: URL(fileURLWithPath: dir + "/" + file))
            let lat = data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: Double.self) }
            let lon = data.withUnsafeBytes { $0.load(fromByteOffset: 8, as: Double.self) }
            let n = Int(data.withUnsafeBytes { $0.load(fromByteOffset: 16, as: Int32.self) })
            let spacing = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: Double.self) }
            let heights: [Float] = data.dropFirst(28).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let mLat = 111_320.0, mLon = 111_320.0 * cos(lat * .pi / 180)
            let image = PeakPortrait.render(latitude: lat, longitude: lon) { la, lo in
                let r = (la - lat) * mLat / spacing + Double(n - 1) / 2
                let c = (lo - lon) * mLon / spacing + Double(n - 1) / 2
                guard r >= 0, c >= 0, r < Double(n - 1), c < Double(n - 1) else { return nil }
                let r0 = Int(r), c0 = Int(c), fr = Float(r - Double(r0)), fc = Float(c - Double(c0))
                let h = { heights[$0 * n + $1] }
                return (h(r0, c0) * (1 - fc) + h(r0, c0 + 1) * fc) * (1 - fr) + (h(r0 + 1, c0) * (1 - fc) + h(r0 + 1, c0 + 1) * fc) * fr
            }
            try Data(try #require(image).rgba).write(to: URL(fileURLWithPath: dir + "/" + file.replacingOccurrences(of: ".grid", with: ".rgba")))
        }
    }
}
