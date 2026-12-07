import Foundation

public enum CountryDisplay {
    /// Country names in the app's locale, with the catalog's name for codes Foundation doesn't know.
    public static func name(for code: String, fallback: String? = nil, locale: Locale) -> String {
        let code = code.uppercased()
        if code.count == 2, let name = locale.localizedString(forRegionCode: code), name != code {
            return name
        }
        return fallback ?? code
    }
}
