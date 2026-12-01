import Foundation

/// A three-peak `PKW2` file written by the pipeline (Matterhorn with an Italian name and an alternative name,
/// Mönch, Guagua Pichincha). pipeline/tests/test_peaks.py::test_world_file checks that the pipeline still
/// writes exactly these bytes; after a format change, regenerate them with that test's input (`WORLD_OSM`,
/// `build_world(..., use_geonames=False)`, the gunzipped `WorldPeaks.bin.gz` as base64).
enum WorldPeaksFixture {
    static let data = Data(base64Encoded: """
        UEtXMgMAAAADAAAAZgAAAP//sf8AAAAALQAHAAEAAAAuAAcAAgAAACnt7/nXkyGQmqjg/LASfhEOEAEAAObmrAEAAQIAAAAAXgUAAAAEAAAAAAAAAAAiAAAAWQAAAGYAAABHdWFndWEgUGljaGluY2hhHSBndWFndWEgcGljaGluY2hhTWF0dGVyaG9ybh9pdB5DZXJ2aW5vHSBtYXR0ZXJob3JuIGNlcnZpbm8gaG9ybmxpIGdpcGZlbE3Dtm5jaB0gbW9uY2g=
        """, options: .ignoreUnknownCharacters)!
}
