import Foundation

/// Garmin FIT activity files (watches, Garmin Connect and Strava exports): the `record` messages (position, altitude,
/// time) become one track segment, the `session` message's sport the track's `type`.
///
/// FIT is binary: a header, then records that are either *definitions* (the layout of a local message type: global
/// message number, byte order, fields with their sizes) or *data* laid out as the last definition of their local type
/// says. Only the few fields needed here are decoded; everything else is skipped by its size, so unknown messages and
/// developer fields don't matter.
public enum FITParser {
    public enum Failure: Error, Equatable, LocalizedError {
        case notFIT
        case truncated
        case noTrack

        public var errorDescription: String? {
            switch self {
            case .notFIT: "The file isn't a FIT file."
            case .truncated: "The FIT file is cut off."
            case .noTrack: "The FIT file contains no positions (an indoor activity?)."
            }
        }
    }

    /// FIT time stamps count from 1989-12-31 00:00 UTC.
    static let epoch: TimeInterval = 631_065_600

    public static func isFIT(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let s = data.startIndex
        return data[s + 8] == 0x2E && data[s + 9] == 0x46 && data[s + 10] == 0x49 && data[s + 11] == 0x54  // ".FIT"
    }

    public static func parse(_ data: Data) throws -> Track {
        let bytes = [UInt8](data)
        guard isFIT(data) else { throw Failure.notFIT }
        var points: [Track.Point] = []
        var sport: Int?
        var subSport: Int?
        var offset = 0
        // Several FIT files may be chained one after the other.
        while offset + 12 <= bytes.count {
            let headerSize = Int(bytes[offset])
            guard headerSize >= 12, offset + headerSize <= bytes.count,
                  bytes[offset + 8] == 0x2E, bytes[offset + 9] == 0x46 else { break }
            let dataSize = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8 | Int(bytes[offset + 6]) << 16
                | Int(bytes[offset + 7]) << 24
            let start = offset + headerSize
            // A size of 0: written while recording and never filled in; the records run to the end (CRC).
            let end = dataSize == 0 ? max(start, bytes.count - 2) : min(bytes.count, start + dataSize)
            do {
                try parseRecords(bytes, from: start, to: end, points: &points, sport: &sport, subSport: &subSport)
            } catch Failure.truncated where !points.isEmpty {
                break  // the watch's battery ran out, or the file is cut off: what is there counts
            }
            offset = dataSize == 0 ? bytes.count : start + dataSize + 2  // CRC
        }
        guard !points.isEmpty else { throw Failure.noTrack }
        return Track(type: sport.map { sportName($0, sub: subSport) }, segments: [points])
    }

    private struct Field {
        var number: UInt8
        var size: Int
    }

    private struct Definition {
        var global: Int
        var bigEndian: Bool
        var fields: [Field]
        /// Bytes of developer fields after the normal ones (skipped).
        var developerSize: Int
    }

    private static func parseRecords(_ b: [UInt8], from start: Int, to end: Int, points: inout [Track.Point],
                                     sport: inout Int?, subSport: inout Int?) throws {
        var definitions: [Int: Definition] = [:]
        var i = start
        var lastTimestamp: UInt32?
        while i < end {
            let header = b[i]
            i += 1
            if header & 0x80 != 0 {
                // Compressed time stamp header: a data message with a 5-bit time offset.
                let local = Int((header >> 5) & 0x03)
                let offset = UInt32(header & 0x1F)
                var timestamp: UInt32?
                if let last = lastTimestamp {
                    var t = (last & ~UInt32(0x1F)) + offset
                    if offset < (last & 0x1F) { t &+= 0x20 }
                    timestamp = t
                    lastTimestamp = t
                }
                guard let def = definitions[local] else { throw Failure.truncated }
                try readData(b, at: &i, end: end, def, timestamp: timestamp, lastTimestamp: &lastTimestamp,
                             points: &points, sport: &sport, subSport: &subSport)
            } else if header & 0x40 != 0 {
                // Definition message.
                let local = Int(header & 0x0F)
                let hasDeveloperFields = header & 0x20 != 0
                guard i + 5 <= end else { throw Failure.truncated }
                let bigEndian = b[i + 1] == 1
                let global = bigEndian ? Int(b[i + 2]) << 8 | Int(b[i + 3]) : Int(b[i + 2]) | Int(b[i + 3]) << 8
                let count = Int(b[i + 4])
                i += 5
                guard i + 3 * count <= end else { throw Failure.truncated }
                var fields: [Field] = []
                for f in 0..<count {
                    fields.append(Field(number: b[i + 3 * f], size: Int(b[i + 3 * f + 1])))
                }
                i += 3 * count
                var developerSize = 0
                if hasDeveloperFields {
                    guard i < end else { throw Failure.truncated }
                    let devCount = Int(b[i])
                    i += 1
                    guard i + 3 * devCount <= end else { throw Failure.truncated }
                    for f in 0..<devCount { developerSize += Int(b[i + 3 * f + 1]) }
                    i += 3 * devCount
                }
                definitions[local] = Definition(global: global, bigEndian: bigEndian, fields: fields,
                                                developerSize: developerSize)
            } else {
                let local = Int(header & 0x0F)
                guard let def = definitions[local] else { throw Failure.truncated }
                try readData(b, at: &i, end: end, def, timestamp: nil, lastTimestamp: &lastTimestamp,
                             points: &points, sport: &sport, subSport: &subSport)
            }
        }
    }

    private static func readData(_ b: [UInt8], at i: inout Int, end: Int, _ def: Definition, timestamp: UInt32?,
                                 lastTimestamp: inout UInt32?, points: inout [Track.Point],
                                 sport: inout Int?, subSport: inout Int?) throws {
        let size = def.fields.reduce(0) { $0 + $1.size } + def.developerSize
        guard i + size <= end else { throw Failure.truncated }
        defer { i += size }
        // Only records (20) and sessions (18) are read.
        guard def.global == 20 || def.global == 18 else {
            // Other messages may still carry the time stamp the compressed headers count from.
            var o = i
            for field in def.fields {
                if field.number == 253, field.size == 4 {
                    let value = uint(b, o, 4, def.bigEndian)
                    if value != 0xFFFF_FFFF { lastTimestamp = UInt32(truncatingIfNeeded: value) }
                }
                o += field.size
            }
            return
        }
        var lat: Int32?, lon: Int32?
        var altitude: Double?, enhancedAltitude: Double?
        var time = timestamp
        var o = i
        for field in def.fields {
            let value = uint(b, o, field.size, def.bigEndian)
            switch (def.global, field.number, field.size) {
            case (_, 253, 4):
                if value != 0xFFFF_FFFF {
                    time = UInt32(truncatingIfNeeded: value)
                    lastTimestamp = time
                }
            case (20, 0, 4) where value != 0x7FFF_FFFF: lat = Int32(bitPattern: UInt32(truncatingIfNeeded: value))
            case (20, 1, 4) where value != 0x7FFF_FFFF: lon = Int32(bitPattern: UInt32(truncatingIfNeeded: value))
            case (20, 2, 2) where value != 0xFFFF: altitude = Double(value) / 5 - 500
            case (20, 78, 4) where value != 0xFFFF_FFFF: enhancedAltitude = Double(value) / 5 - 500
            case (18, 5, 1) where value != 0xFF: sport = Int(value)
            case (18, 6, 1) where value != 0xFF: subSport = Int(value)
            default: break
            }
            o += field.size
        }
        guard def.global == 20, let lat, let lon else { return }
        let degrees = 180.0 / 2_147_483_648.0  // semicircles
        let coordinate = GeoCoordinate(latitude: Double(lat) * degrees, longitude: Double(lon) * degrees)
        guard (-90...90).contains(coordinate.latitude), (-180...180).contains(coordinate.longitude) else { return }
        points.append(Track.Point(coordinate: coordinate, elevation: enhancedAltitude ?? altitude,
                                  time: time.map { Date(timeIntervalSince1970: epoch + Double($0)) }))
    }

    /// Unsigned value of `size` bytes (up to 8; larger fields are arrays or strings and not needed).
    private static func uint(_ b: [UInt8], _ o: Int, _ size: Int, _ bigEndian: Bool) -> UInt64 {
        guard size <= 8 else { return 0 }
        var v: UInt64 = 0
        for k in 0..<size {
            let byte = UInt64(b[o + (bigEndian ? k : size - 1 - k)])
            v = v << 8 | byte
        }
        return v
    }

    /// The FIT `sport` (and a few telling `sub_sport`s) as a word `ActivityKind` understands.
    static func sportName(_ sport: Int, sub: Int?) -> String {
        switch sport {
        case 1: return sub == 3 ? "trail running" : "running"
        case 2: return "cycling"
        case 11: return "walking"
        case 12: return sub == 37 ? "backcountry skiing" : "cross country skiing"
        case 13: return sub == 37 ? "backcountry skiing" : "alpine skiing"
        case 14: return "snowboarding"
        case 16: return "mountaineering"
        case 17: return "hiking"
        case 21: return "e-biking"
        case 31: return "rock climbing"
        case 35: return "snowshoeing"
        default: return "fit sport \(sport)"
        }
    }
}
