import Foundation

/// A three-peak `PKW1` file written by the pipeline (Matterhorn with an Italian name and an alternative name,
/// Mönch, Guagua Pichincha). pipeline/tests/test_peaks.py::test_world_file checks that the pipeline still
/// writes exactly these bytes; after a format change, regenerate them with that test's input (`WORLD_OSM`,
/// `build_world(..., use_geonames=False)`, the gunzipped `WorldPeaks.bin.gz` as base64).
enum WorldPeaksFixture {
    static let data = Data(base64Encoded: """
        UEtXMQMAAAADAAAAKwAAADsAAAD//7H/AAAAAC0ABwABAAAALgAHAAIAAACA4P7/7Iq9Aly3xgJ4JVP7aNx0AFjieQCwEn4RDhABAADm5qwBAAECAAAAAAAAAF4FAAAAAAAABAAAAAAAAAAAAAAAEAAAACUAAAArAAAAAAAAABIAAAA0AAAAOwAAAEd1YWd1YSBQaWNoaW5jaGFNYXR0ZXJob3JuH2l0HkNlcnZpbm9Nw7ZuY2ggZ3VhZ3VhIHBpY2hpbmNoYQogbWF0dGVyaG9ybiBjZXJ2aW5vIGhvcm5saSBnaXBmZWwKIG1vbmNoCg==
        """, options: .ignoreUnknownCharacters)!
}
