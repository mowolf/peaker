import Foundation

/// The people of the peak book: everyone named as a companion in an entry, offered again for new entries.
public enum Companions {
    /// Everyone in `lists` (the companions of each entry, newest entry first), most frequent first; ties by
    /// the most recent outing. Spellings that differ only in case, accents or spacing count as one person, written
    /// as in their most recent entry.
    public static func known(in lists: [[String]]) -> [String] {
        var count: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        var spelling: [String: String] = [:]
        var order = 0
        for list in lists {
            for name in Set(list.map(clean)).sorted() where !name.isEmpty {
                let key = key(name)
                count[key, default: 0] += 1
                if firstSeen[key] == nil {
                    firstSeen[key] = order
                    spelling[key] = name
                }
                order += 1
            }
        }
        return count.keys.sorted { a, b in
            count[a]! != count[b]! ? count[a]! > count[b]! : firstSeen[a]! < firstSeen[b]!
        }.map { spelling[$0]! }
    }

    /// `known` people whose name contains the search (ignoring case and accents), without those already on
    /// the entry.
    public static func suggestions(_ known: [String], matching query: String, excluding: [String]) -> [String] {
        let taken = Set(excluding.map(key))
        let q = key(query)
        return known.filter { name in
            guard !taken.contains(key(name)) else { return false }
            guard !q.isEmpty else { return true }
            return key(name).contains(q)
        }
    }

    /// Whether `name` is on the list already (same person by `known`'s rules).
    public static func contains(_ list: [String], _ name: String) -> Bool {
        let k = key(name)
        return list.contains { key($0) == k }
    }

    /// Trimmed, with runs of white space as one space.
    public static func clean(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func key(_ name: String) -> String {
        clean(name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
