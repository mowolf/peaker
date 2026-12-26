import Foundation
import Testing
@testable import PeakerKit

struct PeakBookCacheTests {
    private let cache = PeakBookCache(key: "a", files: [
        .init(name: "2026-08-14 Matterhorn.md", modified: Date(timeIntervalSinceReferenceDate: 808_123_456.123456789),
              text: "---\r\ndate: 2026-08-14\r\npeaks:\r\n  - id: wd:Q1374\r\n---\r\n# Föhn 🏔️\n", resolvedIDs: ["wd:Q1374", nil]),
        .init(name: "Note.md", modified: .distantPast, text: "No front matter", resolvedIDs: []),
    ])

    /// Dates must come back exactly: a file counts as unchanged only with the very same one.
    @Test func roundTripIsExact() throws {
        #expect(PeakBookCache(data: try cache.encoded(), key: "a") == cache)
    }

    @Test func otherPeakDataOrDamageMakesItUseless() throws {
        let data = try cache.encoded()
        #expect(PeakBookCache(data: data, key: "b") == nil)
        #expect(PeakBookCache(data: data.prefix(data.count / 2), key: "a") == nil)
        #expect(PeakBookCache(data: Data(), key: "a") == nil)
    }
}
