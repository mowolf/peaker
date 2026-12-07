import Foundation
import PeakerKit

enum PeakSearchPlaces {
    private static let ranges: MountainRanges? = {
        guard let url = Bundle.main.url(forResource: "MountainRanges", withExtension: "bin"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? MountainRanges(data: data)
    }()

    @concurrent
    static func label(for peak: PeakInfo, locale: Locale, outlines: CountryOutlines?) async -> String? {
        guard !Task.isCancelled else { return nil }
        let aliases = [peak.name] + Array(peak.names.values)
        let range = ranges?.name(at: peak.coordinate, language: locale.language.languageCode?.identifier,
                                 excluding: aliases)
        let code = outlines?.country(at: peak.coordinate)
        let country = code.flatMap { locale.localizedString(forRegionCode: $0) }
        if let range, let country, range.caseInsensitiveCompare(country) != .orderedSame {
            return "\(range) · \(country)"
        }
        return range ?? country
    }
}
