import Foundation
import Testing
@testable import PeakerKit

@Suite struct CloudSyncTests {
    private func file(_ hash: String, at time: Double = 0) -> CloudSync.File {
        .init(hash: hash, stamp: .init(size: hash.count, modified: Date(timeIntervalSinceReferenceDate: time)))
    }

    private func base(_ hash: String) -> CloudSync.Base {
        .init(hash: hash, local: file(hash).stamp, cloud: file(hash).stamp)
    }

    private func action(_ local: CloudSync.File?, _ cloud: CloudSync.File?, _ base: CloudSync.Base?) -> CloudSync.Action? {
        CloudSync.action(local: local, cloud: cloud.map { .ready($0) }, base: base)
    }

    @Test func oneSideChanged() {
        #expect(action(file("a"), file("a"), base("a")) == nil)
        #expect(action(file("b"), file("a"), base("a")) == .upload)
        #expect(action(file("a"), file("b"), base("a")) == .download)
        #expect(action(file("a"), nil, nil) == .upload)
        #expect(action(nil, file("a"), nil) == .download)
        #expect(action(nil, file("a"), base("a")) == .deleteCloud)
        #expect(action(file("a"), nil, base("a")) == .deleteLocal)
        #expect(action(nil, nil, base("a")) == .forget)
        #expect(action(nil, nil, nil) == nil)
    }

    @Test func aChangeWinsOverADeletion() {
        #expect(action(file("b"), nil, base("a")) == .upload)
        #expect(action(nil, file("b"), base("a")) == .download)
    }

    @Test func bothSidesChanged() {
        #expect(action(file("b", at: 2), file("c", at: 1), base("a")) == .conflict(localIsNewer: true))
        #expect(action(file("b", at: 1), file("c", at: 2), base("a")) == .conflict(localIsNewer: false))
        #expect(action(file("b", at: 1), file("c", at: 2), nil) == .conflict(localIsNewer: false))
        // To the same: nothing to keep apart.
        #expect(action(file("b", at: 1), file("b", at: 2), base("a")) == .remember)
        #expect(action(file("b"), file("b"), nil) == .remember)
        // Touched, not changed.
        #expect(action(file("a", at: 5), file("a"), base("a")) == .remember)
    }

    @Test func notDownloadedYet() {
        #expect(CloudSync.action(local: nil, cloud: .pending, base: nil) == nil)
        #expect(CloudSync.action(local: file("b"), cloud: .pending, base: base("a")) == nil)
    }

    @Test func massDeletion() {
        #expect(!CloudSync.isMassDeletion(0, of: 0))
        #expect(!CloudSync.isMassDeletion(1, of: 1))
        #expect(!CloudSync.isMassDeletion(2, of: 3))
        #expect(CloudSync.isMassDeletion(3, of: 3))
        #expect(!CloudSync.isMassDeletion(10, of: 12))
        #expect(CloudSync.isMassDeletion(100, of: 180))
        #expect(!CloudSync.isMassDeletion(20, of: 180))
    }

    @Test func syncedFiles() {
        #expect(CloudSync.isSynced("2026-08-14 Zugspitze.md"))
        #expect(CloudSync.isSynced("Tracks/Zugspitze.gpx"))
        #expect(CloudSync.isSynced("Photos/Zugspitze 2.heic"))
        for path in ["Notes.txt", ".hidden.md", "Backups/2026/Rigi.md", "Tracks/.Rigi.gpx.icloud", "Tracks", "Tracks/2026/a.gpx", "Other/a.gpx"] {
            #expect(!CloudSync.isSynced(path), "\(path)")
        }
        #expect(["B.md", "Tracks/a.gpx", "A.md", "Photos/a.heic"].sorted(by: CloudSync.order)
                == ["Photos/a.heic", "Tracks/a.gpx", "A.md", "B.md"])
    }

    @Test func conflictNames() {
        let date = Date(timeIntervalSince1970: 1_798_036_325)
        let name = CloudSync.conflictName(for: "Mt. Rigi.md", modified: date)
        #expect(name == "Mt. Rigi (conflict 2026-12-23 14.32.05).md")
        #expect(CloudSync.original(of: name) == "Mt. Rigi.md")
        #expect(CloudSync.conflictName(for: name, modified: date) == name)
        #expect(CloudSync.conflictName(for: "Tracks/a.gpx", modified: date) == "Tracks/a (conflict 2026-12-23 14.32.05).gpx")
        #expect(CloudSync.original(of: "Mt. Rigi.md") == nil)
        #expect(CloudSync.original(of: "Rigi (conflict of interest).md") == nil)
    }

    // MARK: - Several devices

    /// A device, syncing the way the app does.
    private struct Device {
        var files: [String: CloudSync.File] = [:]
        var bases: [String: CloudSync.Base] = [:]

        /// Conflict copies written here wait for the next sync, as in the app.
        mutating func sync(_ cloud: inout [String: CloudSync.File]) {
            for path in Set(files.keys).union(cloud.keys).union(bases.keys).sorted() {
                let mine = files[path], theirs = cloud[path]
                guard let action = CloudSync.action(local: mine, cloud: theirs.map { .ready($0) }, base: bases[path])
                else { continue }
                switch action {
                case .upload: cloud[path] = mine
                case .download: files[path] = theirs
                case .deleteLocal: files[path] = nil
                case .deleteCloud: cloud[path] = nil
                case .conflict(let localIsNewer):
                    let older = localIsNewer ? theirs! : mine!
                    let date = Date(timeIntervalSinceReferenceDate: older.stamp.modified)
                    files[CloudSync.conflictName(for: path, modified: date)] = older
                    if localIsNewer { cloud[path] = mine } else { files[path] = theirs }
                case .remember, .forget: break
                }
                bases[path] = files[path].flatMap { file in
                    cloud[path].map { .init(hash: file.hash, local: file.stamp, cloud: $0.stamp) }
                }
            }
        }
    }

    /// Three devices change, add and delete files at random and sync now and then: in the end all hold the same, and
    /// the latest text written on each device is there unless a device that knew it changed or deleted it.
    @Test(arguments: 0..<40) func devicesEndUpTheSame(seed: UInt64) {
        var random = SplitMix(state: seed)
        var devices = [Device(), Device(), Device()]
        var cloud: [String: CloudSync.File] = [:]
        var clock = 0.0
        var written = Set<String>(), replaced = Set<String>()
        for _ in 0..<200 {
            clock += 10
            let d = Int.random(in: 0..<3, using: &random)
            let path = "\(Int.random(in: 0..<5, using: &random)).md"
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<5:
                if let old = devices[d].files[path] { replaced.insert(old.hash) }
                let text = "\(d)-\(Int(clock))"
                written.insert(text)
                devices[d].files[path] = file(text, at: clock)
            case 5:
                if let old = devices[d].files.removeValue(forKey: path) { replaced.insert(old.hash) }
            default:
                devices[d].sync(&cloud)
            }
        }
        for _ in 0..<4 { for d in devices.indices { devices[d].sync(&cloud) } }
        for device in devices { #expect(device.files == cloud) }
        let left = Set(cloud.values.map(\.hash))
        let lost = written.subtracting(replaced).subtracting(left)
        #expect(lost.isEmpty)
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
