import Foundation
import Testing
@testable import PeakerKit

struct CountryDisplayTests {
    @Test func localizesCatalogNamesAndKeepsCustomRegions() {
        let german = Locale(identifier: "de_AT")
        #expect(CountryDisplay.name(for: "at", fallback: "Austria", locale: german) == "Österreich")
        #expect(CountryDisplay.name(for: "IT", fallback: "Italy", locale: german) == "Italien")
        #expect(CountryDisplay.name(for: "ALPS", fallback: "Alps", locale: german) == "Alps")
    }
}
