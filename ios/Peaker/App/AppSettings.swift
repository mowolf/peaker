import Foundation
import Observation
import PeakerKit

enum UnitSystem: String, CaseIterable, Identifiable {
    case metric, imperial
    var id: String { rawValue }
    var title: String { self == .metric ? String(localized: "Metric (m, km)") : String(localized: "Imperial (ft, mi)") }
}

enum LabelDensity: String, CaseIterable, Identifiable {
    case few, normal, many
    var id: String { rawValue }
    var title: String {
        switch self {
        case .few: String(localized: "Few", comment: "Label density")
        case .normal: String(localized: "Normal", comment: "Label density")
        case .many: String(localized: "Many", comment: "Label density")
        }
    }
    /// Few: only the highest peaks in view, this many. Normal and many: up to this many, by importance.
    var maxLabels: Int { switch self { case .few: 6; case .normal: 16; case .many: 45 } }
    /// Few ranks by height instead (every peak in view is a candidate).
    var minImportance: Double { switch self { case .few: 0; case .normal: 0.35; case .many: 0.0 } }
}

/// Look of the 3D map (PeakerKit `MapStyle`); one for now.
enum MapStyleChoice: String, CaseIterable, Identifiable {
    case alpine
    var id: String { rawValue }
    var title: String { String(localized: "Alpine", comment: "Map style") }
    var style: MapStyle { .alpine }
}

/// How the peak finder draws the view when the camera is off: the ridges as outlines, or the terrain in 3D,
/// coloured like the map.
enum FinderStyle: String, CaseIterable, Identifiable {
    case outline, terrain
    var id: String { rawValue }
    var title: String {
        switch self {
        case .outline: String(localized: "Outlines", comment: "Peak finder style")
        case .terrain: String(localized: "3D terrain", comment: "Peak finder style")
        }
    }
}

/// Which peaks the 3D map and the peak finder label.
enum MapPeakFilter: String, CaseIterable, Identifiable {
    /// `hidden`: no peak labels or peak book markers at all (a peak found with the search still shows).
    case all, peakBook, hidden
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "All peaks")
        case .peakBook: String(localized: "Peak book only")
        case .hidden: String(localized: "No peaks")
        }
    }
}

/// User settings, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var maxDistanceKm: Double { didSet { defaults.set(maxDistanceKm, forKey: "maxDistanceKm") } }
    /// Metres above the ground, set with the finder's slider. Not kept: a height left over from looking around puts every
    /// line beside its mountain the next time.
    var eyeHeight = standingEyeHeight
    /// A person's, standing on the ground.
    static let standingEyeHeight = 1.8
    var units: UnitSystem { didSet { defaults.set(units.rawValue, forKey: "units") } }
    var labelDensity: LabelDensity { didSet { defaults.set(labelDensity.rawValue, forKey: "labelDensity") } }
    /// The peak finder's drawn view: outlines or 3D terrain.
    var finderStyle: FinderStyle { didSet { defaults.set(finderStyle.rawValue, forKey: "finderStyle") } }
    /// The peak finder's names turned 45°, so more fit side by side.
    var slantedLabels: Bool { didSet { defaults.set(slantedLabels, forKey: "slantedLabels") } }
    /// The landscape shaded under the peak finder's outlines.
    var finderShading: Bool { didSet { defaults.set(finderShading, forKey: "finderShading") } }
    /// Correct the compass from the skyline in the camera image (`SkylineAligner`).
    var alignsToCamera: Bool { didSet { defaults.set(alignsToCamera, forKey: "alignsToCamera") } }
    /// ID of a fixed viewpoint (see `Viewpoint.all`); empty = use GPS.
    var fixedViewpointID: String { didSet { defaults.set(fixedViewpointID, forKey: "fixedViewpointID") } }
    /// Country downloads may use mobile data (and Low Data Mode); off = Wi-Fi only.
    var allowsMobileDataDownloads: Bool {
        didSet { defaults.set(allowsMobileDataDownloads, forKey: "allowsMobileDataDownloads") }
    }

    /// "<peak id>|<day>" of the last "Mark as climbed?" prompt the user closed, so it stays closed that day.
    var dismissedSummitPrompt: String {
        didSet { defaults.set(dismissedSummitPrompt, forKey: "dismissedSummitPrompt") }
    }

    var mapStyle: MapStyleChoice { didSet { defaults.set(mapStyle.rawValue, forKey: "mapStyle") } }
    /// Height exaggeration of the 3D map (1 = true to scale).
    var mapExaggeration: Double { didSet { defaults.set(mapExaggeration, forKey: "mapExaggeration") } }
    /// Height lines (contours) on the map.
    var mapContours: Bool { didSet { defaults.set(mapContours, forKey: "mapContours") } }
    /// Rivers and streams on the map.
    var mapRivers: Bool { didSet { defaults.set(mapRivers, forKey: "mapRivers") } }
    /// Peaks labelled on the map: all, or only those in the peak book.
    var mapPeakFilter: MapPeakFilter { didSet { defaults.set(mapPeakFilter.rawValue, forKey: "mapPeakFilter") } }
    /// The peak book's tracks on the map and the finder's 3D terrain.
    var mapTracks: Bool { didSet { defaults.set(mapTracks, forKey: "mapTracks") } }
    /// Huts on the map (zoomed in) and in the peak finder (L-15).
    var mapHuts: Bool { didSet { defaults.set(mapHuts, forKey: "mapHuts") } }
    var finderHuts: Bool { didSet { defaults.set(finderHuts, forKey: "finderHuts") } }
    /// Look for new Apple Health workouts when the app opens, and offer them for import.
    var autoImportHealth: Bool { didSet { defaults.set(autoImportHealth, forKey: "autoImportHealth") } }
    /// Update downloaded countries when the catalog has newer data, over Wi-Fi (O-7).
    var autoUpdatePacks: Bool { didSet { defaults.set(autoUpdatePacks, forKey: "autoUpdatePacks") } }
    /// Keep copies of the library photos that entries link to (`OfflinePhotos`).
    var loadsLibraryPhotos: Bool { didSet { defaults.set(loadsLibraryPhotos, forKey: "loadsLibraryPhotos") } }
    /// Keep the peak book in line with iCloud Drive and the other devices (`PeakBookSync`).
    var syncsPeakBook: Bool { didSet { defaults.set(syncsPeakBook, forKey: "syncsPeakBook") } }
    /// Entries show their first photo as their picture, not the peak in 3D (`PeakPicture`).
    var showsFirstPhoto: Bool { didSet { defaults.set(showsFirstPhoto, forKey: "showsFirstPhoto") } }
    /// Photos copied into the peak book keep where they were taken (I-3).
    var keepsPhotoLocations: Bool { didSet { defaults.set(keepsPhotoLocations, forKey: "keepsPhotoLocations") } }
    /// Climbs imported from the photo library get some of their photos (RV-12).
    var attachesSummitPhotos: Bool { didSet { defaults.set(attachesSummitPhotos, forKey: "attachesSummitPhotos") } }

    init() {
        maxDistanceKm = defaults.object(forKey: "maxDistanceKm") as? Double ?? 200
        units = UnitSystem(rawValue: defaults.string(forKey: "units") ?? "") ?? .metric
        labelDensity = LabelDensity(rawValue: defaults.string(forKey: "labelDensity") ?? "") ?? .normal
        finderStyle = FinderStyle(rawValue: defaults.string(forKey: "finderStyle") ?? "") ?? .outline
        if defaults.bool(forKey: FinderScene.pendingKey) {
            // The app ended while the 3D terrain was being built or had just appeared: start with the outlines.
            finderStyle = .outline
            defaults.removeObject(forKey: FinderScene.pendingKey)
        }
        slantedLabels = defaults.object(forKey: "slantedLabels") as? Bool ?? true
        finderShading = defaults.object(forKey: "finderShading") as? Bool ?? true
        alignsToCamera = defaults.object(forKey: "alignsToCamera") as? Bool ?? true
        fixedViewpointID = defaults.string(forKey: "fixedViewpointID") ?? ""
        allowsMobileDataDownloads = defaults.bool(forKey: "allowsMobileDataDownloads")  // default false
        dismissedSummitPrompt = defaults.string(forKey: "dismissedSummitPrompt") ?? ""
        mapStyle = MapStyleChoice(rawValue: defaults.string(forKey: "mapStyle") ?? "") ?? .alpine
        mapExaggeration = defaults.object(forKey: "mapExaggeration") as? Double ?? 1.3
        mapContours = defaults.object(forKey: "mapContours") as? Bool ?? false
        mapRivers = defaults.object(forKey: "mapRivers") as? Bool ?? true
        mapPeakFilter = MapPeakFilter(rawValue: defaults.string(forKey: "mapPeakFilter") ?? "") ?? .all
        mapTracks = defaults.object(forKey: "mapTracks") as? Bool ?? true
        mapHuts = defaults.object(forKey: "mapHuts") as? Bool ?? true
        finderHuts = defaults.bool(forKey: "finderHuts")  // default false
        autoImportHealth = defaults.bool(forKey: "autoImportHealth")  // default false
        autoUpdatePacks = defaults.object(forKey: "autoUpdatePacks") as? Bool ?? true
        keepsPhotoLocations = defaults.bool(forKey: "keepsPhotoLocations")  // default false
        showsFirstPhoto = defaults.object(forKey: "showsFirstPhoto") as? Bool ?? true
        syncsPeakBook = defaults.bool(forKey: "syncsPeakBook")  // default false
        loadsLibraryPhotos = defaults.bool(forKey: "loadsLibraryPhotos")  // default false
        attachesSummitPhotos = defaults.object(forKey: "attachesSummitPhotos") as? Bool ?? true
    }

    /// Language for peak names: the device's language (OSM/Wikidata `name:<code>`).
    var peakLanguage: String? { Locale.current.language.languageCode?.identifier }

    func elevation(_ metres: Double) -> String {
        units == .metric
            ? "\(Int(metres.rounded())) m"
            : "\(Int((metres / 0.3048).rounded())) ft"
    }

    // MARK: Tour values (stored in metres, km, °C; shown and typed in the unit setting)

    var elevationUnit: String { units == .metric ? "m" : "ft" }
    var distanceUnit: String { units == .metric ? "km" : "mi" }
    var temperatureUnit: String { units == .metric ? "°C" : "°F" }

    /// Metres ⇄ the elevation unit.
    func elevationValue(_ metres: Double) -> Double { units == .metric ? metres : metres / 0.3048 }
    func metres(fromElevation value: Double) -> Double { units == .metric ? value : value * 0.3048 }
    /// Kilometres ⇄ the distance unit.
    func distanceValue(_ km: Double) -> Double { units == .metric ? km : km / 1.609344 }
    func kilometres(fromDistance value: Double) -> Double { units == .metric ? value : value * 1.609344 }
    /// °C ⇄ the temperature unit.
    func temperatureValue(_ celsius: Double) -> Double { units == .metric ? celsius : celsius * 9 / 5 + 32 }
    func celsius(fromTemperature value: Double) -> Double { units == .metric ? value : (value - 32) * 5 / 9 }

    /// "1400 m" / "4593 ft" for an ascent.
    func ascent(_ metres: Double) -> String { elevation(metres) }

    /// "14.2 km" / "8.8 mi".
    func tourDistance(_ km: Double) -> String {
        let v = distanceValue(km)
        return (v < 100 ? String(format: "%.1f", v) : "\(Int(v.rounded()))") + " " + distanceUnit
    }

    /// "12 °C", "2–14 °C".
    func temperature(_ range: ClosedRange<Double>) -> String {
        let lo = Int(temperatureValue(range.lowerBound).rounded()), hi = Int(temperatureValue(range.upperBound).rounded())
        return (lo == hi ? "\(lo)" : "\(lo)–\(hi)") + " " + temperatureUnit
    }

    func distance(_ metres: Double) -> String {
        if units == .metric {
            return metres < 10_000 ? String(format: "%.1f km", metres / 1000) : "\(Int((metres / 1000).rounded())) km"
        }
        let miles = metres / 1609.344
        return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
    }
}
