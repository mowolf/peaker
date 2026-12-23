import Testing
@testable import PeakerKit

struct TourGroupsTests {
    private func stop(_ id: String?, _ country: String?, _ region: String?) -> TourFilter.Stop {
        .init(peakID: id, name: id ?? "", country: country, region: region)
    }

    private func item(_ stops: TourFilter.Stop...) -> TourFilter.Item { .init(day: nil, edited: nil, stops: stops) }

    @Test func groupsByCountryRegionAndPeak() {
        let a = stop("A", "AT", "Kaiser"), b = stop("B", "AT", "Kaiser"), c = stop("C", "DE", "Wetterstein")
        // 0 and 3: B; 1: a traverse of A and B; 2: over the border; 4: no peak.
        let groups = TourGroups([item(b), item(a, b), item(a, c), item(b), item(stop(nil, "AT", "Kaiser"))]).countries
        #expect(groups.map(\.code) == ["AT", "DE"])
        #expect(groups[0].regions.map(\.name) == ["Kaiser"])
        #expect(groups[0].regions[0].peaks.map(\.id) == ["A", "B", nil])
        #expect(groups[0].regions[0].peaks.map(\.tours) == [[1, 2], [0, 3], [4]])
        #expect(groups[1].regions[0].peaks.map(\.tours) == [[2]])
    }

    @Test func toursWithoutAPlaceStillShow() {
        #expect(TourGroups([]).countries.isEmpty)
        let only = TourGroups([item()]).countries
        #expect(only.map(\.code) == [nil] && only[0].regions[0].peaks.map(\.tours) == [[0]])
        // Together with others whose place isn't known: once each.
        for list in [[item(), item(stop(nil, nil, nil))], [item(), item(stop("X", nil, "Sea"))]] {
            let regions = TourGroups(list).countries.flatMap(\.regions)
            #expect(regions.flatMap(\.peaks).flatMap(\.tours).sorted() == [0, 1])
        }
    }
}
