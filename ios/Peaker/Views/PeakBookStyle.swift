import PeakerKit
import SwiftUI
import UIKit

// What the peak book's screens (list, entry page, editor) share: the accent colour, status names, the map button.

extension Color {
    /// The peak book's alpine green; lighter in dark mode so it reads on dark backgrounds.
    static let alpine = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.45, green: 0.74, blue: 0.58, alpha: 1)
        : UIColor(red: 0.18, green: 0.42, blue: 0.31, alpha: 1) })
}

extension PeakEntry.Status {
    /// "Climbed", "Attempted", "Wishlist".
    var title: String {
        switch self {
        case .summited: String(localized: "Climbed")
        case .attempted: String(localized: "Attempted")
        case .planned: String(localized: "Wishlist")
        }
    }

    var symbol: String {
        switch self {
        case .summited: "checkmark.circle.fill"
        case .attempted: "arrow.uturn.down.circle"
        case .planned: "heart.fill"
        }
    }

    var color: Color {
        switch self {
        case .summited: .green
        case .attempted: .orange
        case .planned: .pink
        }
    }
}

extension StoredEntry {
    /// The file name without ".md", for the names of the entry's track and photo files.
    var stem: String { String(fileName.dropLast(fileName.hasSuffix(".md") ? 3 : 0)) }

    /// `peaks` that have a position, with the installed peak each was matched to: the matched IDs belong to the
    /// peaks as stored; for peaks changed since (in the editor), their own ID.
    func mapPeaks(_ peaks: [PeakEntry.Peak]) -> [MapPeak] {
        let resolved = peaks == entry.peaks ? resolvedIDs : peaks.map(\.id)
        return zip(peaks, resolved + Array(repeating: nil, count: max(0, peaks.count - resolved.count)))
            .filter { $0.0.coordinate != nil }
            .map { MapPeak(peak: $0.0, resolvedID: $0.1) }
    }
}

/// A peak of an entry that can be shown on the map.
struct MapPeak {
    var peak: PeakEntry.Peak
    var resolvedID: String?
}

/// "Show on Map": the peak, or a menu of the entry's peaks when it has several. Closes the peak book and circles
/// the peak on the map.
struct ShowOnMapButton: View {
    let peaks: [MapPeak]
    let show: (MapPeak) -> Void

    var body: some View {
        if peaks.count == 1 {
            Button("Show on Map", systemImage: "map") { show(peaks[0]) }
        } else if !peaks.isEmpty {
            Menu {
                ForEach(Array(peaks.enumerated()), id: \.offset) { _, item in
                    Button(item.peak.displayName, systemImage: "mountain.2") { show(item) }
                }
            } label: {
                Label("Show on Map", systemImage: "map")
            }
        }
    }
}

/// "Peaker": find the peak in the peak finder (camera / panorama), or a menu of the entry's peaks when it has
/// several. Sits next to "Show on Map".
struct PeakerButton: View {
    let peaks: [MapPeak]
    let find: (MapPeak) -> Void

    var body: some View {
        if peaks.count == 1 {
            Button("Peaker", systemImage: "binoculars") { find(peaks[0]) }
                .accessibilityLabel("Find in the peak finder")
        } else if !peaks.isEmpty {
            Menu {
                ForEach(Array(peaks.enumerated()), id: \.offset) { _, item in
                    Button(item.peak.displayName, systemImage: "mountain.2") { find(item) }
                }
            } label: {
                Label("Peaker", systemImage: "binoculars")
            }
            .accessibilityLabel("Find in the peak finder")
        }
    }
}
