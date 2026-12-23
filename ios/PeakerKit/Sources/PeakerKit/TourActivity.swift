import Foundation

// A tour's activities with their difficulty: one setting. Stored as `activity: [hike, via-ferrata]` next to
// `difficulty: [SAC T4, Via ferrata B]`; the scale says which activity a grade belongs to.

extension ActivityKind {
    /// As stored in an entry: "ski-tour".
    public var word: String {
        switch self {
        case .viaFerrata: "via-ferrata"
        case .skiTour: "ski-tour"
        default: rawValue
        }
    }

    /// A stored word, or what someone typed ("Skitour", "Klettersteig"); nil if it isn't an activity known here.
    public init?(word: String) {
        let w = word.trimmingCharacters(in: .whitespaces).lowercased()
        let kind = Self.allCases.first { $0.word == w } ?? ActivityKind(w.replacingOccurrences(of: "-", with: " "))
        guard kind != .other else { return nil }
        self = kind
    }

    /// Those to choose from for an entry.
    public static var choices: [ActivityKind] { allCases.filter { $0 != .other } }

    /// The scales its difficulty is given in, the usual one first.
    public var scales: [DifficultyScale] {
        switch self {
        case .hike, .run: [.hiking]
        case .viaFerrata: [.viaFerrata]
        case .mountaineering: [.alpine, .uiaa]
        case .climbing: [.uiaa, .french]
        case .skiTour: [.skiTour]
        case .snowshoe: [.snowshoe]
        case .ride: [.mtb]
        case .walk, .ski, .other: []
        }
    }
}

extension DifficultyScale {
    /// The activity a grade speaks of when the entry names none.
    public var activity: ActivityKind {
        switch self {
        case .hiking: .hike
        case .viaFerrata: .viaFerrata
        case .alpine: .mountaineering
        case .uiaa, .french: .climbing
        case .skiTour: .skiTour
        case .snowshoe: .snowshoe
        case .mtb: .ride
        }
    }
}

extension PeakEntry {
    /// What was done, in the order of the entry. Where it names no activity: what its grades speak of, else the tags
    /// earlier imports gave ("skitour").
    public var activities: [ActivityKind] {
        let named = Self.unique(tour.activity.compactMap(ActivityKind.init(word:)))
        if !named.isEmpty { return named }
        let graded = Self.unique(tour.difficulty.compactMap { Difficulty($0).scale?.activity })
        if !graded.isEmpty { return graded }
        return ActivityKind.choices.filter { kind in kind.tag.map { EntryTags.contains(tags, $0) } ?? false }
    }

    private static func unique(_ kinds: [ActivityKind]) -> [ActivityKind] {
        var seen = Set<ActivityKind>()
        return kinds.filter { seen.insert($0).inserted }
    }

    public struct GradedActivity: Sendable, Equatable {
        public var kind: ActivityKind
        public var grades: [Difficulty]
    }

    /// The activities with their grades, and grades that belong to none (free text).
    public var gradedActivities: (activities: [GradedActivity], others: [Difficulty]) {
        var graded = activities.map { GradedActivity(kind: $0, grades: []) }
        var others: [Difficulty] = []
        for text in tour.difficulty {
            let difficulty = Difficulty(text)
            if let scale = difficulty.scale, let index = Self.index(of: scale, in: graded.map(\.kind)) {
                graded[index].grades.append(difficulty)
            } else {
                others.append(difficulty)
            }
        }
        return (graded, others)
    }

    /// The activity a scale fits best: the one it is the usual scale of.
    private static func index(of scale: DifficultyScale, in kinds: [ActivityKind]) -> Int? {
        kinds.firstIndex { $0.scales.first == scale } ?? kinds.firstIndex { $0.scales.contains(scale) }
    }

    /// Add an activity, or remove it with its grades (and the tag an earlier import gave for it).
    public mutating func setActivity(_ kind: ActivityKind, _ isOn: Bool) {
        let before = activities
        guard before.contains(kind) != isOn else { return }
        // Words that aren't known here stay.
        let unknown = tour.activity.filter { ActivityKind(word: $0) == nil }
        if isOn {
            tour.activity = (before + [kind]).map(\.word) + unknown
        } else {
            let gone = gradedActivities.activities.first { $0.kind == kind }?.grades ?? []
            tour.difficulty.removeAll { gone.contains(Difficulty($0)) }
            tour.activity = before.filter { $0 != kind }.map(\.word) + unknown
            if let tag = kind.tag { tags.removeAll { EntryTags.contains([$0], tag) } }
        }
    }

    /// Add or remove a grade of an activity (which is added with it).
    public mutating func toggleGrade(_ grade: Difficulty, of kind: ActivityKind) {
        if tour.difficulty.contains(where: { Difficulty($0) == grade }) {
            // Named first: without its grade the entry would no longer speak of the activity.
            tour.activity = activities.map(\.word) + tour.activity.filter { ActivityKind(word: $0) == nil }
            tour.difficulty.removeAll { Difficulty($0) == grade }
        } else {
            setActivity(kind, true)
            tour.difficulty.append(grade.text)
        }
    }
}
