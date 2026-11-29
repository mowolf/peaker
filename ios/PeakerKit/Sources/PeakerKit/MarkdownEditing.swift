import Foundation

/// A stretch of the editor's text to style, in UTF-16 offsets (`NSRange`, as UIKit text views count).
public struct MarkdownSpan: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A whole heading line, level 1–6.
        case heading(Int)
        /// Markdown syntax shown dimmed: `#`, `**`, `>`, …
        case syntax
        case bold, italic, strikethrough, code
        /// "- ", "1. " of a list item.
        case listMarker
        /// "[ ]" / "[x]" of a checklist item.
        case checkbox(checked: Bool)
        /// The text of a ticked checklist item.
        case done
        case quote
        case rule
    }

    public var kind: Kind
    public var range: NSRange

    public init(_ kind: Kind, _ range: NSRange) {
        self.kind = kind
        self.range = range
    }
}

/// Live styling and editing helpers for the notes editor. The text stays plain Markdown; the editor only
/// shows it formatted (headings large, bold bold, markers dimmed) and helps typing lists and checklists.
public enum MarkdownEditing {
    /// A replacement in the text: `range` (UTF-16) becomes `text`; the cursor goes to `cursor` afterwards.
    public struct Change: Sendable, Equatable {
        public var range: NSRange
        public var text: String
        public var cursor: Int

        public init(range: NSRange, text: String, cursor: Int) {
            self.range = range
            self.text = text
            self.cursor = cursor
        }
    }

    // MARK: - Styling

    public static func spans(_ text: String) -> [MarkdownSpan] {
        let ns = text as NSString
        var spans: [MarkdownSpan] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) {
            _, lineRange, _, _ in
            spans += lineSpans(ns, line: lineRange)
        }
        return spans
    }

    private static func lineSpans(_ ns: NSString, line: NSRange) -> [MarkdownSpan] {
        let lineText = ns.substring(with: line)
        let base = line.location
        func range(_ r: NSRange) -> NSRange { NSRange(location: base + r.location, length: r.length) }
        var spans: [MarkdownSpan] = []
        var inlineStart = 0

        if let m = Regex.rule.firstMatch(in: lineText, range: NSRange(location: 0, length: line.length)) {
            return [MarkdownSpan(.rule, range(m.range))]
        }
        if let m = Regex.heading.firstMatch(in: lineText, range: NSRange(location: 0, length: line.length)) {
            let level = m.range(at: 1).length
            spans.append(MarkdownSpan(.heading(level), line))
            spans.append(MarkdownSpan(.syntax, range(m.range)))
            inlineStart = m.range.length
        } else if let m = Regex.checklist.firstMatch(in: lineText, range: NSRange(location: 0, length: line.length)) {
            let box = m.range(at: 2)
            let checked = (lineText as NSString).substring(with: box).lowercased() == "[x]"
            spans.append(MarkdownSpan(.listMarker, range(m.range(at: 1))))
            spans.append(MarkdownSpan(.checkbox(checked: checked), range(box)))
            if checked, m.range.length < line.length {
                spans.append(MarkdownSpan(.done, NSRange(location: base + m.range.length, length: line.length - m.range.length)))
            }
            inlineStart = m.range.length
        } else if let m = Regex.listItem.firstMatch(in: lineText, range: NSRange(location: 0, length: line.length)) {
            spans.append(MarkdownSpan(.listMarker, range(m.range(at: 1))))
            inlineStart = m.range.length
        } else if let m = Regex.quote.firstMatch(in: lineText, range: NSRange(location: 0, length: line.length)) {
            spans.append(MarkdownSpan(.quote, line))
            spans.append(MarkdownSpan(.syntax, range(m.range)))
            inlineStart = m.range.length
        }

        let rest = NSRange(location: inlineStart, length: line.length - inlineStart)
        for (regex, kind, marker) in [(Regex.code, MarkdownSpan.Kind.code, 1), (Regex.bold, .bold, 2),
                                      (Regex.strike, .strikethrough, 2), (Regex.italicStar, .italic, 1),
                                      (Regex.italicUnderscore, .italic, 1)] {
            for m in regex.matches(in: lineText, range: rest) {
                let whole = m.range
                spans.append(MarkdownSpan(kind, range(whole)))
                spans.append(MarkdownSpan(.syntax, range(NSRange(location: whole.location, length: marker))))
                spans.append(MarkdownSpan(.syntax, range(NSRange(location: whole.upperBound - marker, length: marker))))
            }
        }
        return spans
    }

    private enum Regex {
        // Force-tried: the patterns are constants.
        static let heading = try! NSRegularExpression(pattern: "^(#{1,6}) +")
        static let checklist = try! NSRegularExpression(pattern: "^\\s*([-*+] )(\\[[ xX]\\]) ?")
        static let listItem = try! NSRegularExpression(pattern: "^\\s*([-*+] |\\d{1,3}[.)] )")
        static let quote = try! NSRegularExpression(pattern: "^> ?")
        static let rule = try! NSRegularExpression(pattern: "^ *([-*_])( *\\1){2,} *$")
        static let bold = try! NSRegularExpression(pattern: "\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*")
        static let strike = try! NSRegularExpression(pattern: "~~(?=\\S)(.+?)(?<=\\S)~~")
        static let italicStar = try! NSRegularExpression(pattern: "(?<![*\\w])\\*(?=[^\\s*])(.+?)(?<=[^\\s*])\\*(?![*\\w])")
        static let italicUnderscore = try! NSRegularExpression(pattern: "(?<![_\\w])_(?=\\S)(.+?)(?<=\\S)_(?![_\\w])")
        static let code = try! NSRegularExpression(pattern: "`[^`\\n]+`")
        /// Prefix that a new line continues: indent + bullet, checkbox, number or quote.
        static let continued = try! NSRegularExpression(pattern: "^(\\s*)(?:([-*+]) \\[[ xX]\\] |([-*+]) |(\\d{1,3})([.)]) |(> ?))")
    }

    // MARK: - Typing

    /// Return typed at `location` (UTF-16; nothing selected). In a list, the next line gets the next marker
    /// ("- ", "2. ", an empty checkbox, "> "); on an empty item the marker is removed instead, ending the list.
    /// Nil: an ordinary line break.
    public static func returnPressed(_ text: String, at location: Int) -> Change? {
        let ns = text as NSString
        guard location <= ns.length else { return nil }
        let lineStart = ns.lineRange(for: NSRange(location: location, length: 0)).location
        var lineEnd = lineStart
        while lineEnd < ns.length, ns.character(at: lineEnd) != 10 { lineEnd += 1 }
        let line = ns.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
        let lineNS = line as NSString
        guard let m = Regex.continued.firstMatch(in: line, range: NSRange(location: 0, length: lineNS.length)),
              location >= lineStart + m.range.length else { return nil }
        let content = lineNS.substring(from: m.range.length).trimmingCharacters(in: .whitespaces)
        if content.isEmpty {
            // Empty item: end the list (the line becomes empty, no new line).
            return Change(range: NSRange(location: lineStart, length: m.range.length), text: "", cursor: lineStart)
        }
        let indent = lineNS.substring(with: m.range(at: 1))
        func group(_ i: Int) -> String? {
            m.range(at: i).location == NSNotFound ? nil : lineNS.substring(with: m.range(at: i))
        }
        let marker: String
        if let bullet = group(2) {
            marker = "\(bullet) [ ] "
        } else if let bullet = group(3) {
            marker = "\(bullet) "
        } else if let number = group(4).flatMap(Int.init), let separator = group(5) {
            marker = "\(number + 1)\(separator) "
        } else {
            marker = "> "
        }
        let insert = "\n" + indent + marker
        return Change(range: NSRange(location: location, length: 0), text: insert,
                      cursor: location + (insert as NSString).length)
    }

    /// Tick or untick the checkbox of the checklist line at `location` (UTF-16), if `location` is on its marker
    /// ("- [ ] "). The cursor stays where it was.
    public static func toggleCheckbox(_ text: String, at location: Int) -> Change? {
        let ns = text as NSString
        guard location <= ns.length else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
        let line = ns.substring(with: lineRange)
        guard let m = Regex.checklist.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)),
              location - lineRange.location <= m.range.length else { return nil }
        let box = m.range(at: 2)
        let mark = NSRange(location: lineRange.location + box.location + 1, length: 1)
        let checked = ns.substring(with: mark).lowercased() == "x"
        return Change(range: mark, text: checked ? " " : "x", cursor: location)
    }

    // MARK: - Applying edits

    /// The smallest single replacement that turns `old` into `new` (UTF-16), so an edit made on the whole
    /// text can go through the text view's own editing (undo, no jump).
    public static func difference(from old: String, to new: String) -> (range: NSRange, text: String) {
        let a = old as NSString, b = new as NSString
        var prefix = 0
        while prefix < a.length, prefix < b.length, a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < a.length - prefix, suffix < b.length - prefix,
              a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix) { suffix += 1 }
        // Don't split a surrogate pair or a composed character.
        let range = a.rangeOfComposedCharacterSequences(for: NSRange(location: prefix, length: a.length - prefix - suffix))
        let delta = b.length - a.length
        let replacement = b.substring(with: NSRange(location: range.location, length: range.length + delta))
        return (range, replacement)
    }

    /// Character offsets (as `Markdown.Edit` uses) ⇄ UTF-16 offsets.
    public static func utf16Offset(_ characters: Int, in text: String) -> Int {
        let index = text.index(text.startIndex, offsetBy: min(max(0, characters), text.count))
        return text.utf16.distance(from: text.utf16.startIndex, to: index)
    }

    public static func characterOffset(_ utf16: Int, in text: String) -> Int {
        let u = text.utf16
        var i = u.index(u.startIndex, offsetBy: min(max(0, utf16), u.count))
        // Inside a character (e.g. between the halves of an emoji): its start.
        while i > u.startIndex, i.samePosition(in: text) == nil { i = u.index(before: i) }
        return text.distance(from: text.startIndex, to: i)
    }
}
