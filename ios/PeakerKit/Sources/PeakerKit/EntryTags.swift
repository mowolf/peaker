import Foundation

/// Tags of peak book entries: the user's own labels ("skitour", "sonnenuntergangstour"), also used as groups to
/// filter the peak book by. Stored and shown without "#" (`tags: [skitour, sunset]`); a typed "#" is dropped.
/// Tags that differ only in case or accents are the same tag.
public enum EntryTags {
    /// A typed tag as stored: without leading "#", trimmed, runs of white space as one space; nil when empty.
    public static func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutHash = trimmed.drop { $0 == "#" }
        let tag = Companions.clean(String(withoutHash))
        return tag.isEmpty ? nil : tag
    }

    /// `tags` cleaned, without empty ones and repeats (the first spelling is kept).
    public static func cleaned(_ tags: [String]) -> [String] {
        var out: [String] = []
        for tag in tags.compactMap(clean) where !contains(out, tag) {
            out.append(tag)
        }
        return out
    }

    /// The tag as shown: as stored ("skitour"), in a capsule of its own.
    public static func display(_ tag: String) -> String { tag }

    /// Whether `list` has `tag` (ignoring case and accents).
    public static func contains(_ list: [String], _ tag: String) -> Bool {
        Companions.contains(list, tag)
    }

    /// Every tag in `lists` (the tags of each entry, newest entry first), most used first.
    public static func known(in lists: [[String]]) -> [String] {
        Companions.known(in: lists)
    }

    /// `known` tags that contain the search (ignoring case, accents and a leading "#"), without those excluded.
    public static func suggestions(_ known: [String], matching query: String, excluding: [String]) -> [String] {
        Companions.suggestions(known, matching: clean(query) ?? "", excluding: excluding)
    }
}
