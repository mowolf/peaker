import Foundation
import Observation
import PeakerKit

/// What earlier imports read (`ImportLog`, kept in Application Support: it is the app's bookkeeping, not part of
/// the peak book), and the automatic check for new Apple Health workouts: when the app opens, new workouts with a
/// route are read and, if any is worth importing, shown for review (`pending`).
@MainActor
@Observable
final class TourImports {
    private(set) var log: ImportLog
    /// New tours the automatic check found: reviewed in a sheet, where the user picks what to import.
    var pending: HistoryImporter?

    @ObservationIgnored private var checking: HistoryImporter?
    @ObservationIgnored private var lastCheck: Date?
    private let url: URL

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("import-log.json")) {
        self.url = url
        log = ImportLog.load(from: url)
    }

    func update(_ change: (inout ImportLog) -> Void) {
        change(&log)
        try? log.save(to: url)
    }

    /// Turned on in the import sheet: ask for access now (the check runs at launch, where a prompt would surprise),
    /// then look right away.
    func enableAutomatic(app: AppModel) async {
        try? await HealthHistory.authorize()
        lastCheck = nil
        checkAutomatically(app: app)
    }

    /// Look for new Apple Health workouts if the setting is on. At most every 10 minutes, never while a review
    /// is open, and only once the peak book is loaded (to tell what is in it already).
    func checkAutomatically(app: AppModel) {
        guard app.settings.autoImportHealth, HealthHistory.isAvailable, app.peakBook.isLoaded,
              checking == nil, pending == nil else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 600 { return }
        lastCheck = Date()
        let importer = HistoryImporter(isAutomatic: true)
        checking = importer
        importer.onScanFinished = { [weak self] importer in
            guard let self else { return }
            self.checking = nil
            guard importer.error == nil else {
                importer.cancel()
                return
            }
            if importer.candidates.contains(where: \.isPickedByDefault) {
                if self.pending == nil {
                    self.pending = importer
                } else {
                    importer.cancel()  // a file was opened meanwhile: the next check finds these tours again
                }
            } else {
                // Only rides, runs, tours already in the book: nothing to ask about. Remembered as reviewed.
                importer.finishReview()
                importer.cancel()
            }
        }
        importer.scanHealth(app: app)
    }
}
