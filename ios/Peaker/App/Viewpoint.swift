import Foundation
import PeakerKit

/// Famous viewpoints for trying the app from anywhere (Settings › Viewpoint); they need the country downloaded.
struct Viewpoint: Identifiable, Hashable {
    let id: String
    let name: String
    let region: String
    let coordinate: GeoCoordinate
    /// Direction the touch-mode view starts in (towards the famous view).
    let initialYaw: Double
    /// The place's time zone, if known (the sun's times and the 3D terrain's light use its clock).
    var timeZone: TimeZone? = nil

    static let gornergrat = Viewpoint(id: "gornergrat", name: "Gornergrat", region: String(localized: "Zermatt, Switzerland"),
                                      coordinate: GeoCoordinate(latitude: 45.9832, longitude: 7.7849), initialYaw: 255,
                                      timeZone: TimeZone(identifier: "Europe/Zurich"))
    static let kalaPatthar = Viewpoint(id: "kala-patthar", name: "Kala Patthar", region: String(localized: "Everest, Nepal"),
                                       coordinate: GeoCoordinate(latitude: 27.9958, longitude: 86.8285), initialYaw: 85,
                                       timeZone: TimeZone(identifier: "Asia/Kathmandu"))
    static let poonHill = Viewpoint(id: "poon-hill", name: "Poon Hill", region: String(localized: "Annapurna, Nepal"),
                                    coordinate: GeoCoordinate(latitude: 28.4005, longitude: 83.6969), initialYaw: 10,
                                    timeZone: TimeZone(identifier: "Asia/Kathmandu"))
    static let all = [gornergrat, kalaPatthar, poonHill]

    static func with(id: String) -> Viewpoint? { all.first { $0.id == id } }
}
