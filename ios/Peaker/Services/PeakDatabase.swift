import Foundation
import PeakerKit
import SQLite3

/// Read-only access to the peak databases of installed packs (docs/pack-format.md), and, where a function takes
/// `includeWorld`, the worldwide peaks shipped with the app (`world`).
enum PeakDatabase {
    /// Every named peak of the world (name, position, height), shipped with the app so search and matching tracks
    /// to summits work without downloaded countries. Nil in builds without the file (ios/scripts/fetch-world-peaks.sh).
    /// Not for the view and the map: their peaks come with the terrain of the installed packs.
    static let world: WorldPeaks? = Bundle.main.url(forResource: "WorldPeaks", withExtension: "bin")
        .flatMap { WorldPeaks(url: $0) }

    private static let columns = "p.id, p.name, p.names, p.lat, p.lon, p.ele, p.importance, p.kind, p.wikipedia, p.prominence"

    /// Peaks inside any of the boxes from all databases, de-duplicated by stable ID and by name and place
    /// (`PeakInfo.deduplicated`). One connection per
    /// database for all boxes (`GeoBox.covering` splits areas that cross ±180° into two boxes).
    /// - Parameter limit: only the most important peaks, at most this many per database and box (zoomed-out map).
    /// - Parameter includeWorld: also the worldwide peaks (after the packs', so a pack's copy of a summit wins).
    static func peaks(in databases: [URL], boxes: [GeoBox], limit: Int? = nil, includeWorld: Bool = false) -> [PeakInfo] {
        guard !boxes.isEmpty else { return [] }
        let sql = """
            SELECT \(columns) FROM peaks_rtree r JOIN peaks p ON p.rowid = r.rowid
            WHERE r.min_lat <= ? AND r.max_lat >= ? AND r.min_lon <= ? AND r.max_lon >= ?
            """ + (limit.map { " ORDER BY p.importance DESC LIMIT \($0)" } ?? "")
        var seen = Set<String>()
        var out: [PeakInfo] = []
        for url in databases {
            withStatement(sql, in: url) { stmt in
                for box in boxes {
                    sqlite3_reset(stmt)
                    sqlite3_bind_double(stmt, 1, box.north)
                    sqlite3_bind_double(stmt, 2, box.south)
                    sqlite3_bind_double(stmt, 3, box.east)
                    sqlite3_bind_double(stmt, 4, box.west)
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        if let p = peak(stmt), seen.insert(p.id).inserted { out.append(p) }
                    }
                }
            }
        }
        if includeWorld, let world {
            out += world.peaks(in: boxes).filter { seen.insert($0.id).inserted }
        }
        // The same summit under different IDs (overlapping packs, sources listing it twice): once.
        return PeakInfo.deduplicated(out)
    }

    /// The highest peaks (by elevation) inside a box, highest first, de-duplicated across databases. For
    /// "the country's highest mountain": the caller keeps those inside the country's outline.
    static func highestPeaks(in databases: [URL], box: GeoBox, limit: Int = 30) -> [PeakInfo] {
        let sql = """
            SELECT \(columns) FROM peaks_rtree r JOIN peaks p ON p.rowid = r.rowid
            WHERE r.min_lat <= ? AND r.max_lat >= ? AND r.min_lon <= ? AND r.max_lon >= ? AND p.ele IS NOT NULL
            ORDER BY p.ele DESC LIMIT \(limit)
            """
        var seen = Set<String>()
        var out: [PeakInfo] = []
        for url in databases {
            withStatement(sql, in: url) { stmt in
                sqlite3_bind_double(stmt, 1, box.north)
                sqlite3_bind_double(stmt, 2, box.south)
                sqlite3_bind_double(stmt, 3, box.east)
                sqlite3_bind_double(stmt, 4, box.west)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let p = peak(stmt), seen.insert(p.id).inserted { out.append(p) }
                }
            }
        }
        return PeakInfo.deduplicated(out).sorted { ($0.elevation ?? 0) > ($1.elevation ?? 0) }
    }

    /// Peaks within `radius` metres of a point (boxes are cheap to query; the distance filter is exact).
    static func peaks(near center: GeoCoordinate, radius: Double, in databases: [URL], includeWorld: Bool = false) -> [PeakInfo] {
        let dLat = radius / 111_320
        let dLon = radius / (111_320 * max(0.01, cos(center.latitude * .pi / 180)))
        let box = GeoBox(south: center.latitude - dLat, north: center.latitude + dLat,
                         west: center.longitude - dLon, east: center.longitude + dLon)
        return peaks(in: databases, boxes: [box], includeWorld: includeWorld)
            .filter { Geo.distance(center, $0.coordinate) <= radius }
    }

    /// Peaks by stable ID, also found by an older ID (`peak_aliases`, e.g. the OSM ID of a peak that has a
    /// Wikidata item now). Keyed by the ID asked for. One connection per database for all IDs.
    static func peaks(ids: Set<String>, in databases: [URL], includeWorld: Bool = false) -> [String: PeakInfo] {
        let sql = """
            SELECT \(columns) FROM peaks p
            WHERE p.id = ?1 OR p.id = (SELECT peak_id FROM peak_aliases WHERE alias = ?1) LIMIT 1
            """
        var found: [String: PeakInfo] = [:]
        for url in databases {
            let missing = ids.subtracting(found.keys)
            if missing.isEmpty { break }
            withStatement(sql, in: url) { stmt in
                for id in missing {
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, id, -1, sqliteTransient)
                    if sqlite3_step(stmt) == SQLITE_ROW, let p = peak(stmt) { found[id] = p }
                }
            }
        }
        if includeWorld, let world {
            for id in ids where found[id] == nil {
                if let p = world.peak(id: id) { found[id] = p }
            }
        }
        return found
    }

    /// Peaks whose name (any language, alternate names) matches `query` word by word as prefixes, accents
    /// ignored; most important first, de-duplicated across databases.
    static func search(_ query: String, in databases: [URL], limit: Int = 40, includeWorld: Bool = false) -> [PeakInfo] {
        guard let match = PeakSearch.ftsQuery(query) else { return [] }
        let sql = """
            SELECT \(columns) FROM peaks_fts f JOIN peaks p ON p.rowid = f.rowid
            WHERE peaks_fts MATCH ? ORDER BY p.importance DESC LIMIT ?
            """
        var seen = Set<String>()
        var out: [PeakInfo] = []
        for url in databases {
            withStatement(sql, in: url) { stmt in
                sqlite3_bind_text(stmt, 1, match, -1, sqliteTransient)
                sqlite3_bind_int(stmt, 2, Int32(limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let p = peak(stmt), seen.insert(p.id).inserted { out.append(p) }
                }
            }
        }
        if includeWorld, let world {
            out += world.search(query, limit: limit).filter { seen.insert($0.id).inserted }
            out = PeakInfo.deduplicated(out)  // a summit in a pack and in the world file under different IDs
        }
        return Array(out.sorted { $0.importance > $1.importance }.prefix(limit))
    }

    /// A peak's Wikipedia intros: (language, article title, text). Empty for databases built before the texts
    /// (they have no `peak_texts` table; the query then fails to prepare and returns nothing).
    static func texts(peakID: String, in databases: [URL]) -> [(lang: String, title: String, text: String)] {
        let sql = "SELECT lang, title, text FROM peak_texts WHERE peak_id = ?"
        for url in databases {
            var out: [(lang: String, title: String, text: String)] = []
            withStatement(sql, in: url) { stmt in
                sqlite3_bind_text(stmt, 1, peakID, -1, sqliteTransient)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let l = sqlite3_column_text(stmt, 0), let t = sqlite3_column_text(stmt, 1),
                          let x = sqlite3_column_text(stmt, 2) else { continue }
                    out.append((String(cString: l), String(cString: t), String(cString: x)))
                }
            }
            if !out.isEmpty { return out }
        }
        return []
    }

    // MARK: - SQLite

    /// SQLite copies bound strings (Swift strings are temporary).
    fileprivate static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Rivers and streams of the given tiles (`Waterway`, table `waterways`; databases from before it have none).
    /// Neighbouring packs overlap at the border: per tile the largest blob (the most complete) is used.
    static func waterways(in databases: [URL], tiles: [TileID], kinds: Set<Waterway.Kind>) -> [Waterway] {
        guard !tiles.isEmpty else { return [] }
        let wanted = Set(tiles.map(\.name))
        var best: [String: Data] = [:]
        let list = wanted.sorted().map { "'\($0)'" }.joined(separator: ",")
        for url in databases {
            withStatement("SELECT tile, data FROM waterways WHERE tile IN (\(list))", in: url) { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let c = sqlite3_column_text(stmt, 0), let blob = sqlite3_column_blob(stmt, 1) else { continue }
                    let name = String(cString: c)
                    let count = Int(sqlite3_column_bytes(stmt, 1))
                    if count > best[name]?.count ?? -1 { best[name] = Data(bytes: blob, count: count) }
                }
            }
        }
        return best.flatMap { name, data in
            TileID(name: name).map { Waterway.decode(data, tile: $0, kinds: kinds) } ?? []
        }
    }

    fileprivate static func withStatement(_ sql: String, in url: URL, _ body: (OpaquePointer) -> Void) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        body(stmt)
    }

    /// The current row (selected with `columns`) as a peak.
    private static func peak(_ stmt: OpaquePointer) -> PeakInfo? {
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
        func double(_ i: Int32) -> Double? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i)
        }
        guard let id = text(0), let name = text(1) else { return nil }
        var names: [String: String] = [:]
        if let json = text(2), let data = json.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            names = dict
        }
        return PeakInfo(id: id, name: name, names: names,
                        coordinate: GeoCoordinate(latitude: double(3) ?? 0, longitude: double(4) ?? 0),
                        elevation: double(5), importance: double(6) ?? 0, kind: text(7) ?? "peak",
                        wikipedia: text(8), prominence: double(9))
    }
}

/// A hut or mountain place to eat from the pack data (pipeline `peaks/huts.py`).
struct HutInfo: Sendable, Identifiable, Hashable {
    enum Kind: String, Sendable { case hut, bivouac, restaurant }

    let id: String
    let name: String
    let names: [String: String]
    let coordinate: GeoCoordinate
    let elevation: Double?
    let kind: Kind
    /// Who runs it, e.g. an alpine club section.
    let operatorName: String?
    let website: String?
    let beds: Int?

    func displayName(language: String?) -> String {
        if let language, let n = names[language], !n.isEmpty { return n }
        return name
    }

    var systemImage: String {
        switch kind {
        case .hut: "house.lodge.fill"
        case .bivouac: "tent.fill"
        case .restaurant: "fork.knife"
        }
    }

    /// English, translated on screen.
    var kindName: String {
        switch kind {
        case .hut: "Mountain hut"
        case .bivouac: "Bivouac"
        case .restaurant: "Place to eat"
        }
    }
}

/// Huts of the installed packs (`huts` table; packs built before it have none and simply return nothing).
enum HutDatabase {
    private static let columns = "h.id, h.name, h.names, h.lat, h.lon, h.ele, h.kind, h.operator, h.website, h.beds"

    /// Huts within `radius` metres of `center`, nearest first, de-duplicated across databases.
    static func huts(near center: GeoCoordinate, radius: Double, in databases: [URL], limit: Int = 60) -> [HutInfo] {
        let dLat = radius / 111_320
        let dLon = radius / (111_320 * max(0.01, cos(center.latitude * .pi / 180)))
        let box = GeoBox(south: center.latitude - dLat, north: center.latitude + dLat,
                         west: center.longitude - dLon, east: center.longitude + dLon)
        return Array(huts(in: box, databases: databases).map { ($0, Geo.distance(center, $0.coordinate)) }
            .filter { $0.1 <= radius }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
            .prefix(limit))
    }

    /// The hut with this ID; nil if no installed pack has it.
    static func hut(id: String, in databases: [URL]) -> HutInfo? {
        for url in databases {
            var found: HutInfo?
            PeakDatabase.withStatement("SELECT \(columns) FROM huts h WHERE h.id = ?", in: url) { stmt in
                sqlite3_bind_text(stmt, 1, id, -1, PeakDatabase.sqliteTransient)
                if sqlite3_step(stmt) == SQLITE_ROW { found = hut(stmt) }
            }
            if let found { return found }
        }
        return nil
    }

    /// Huts inside a box, de-duplicated across databases.
    static func huts(in box: GeoBox, databases: [URL]) -> [HutInfo] {
        let sql = """
            SELECT \(columns) FROM huts_rtree r JOIN huts h ON h.rowid = r.rowid
            WHERE r.min_lat <= ? AND r.max_lat >= ? AND r.min_lon <= ? AND r.max_lon >= ?
            """
        var seen = Set<String>()
        var out: [HutInfo] = []
        for url in databases {
            PeakDatabase.withStatement(sql, in: url) { stmt in
                sqlite3_bind_double(stmt, 1, box.north)
                sqlite3_bind_double(stmt, 2, box.south)
                sqlite3_bind_double(stmt, 3, box.east)
                sqlite3_bind_double(stmt, 4, box.west)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let h = hut(stmt), seen.insert(h.id).inserted { out.append(h) }
                }
            }
        }
        return out
    }

    /// Huts whose name matches `query` (word prefixes, accents ignored); nearest to `near` first if given.
    static func search(_ query: String, near: GeoCoordinate?, in databases: [URL], limit: Int = 40) -> [HutInfo] {
        guard let match = PeakSearch.ftsQuery(query) else { return [] }
        let sql = "SELECT \(columns) FROM huts_fts f JOIN huts h ON h.rowid = f.rowid WHERE huts_fts MATCH ? LIMIT 200"
        var seen = Set<String>()
        var out: [HutInfo] = []
        for url in databases {
            PeakDatabase.withStatement(sql, in: url) { stmt in
                sqlite3_bind_text(stmt, 1, match, -1, PeakDatabase.sqliteTransient)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let h = hut(stmt), seen.insert(h.id).inserted { out.append(h) }
                }
            }
        }
        if let near {
            out.sort { Geo.distance(near, $0.coordinate) < Geo.distance(near, $1.coordinate) }
        }
        return Array(out.prefix(limit))
    }

    private static func hut(_ stmt: OpaquePointer) -> HutInfo? {
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
        func double(_ i: Int32) -> Double? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i)
        }
        guard let id = text(0), let name = text(1), let lat = double(3), let lon = double(4) else { return nil }
        var names: [String: String] = [:]
        if let json = text(2), let data = json.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            names = dict
        }
        let beds = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 9))
        return HutInfo(id: id, name: name, names: names, coordinate: GeoCoordinate(latitude: lat, longitude: lon),
                       elevation: double(5), kind: HutInfo.Kind(rawValue: text(6) ?? "") ?? .hut,
                       operatorName: text(7), website: text(8), beds: beds)
    }
}
