import Foundation

/// The Markdown the peak book editor understands: block structure for the preview, and the toolbar's edits.
/// Inline formatting (bold, italics, links) is left to `AttributedString(markdown:)` per block.
public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// One item; `marker` is "•" for bullets or "1." etc. for numbered lists.
    case listItem(marker: String, text: String)
    case quote(String)
    case rule
}

public enum Markdown {
    /// Split text into blocks. Consecutive plain lines form one paragraph; blank lines separate blocks.
    public static func blocks(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let heading = heading(line) {
                flush(); blocks.append(heading)
            } else if ["---", "***", "___"].contains(line.replacingOccurrences(of: " ", with: "")) {
                flush(); blocks.append(.rule)
            } else if let item = bullet(line) {
                flush(); blocks.append(.listItem(marker: "•", text: item))
            } else if let (number, item) = numbered(line) {
                flush(); blocks.append(.listItem(marker: "\(number).", text: item))
            } else if line.hasPrefix(">") {
                flush(); blocks.append(.quote(line.dropFirst().trimmingCharacters(in: .whitespaces)))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        return .heading(level: hashes, text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func bullet(_ line: String) -> String? {
        for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ "] where line.hasPrefix(marker) {
            let text = String(line.dropFirst(marker.count))
            return marker.contains("[x]") ? "✓ " + text : marker.contains("[ ]") ? "○ " + text : text
        }
        return nil
    }

    private static func numbered(_ line: String) -> (Int, String)? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3, let n = Int(digits) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (n, String(rest.dropFirst(2)))
    }

    // MARK: - Editing

    /// Text and selection (character offsets) after an edit.
    public struct Edit: Sendable, Equatable {
        public var text: String
        public var selection: Range<Int>
    }

    /// Wrap the selection in `marker` (e.g. "**" for bold), or unwrap it if it already is. With nothing
    /// selected the markers are inserted with the cursor between them.
    public static func toggleWrap(_ text: String, selection: Range<Int>, marker: String) -> Edit {
        var chars = Array(text)
        let range = clamp(selection, chars.count)
        let m = Array(marker)
        let before = range.lowerBound >= m.count ? Array(chars[(range.lowerBound - m.count)..<range.lowerBound]) : []
        let after = range.upperBound + m.count <= chars.count ? Array(chars[range.upperBound..<(range.upperBound + m.count)]) : []
        if before == m && after == m {
            chars.removeSubrange(range.upperBound..<(range.upperBound + m.count))
            chars.removeSubrange((range.lowerBound - m.count)..<range.lowerBound)
            return Edit(text: String(chars), selection: (range.lowerBound - m.count)..<(range.upperBound - m.count))
        }
        chars.insert(contentsOf: m, at: range.upperBound)
        chars.insert(contentsOf: m, at: range.lowerBound)
        return Edit(text: String(chars), selection: (range.lowerBound + m.count)..<(range.upperBound + m.count))
    }

    /// Put `prefix` (e.g. "# " or "- ") at the start of every line the selection touches, or remove it if all of
    /// them have it. Another heading level is replaced rather than stacked ("## " → "# "), and so is another kind
    /// of list ("- " → "- [ ] "). Numbered lists ("1. ") count up line by line.
    public static func toggleLinePrefix(_ text: String, selection: Range<Int>, prefix: String) -> Edit {
        var chars = Array(text)
        let range = clamp(selection, chars.count)
        let starts = lineStarts(chars, range)
        let isHeading = prefix.hasPrefix("#")
        let listKind = listMarker(Array(prefix), at: 0)?.kind
        func existing(_ start: Int) -> (length: Int, matches: Bool) {
            if isHeading {
                let n = headingLength(chars, at: start)
                return (n, n == prefix.count && Array(chars[start..<(start + n)]) == Array(prefix))
            }
            if let listKind {
                let marker = listMarker(chars, at: start)
                return (marker?.length ?? 0, marker?.kind == listKind)
            }
            let p = Array(prefix)
            let has = start + p.count <= chars.count && Array(chars[start..<(start + p.count)]) == p
            return (has ? p.count : 0, has)
        }
        let removing = starts.allSatisfy { existing($0).matches }
        var lower = range.lowerBound, upper = range.upperBound
        for (i, start) in starts.enumerated().reversed() {
            let n = existing(start).length
            chars.removeSubrange(start..<(start + n))
            let p = removing ? [] : Array(listKind == .number ? "\(i + 1). " : prefix)
            chars.insert(contentsOf: p, at: start)
            let delta = p.count - n
            if start <= lower { lower = max(start, lower + delta) }
            if start <= upper { upper = max(start, upper + delta) }
        }
        return Edit(text: String(chars), selection: lower..<max(lower, upper))
    }

    /// Remove the heading marks ("# ", "## ", …) of the lines the selection touches: back to body text.
    public static func clearHeading(_ text: String, selection: Range<Int>) -> Edit {
        var chars = Array(text)
        let range = clamp(selection, chars.count)
        var lower = range.lowerBound, upper = range.upperBound
        for start in lineStarts(chars, range).reversed() {
            let n = headingLength(chars, at: start)
            guard n > 0 else { continue }
            chars.removeSubrange(start..<(start + n))
            if start < lower { lower = max(start, lower - n) }
            if start < upper { upper = max(start, upper - n) }
        }
        return Edit(text: String(chars), selection: lower..<max(lower, upper))
    }

    /// Start of each line the selection touches (a selection ending at the start of a line doesn't touch it).
    private static func lineStarts(_ chars: [Character], _ range: Range<Int>) -> [Int] {
        var i = range.lowerBound
        while i > 0 && chars[i - 1] != "\n" { i -= 1 }
        var starts = [i]
        for j in range.lowerBound..<max(range.lowerBound, range.upperBound) where chars[j] == "\n" && j + 1 < chars.count {
            if j + 1 < range.upperBound { starts.append(j + 1) }
        }
        return starts
    }

    /// Length of "#… " at `start` (0: not a heading).
    private static func headingLength(_ chars: [Character], at start: Int) -> Int {
        let hashes = chars[start...].prefix { $0 == "#" }.count
        return hashes > 0 && start + hashes < chars.count && chars[start + hashes] == " " ? hashes + 1 : 0
    }

    private enum ListKind { case bullet, check, number }

    /// The list marker at `start`: "- ", "* ", "+ ", "- [ ] ", "- [x] ", "12. ", "3) ".
    private static func listMarker(_ chars: [Character], at start: Int) -> (kind: ListKind, length: Int)? {
        func has(_ s: String, at i: Int) -> Bool {
            let p = Array(s)
            return i + p.count <= chars.count && Array(chars[i..<(i + p.count)]) == p
        }
        if ["- ", "* ", "+ "].contains(where: { has($0, at: start) }) {
            return ["[ ] ", "[x] ", "[X] "].contains(where: { has($0, at: start + 2) }) ? (.check, 6) : (.bullet, 2)
        }
        let digits = chars[start...].prefix { $0.isASCII && $0.isNumber }.count
        if (1...3).contains(digits), has(". ", at: start + digits) || has(") ", at: start + digits) {
            return (.number, digits + 2)
        }
        return nil
    }

    private static func clamp(_ r: Range<Int>, _ count: Int) -> Range<Int> {
        let lower = min(max(0, r.lowerBound), count)
        return lower..<min(max(lower, r.upperBound), count)
    }
}
