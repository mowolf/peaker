import Foundation

// The tour log fields of a peak book entry (docs/tour-log-plan.md, phase 1): weather, temperature, ascent, descent,
// distance, times, huts, difficulty, track. Everything optional; fixed words are stored in English and translated
// on screen.

extension PeakEntry {
    /// What a tour log records besides the peaks. All optional: nil / empty means "not recorded", not zero.
    public struct Tour: Sendable, Equatable {
        /// `WeatherCondition` keywords in the order the day went ("sunny", "thunderstorm"); unknown words are kept.
        public var weather: [String] = []
        /// °C; a single value is a range with min == max.
        public var temperature: ClosedRange<Double>?
        /// Metres.
        public var ascent: Double?
        public var descent: Double?
        /// Kilometres.
        public var distance: Double?
        /// Minutes, start to finish.
        public var time: Int?
        /// Minutes actually moving (from a track, or typed in).
        public var movingTime: Int?
        /// Huts and places to eat; same shape as peaks (id/name/elevation/coordinate), typed names have no id.
        public var huts: [Peak] = []
        /// Grades as written: "SAC T4", "Via ferrata B", or free text ("easy"); see `Difficulty`.
        public var difficulty: [String] = []
        /// What was done: `ActivityKind` words ("hike", "ski-tour"); unknown words are kept. See `PeakEntry.activities`.
        public var activity: [String] = []
        /// How hard it felt, 1 to 9 (see `Effort`).
        public var effort: Int?
        /// Track file, relative to the peak book folder ("Tracks/2026-08-14 Matterhorn.gpx").
        public var track: String?

        public init(weather: [String] = [], temperature: ClosedRange<Double>? = nil, ascent: Double? = nil,
                    descent: Double? = nil, distance: Double? = nil, time: Int? = nil, movingTime: Int? = nil,
                    huts: [Peak] = [], difficulty: [String] = [], activity: [String] = [], effort: Int? = nil,
                    track: String? = nil) {
            self.weather = weather; self.temperature = temperature; self.ascent = ascent; self.descent = descent
            self.distance = distance; self.time = time; self.movingTime = movingTime; self.huts = huts
            self.difficulty = difficulty; self.activity = activity; self.effort = effort; self.track = track
        }

        public var isEmpty: Bool { self == Tour() }
    }
}

// MARK: - Weather

/// Weather of a tour day, picked by hand. The keyword is what the file stores.
public enum WeatherCondition: String, Sendable, CaseIterable, Identifiable {
    case sunny
    case mostlySunny = "mostly-sunny"
    case partlyCloudy = "partly-cloudy"
    case cloudy, fog, showers, rain, thunderstorm, snow, wind, hot, cold

    public var id: String { rawValue }

    public var emoji: String {
        switch self {
        case .sunny: "☀️"
        case .mostlySunny: "🌤️"
        case .partlyCloudy: "⛅"
        case .cloudy: "☁️"
        case .fog: "🌫️"
        case .showers: "🌦️"
        case .rain: "🌧️"
        case .thunderstorm: "⛈️"
        case .snow: "🌨️"
        case .wind: "💨"
        case .hot: "🥵"
        case .cold: "🥶"
        }
    }

    /// English name (the app translates it on screen).
    public var name: String {
        switch self {
        case .sunny: "Sunny"
        case .mostlySunny: "Mostly sunny"
        case .partlyCloudy: "Partly cloudy"
        case .cloudy: "Cloudy"
        case .fog: "Fog"
        case .showers: "Showers"
        case .rain: "Rain"
        case .thunderstorm: "Thunderstorm"
        case .snow: "Snow"
        case .wind: "Windy"
        case .hot: "Hot"
        case .cold: "Cold"
        }
    }

    /// A stored word: the keyword in any case or spelling ("Mostly sunny", "mostly_sunny"), or its emoji.
    public init?(word: String) {
        let w = word.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "_", with: "-")
        let bare = { (s: String) in s.replacingOccurrences(of: "\u{FE0F}", with: "") }  // emoji with/without VS16
        let found = Self.allCases.first { $0.rawValue == w || $0.name.lowercased().replacingOccurrences(of: " ", with: "-") == w }
            ?? Self.allCases.first { bare($0.emoji) == bare(word.trimmingCharacters(in: .whitespaces)) }
        guard let found else { return nil }
        self = found
    }
}

// MARK: - Effort

/// How hard a tour felt to the user, 1 to 9 in three groups of three (unlike `Difficulty`, which grades the route).
public enum Effort {
    public static let range = 1...9

    public enum Level: Sendable, CaseIterable {
        case easy, medium, hard

        public var range: ClosedRange<Int> {
            switch self {
            case .easy: 1...3
            case .medium: 4...6
            case .hard: 7...9
            }
        }
    }

    public static func level(of value: Int) -> Level? { Level.allCases.first { $0.range.contains(value) } }

    public static func clamped(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }
}

// MARK: - Difficulty

/// The common difficulty scales of the Alps. A grade is stored as "<scale prefix> <grade>" ("SAC T4",
/// "Via ferrata B") so it can't be misread; free text is kept as written.
public enum DifficultyScale: String, Sendable, CaseIterable, Identifiable {
    case hiking, viaFerrata, alpine, uiaa, french, skiTour, snowshoe, mtb

    public var id: String { rawValue }

    /// Written before the grade in the file.
    public var prefix: String {
        switch self {
        case .hiking: "SAC"
        case .viaFerrata: "Via ferrata"
        case .alpine: "Alpine"
        case .uiaa: "UIAA"
        case .french: "French"
        case .skiTour: "Ski tour"
        case .snowshoe: "Snowshoe"
        case .mtb: "MTB"
        }
    }

    /// English name for the picker.
    public var name: String {
        switch self {
        case .hiking: "Hiking (SAC)"
        case .viaFerrata: "Via ferrata"
        case .alpine: "Alpine (overall)"
        case .uiaa: "Climbing (UIAA)"
        case .french: "Climbing (French)"
        case .skiTour: "Ski touring (SAC)"
        case .snowshoe: "Snowshoe"
        case .mtb: "Mountain bike"
        }
    }

    /// Grades, easiest first.
    public var grades: [String] {
        switch self {
        case .hiking: (1...6).map { "T\($0)" }
        case .viaFerrata: ["A", "A/B", "B", "B/C", "C", "C/D", "D", "D/E", "E", "F"]
        case .alpine: ["F", "F+"] + ["PD", "AD", "D", "TD"].flatMap { ["\($0)-", $0, "\($0)+"] } + ["ED"]
        case .uiaa:
            ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI", "XII"].flatMap { n in
                n == "I" ? ["I", "I+"] : ["\(n)-", n, "\(n)+"]
            }
        case .french:
            ["3", "4a", "4b", "4c"] + (5...9).flatMap { n in
                ["a", "b", "c"].flatMap { l in n >= 6 ? ["\(n)\(l)", "\(n)\(l)+"] : ["\(n)\(l)"] }
            }
        case .skiTour: ["L"] + ["WS", "ZS", "S"].flatMap { ["\($0)-", $0, "\($0)+"] } + ["SS", "AS", "EX"]
        case .snowshoe: (1...6).map { "WT\($0)" }
        case .mtb: (0...5).map { "S\($0)" }
        }
    }
}

public struct Difficulty: Sendable, Equatable {
    /// Nil for free text.
    public var scale: DifficultyScale?
    /// The grade ("T4") or the free text.
    public var grade: String

    public init(scale: DifficultyScale?, grade: String) {
        self.scale = scale
        self.grade = grade
    }

    /// Read a stored grade: "SAC T4", "via ferrata b", or an unambiguous bare grade ("T4", "WT3"); else free text.
    public init(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        for entry in Self.table where lower.hasPrefix(entry.prefix) {
            let rest = lower.dropFirst(entry.prefix.count).trimmingCharacters(in: .whitespaces)
            if let grade = entry.grades[rest] {
                self.init(scale: entry.scale, grade: grade)
                return
            }
        }
        for entry in Self.table where entry.scale == .hiking || entry.scale == .snowshoe {
            if let grade = entry.grades[lower] {
                self.init(scale: entry.scale, grade: grade)
                return
            }
        }
        self.init(scale: nil, grade: t)
    }

    /// The scales by their lowercased prefix (longest first), with their grades by the lowercased one. Made once: the
    /// peak book reads the grades of every entry each time it filters.
    private static let table: [(scale: DifficultyScale, prefix: String, grades: [String: String])] =
        DifficultyScale.allCases.sorted { $0.prefix.count > $1.prefix.count }.map { scale in
            (scale, scale.prefix.lowercased() + " ",
             Dictionary(scale.grades.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first }))
        }

    /// As stored in the file.
    public var text: String { scale.map { "\($0.prefix) \(grade)" } ?? grade }
}

// MARK: - Values

/// Lenient reading and plain writing of the tour values, as people type them in a text editor.
public enum TourValues {
    /// Metres: `1400`, `1400 m`, `1'400`, `1’400`, `1.400` / `1,400` (thousands), `1400.5`.
    public static func metres(_ text: String) -> Double? {
        var t = text.trimmingCharacters(in: .whitespaces)
        for sep in ["'", "’", "\u{202F}", "\u{00A0}"] { t = t.replacingOccurrences(of: sep, with: "") }
        if t.range(of: #"^\d{1,3}([.,]\d{3})+(\D|$)"#, options: .regularExpression) != nil {
            t = t.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "")
        }
        return leadingNumber(t)
    }

    /// Kilometres: `14.2`, `14,2 km`; `850 m` → 0.85.
    public static func kilometres(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let n = leadingNumber(t) else { return nil }
        let unit = t.drop { $0.isNumber || $0 == "." || $0 == "," || $0 == "-" || $0 == "+" }.trimmingCharacters(in: .whitespaces)
        return unit.hasPrefix("m") && !unit.hasPrefix("mi") ? n / 1000 : n
    }

    /// Minutes: `6:30`, `6h30`, `6 h 30 min`, `6h`, `6.5 h`, `6,5h`, `390 min`, `45min`.
    public static func minutes(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        if let m = t.firstMatch(of: /^(\d+):(\d{1,2})(?::\d{1,2})?$/) {
            guard let h = Int(m.1), h < 100_000, let min = Int(m.2), min < 60 else { return nil }
            return h * 60 + min
        }
        if let m = t.firstMatch(of: /^(\d+(?:\.\d+)?)\s*(?:h|std|hours?)\s*(?:(\d{1,2})\s*(?:m|min|minutes?)?)?$/) {
            guard let h = Double(m.1), h < 100_000 else { return nil }
            let extra = m.2.flatMap { Int($0) } ?? 0
            return Int((h * 60).rounded()) + extra
        }
        if let m = t.firstMatch(of: /^(\d+)\s*(?:m|min|minutes?)$/) { return Int(m.1) }
        return nil
    }

    /// °C: `12`, `12 °C`, `-3`, `2-14`, `2–14 °C`, `-5 to 3`, `2..14`; a flow list `[2, 14]` is read by the caller.
    public static func temperature(_ text: String) -> ClosedRange<Double>? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let m = t.firstMatch(of: /^([-−]?\d+(?:\.\d+)?)\s*(?:°\s*c?)?\s*(?:(?:–|—|\.\.|-|to|bis)\s*([-−]?\d+(?:\.\d+)?))?\s*(?:°\s*c?)?$/.ignoresCase())
        else { return nil }
        func value(_ s: Substring) -> Double? { Double(s.replacingOccurrences(of: "−", with: "-")) }
        guard let a = value(m.1) else { return nil }
        let b = m.2.flatMap(value) ?? a
        return min(a, b)...max(a, b)
    }

    /// 390 → "6:30".
    public static func formatMinutes(_ minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// 14.20 → "14.2", 1400 → "1400" (no trailing zeros, at most `decimals`).
    public static func plain(_ value: Double, decimals: Int) -> String {
        var s = String(format: "%.\(decimals)f", value)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    private static func leadingNumber(_ text: String) -> Double? {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
        let prefix = normalized.prefix { $0.isNumber || $0 == "." || $0 == "-" || $0 == "+" }
        return Double(prefix)
    }
}
