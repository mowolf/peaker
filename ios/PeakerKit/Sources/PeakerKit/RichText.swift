import Foundation

/// The notes editor's text: lines of `RichLine` as an attributed string, and the edits its toolbar and keys make.
///
/// Each line is its marker (the bullet, number, checkbox or quote bar the editor draws in place of the Markdown
/// syntax; flagged with `markerKey`) followed by its text. Every character carries its line's kind (`blockKey`)
/// and its inline style (`styleKey`, `linkKey`, `rawKey`); fonts and colours are added by the app. The text
/// typed into the view is read back leniently (`lines(_:)`) and the whole text rebuilt from that, so whatever a
/// paste or a deletion leaves behind turns back into well-formed lines.
public enum RichText {
    public static let blockKey = NSAttributedString.Key("PeakerBlock")
    public static let markerKey = NSAttributedString.Key("PeakerMarker")
    public static let styleKey = NSAttributedString.Key("PeakerStyle")
    public static let linkKey = NSAttributedString.Key("PeakerLink")
    public static let rawKey = NSAttributedString.Key("PeakerRaw")

    /// Stands for an image the app draws (checkbox, rule).
    public static let attachment: Character = "\u{FFFC}"

    /// The characters drawn in place of the line's Markdown syntax.
    public static func marker(_ block: RichBlock) -> String {
        switch block {
        case .bullet: "•\t"
        case .numbered(_, let n): "\(n).\t"
        case .check: "\u{FFFC}\t"
        case .quote: "\u{FFFC}\t"
        case .rule: "\u{FFFC}"
        case .body, .heading, .raw: ""
        }
    }

    // MARK: - Lines ⇄ attributed text

    public static func attributed(_ lines: [RichLine]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(string: "")
        for (i, line) in lines.enumerated() {
            let code = encode(line.block)
            let marker = marker(line.block)
            if !marker.isEmpty {
                out.append(NSAttributedString(string: marker, attributes: [blockKey: code, markerKey: true]))
            }
            for run in line.runs {
                var attributes: [NSAttributedString.Key: Any] = [blockKey: code, styleKey: run.style.rawValue]
                if let link = run.link { attributes[linkKey] = link }
                if run.raw { attributes[rawKey] = true }
                out.append(NSAttributedString(string: run.text, attributes: attributes))
            }
            if i < lines.count - 1 {
                out.append(NSAttributedString(string: "\n", attributes: [blockKey: code]))
            }
        }
        return out
    }

    public static func lines(_ text: NSAttributedString) -> [RichLine] {
        lineRanges(text).map { read(text, $0).line }
    }

    /// Ranges of the lines (without their line breaks).
    static func lineRanges(_ text: NSAttributedString) -> [NSRange] {
        let ns = text.string as NSString
        var ranges: [NSRange] = []
        var start = 0
        while true {
            var end = start
            while end < ns.length, ns.character(at: end) != 10 { end += 1 }
            ranges.append(NSRange(location: start, length: end - start))
            if end >= ns.length { break }
            start = end + 1
        }
        return ranges
    }

    /// One line and, for each of its characters, whether it is part of the line's text (not its marker, not a
    /// leftover of another line's marker).
    private static func read(_ text: NSAttributedString, _ range: NSRange) -> (line: RichLine, kept: [Bool], markerLength: Int) {
        guard range.length > 0 else { return (RichLine(), [], 0) }
        let ns = text.string as NSString
        func isMarker(_ i: Int) -> Bool { text.attribute(markerKey, at: i, effectiveRange: nil) != nil }
        var block = decode(text.attribute(blockKey, at: range.location, effectiveRange: nil) as? String)
        let expected = (marker(block) as NSString).length
        var leading = 0
        while leading < range.length, isMarker(range.location + leading) { leading += 1 }
        var markerLength = min(leading, expected)
        if expected > 0, leading < expected {
            block = .body  // the marker was (partly) deleted: a plain line
            markerLength = leading
        } else if expected == 0 {
            markerLength = leading  // leftovers of a marker on a line without one
        }
        var kept = [Bool](repeating: false, count: range.length)
        var runs: [RichRun] = []
        var current: RichRun?
        func flush() {
            if let run = current, !run.text.isEmpty {
                if let last = runs.last, last.style == run.style, last.link == run.link, last.raw == run.raw {
                    runs[runs.count - 1].text += run.text
                } else {
                    runs.append(run)
                }
            }
            current = nil
        }
        var k = markerLength
        while k < range.length {
            let i = range.location + k
            let length = ns.rangeOfComposedCharacterSequence(at: i).length
            defer { k += max(1, length) }
            // Characters typed onto the end of the marker belong to the text; other marker bits are leftovers.
            if (isMarker(i) && k >= leading) || ns.character(at: i) == 0xFFFC { continue }
            for j in k..<min(range.length, k + length) { kept[j] = true }
            let style = InlineStyle(rawValue: (text.attribute(styleKey, at: i, effectiveRange: nil) as? Int) ?? 0)
            let link = text.attribute(linkKey, at: i, effectiveRange: nil) as? String
            let raw = text.attribute(rawKey, at: i, effectiveRange: nil) != nil
            let piece = ns.substring(with: NSRange(location: i, length: min(length, range.length - k)))
            if let run = current, run.style == style, run.link == link, run.raw == raw {
                current?.text += piece
            } else {
                flush()
                current = RichRun(piece, style, link: link, raw: raw)
            }
        }
        flush()
        if block == .rule, !runs.isEmpty { block = .body }
        return (RichLine(block, runs), kept, markerLength)
    }

    // MARK: - Positions

    /// A place in the text: a line, and an offset (UTF-16) into its text.
    public struct Position: Sendable, Equatable {
        public var line: Int
        public var offset: Int
        public init(line: Int, offset: Int) {
            self.line = line
            self.offset = offset
        }
    }

    public static func position(_ location: Int, in text: NSAttributedString) -> Position {
        let ranges = lineRanges(text)
        for (index, range) in ranges.enumerated() where location <= NSMaxRange(range) || index == ranges.count - 1 {
            let kept = read(text, range).kept
            let upTo = min(max(0, location - range.location), kept.count)
            return Position(line: index, offset: kept[0..<upTo].filter { $0 }.count)
        }
        return Position(line: 0, offset: 0)
    }

    public static func location(_ position: Position, in lines: [RichLine]) -> Int {
        var location = 0
        for (i, line) in lines.enumerated() {
            let markerLength = (marker(line.block) as NSString).length
            let textLength = (line.text as NSString).length
            if i == position.line { return location + markerLength + min(max(0, position.offset), textLength) }
            location += markerLength + textLength + 1
        }
        return max(0, location - 1)
    }

    /// Where the text of the line at `location` starts, if `location` is before it (on the marker).
    public static func textStart(near location: Int, in text: NSAttributedString) -> Int? {
        for range in lineRanges(text) where location >= range.location && location <= NSMaxRange(range) {
            let markerLength = read(text, range).markerLength
            return markerLength > 0 && location < range.location + markerLength ? range.location + markerLength : nil
        }
        return nil
    }

    /// The kind of line and the style text typed at `location` gets.
    public static func typing(at location: Int, in text: NSAttributedString) -> (block: RichBlock, style: InlineStyle) {
        let p = position(location, in: text)
        let ranges = lineRanges(text)
        guard p.line < ranges.count else { return (.body, []) }
        let line = read(text, ranges[p.line]).line
        var style: InlineStyle = []
        var offset = 0
        for run in line.runs where !run.raw {
            let length = (run.text as NSString).length
            if p.offset == 0 { style = run.style; break }
            if p.offset <= offset + length { style = run.style; break }
            offset += length
        }
        if line.block == .rule { return (.body, []) }
        return (line.block, style.subtracting(.code))
    }

    // MARK: - Edits

    /// The text after an edit, with the selection to set. `emptyLineBlock`: the kind of the (empty) line the
    /// cursor is on, for a kind an empty line can't carry itself (a heading) — the app applies it to what's typed.
    public struct Edit {
        public var text: NSMutableAttributedString
        public var selection: NSRange
        public var emptyLineBlock: RichBlock?
    }

    private static func edit(_ text: NSAttributedString, _ selection: NSRange,
                             _ change: (inout [RichLine], inout Position, inout Position) -> Bool) -> Edit? {
        var lines = lines(text)
        var start = position(selection.location, in: text)
        var end = position(NSMaxRange(selection), in: text)
        guard change(&lines, &start, &end) else { return nil }
        let a = location(start, in: lines), b = location(end, in: lines)
        return Edit(text: attributed(lines), selection: NSRange(location: a, length: max(0, b - a)))
    }

    /// The text rebuilt from its lines (well-formed markers and attributes after whatever a deletion or a paste
    /// left), with the selection carried over.
    public static func canonical(_ text: NSAttributedString, selection: NSRange) -> Edit {
        edit(text, selection) { _, _, _ in true }!
    }

    /// Bold, italics, strikethrough on the selected text: on, or off if all of it has it already.
    public static func toggle(_ style: InlineStyle, in text: NSAttributedString, selection: NSRange) -> Edit? {
        guard selection.length > 0 else { return nil }
        return edit(text, selection) { lines, start, end in
            var all = true
            forEachRun(&lines, start, end) { run in if !run.style.contains(style) { all = false } }
            forEachRun(&lines, start, end) { run in
                if all { run.style.remove(style) } else { run.style.insert(style) }
            }
            return true
        }
    }

    /// Kinds the toolbar sets on lines.
    public enum LineKind: Sendable, Equatable {
        case body, heading(Int), quote, bullet, numbered, check

        func matches(_ block: RichBlock) -> Bool {
            switch (self, block) {
            case (.body, .body), (.quote, .quote), (.bullet, .bullet), (.numbered, .numbered), (.check, .check): true
            case (.heading(let a), .heading(let b)): a == b
            default: false
            }
        }
    }

    /// Make the lines the selection touches `kind`, or plain text if they all are already.
    /// `emptyLineBlock`: what the line the cursor is on is, when it's empty (see `Edit`).
    public static func setLines(_ kind: LineKind, in text: NSAttributedString, selection: NSRange,
                                emptyLineBlock: RichBlock? = nil) -> Edit? {
        var resultBlock: RichBlock?
        var result = edit(text, selection) { lines, start, end in
            let last = end.line > start.line && end.offset == 0 && selection.length > 0 ? end.line - 1 : end.line
            let touched = Array(start.line...max(start.line, last)).filter { lines[$0].block != .raw && lines[$0].block != .rule }
            guard !touched.isEmpty else { return false }
            func current(_ i: Int) -> RichBlock {
                lines[i].runs.isEmpty && lines[i].block == .body && touched.count == 1 ? (emptyLineBlock ?? .body) : lines[i].block
            }
            let removing = touched.allSatisfy { kind.matches(current($0)) }
            var number = 1
            if let first = touched.first, first > 0, case .numbered(let indent, let n) = lines[first - 1].block,
               indent == lines[first].block.indent {
                number = n + 1
            }
            for i in touched {
                let indent = lines[i].block.indent
                let target: LineKind = removing ? .body : kind
                let block: RichBlock = switch target {
                case .body: .body
                case .heading(let level): .heading(level)
                case .quote: .quote
                case .bullet: .bullet(indent: indent)
                case .check:
                    if case .check(_, let checked) = lines[i].block { .check(indent: indent, checked: checked) }
                    else { .check(indent: indent, checked: false) }
                case .numbered: .numbered(indent: indent, number: number)
                }
                number += 1
                lines[i].block = block
                if touched.count == 1 { resultBlock = block }
            }
            renumber(&lines, after: touched.last ?? 0)
            return true
        }
        if let block = resultBlock, result != nil, case .heading = block {
            // An empty heading has no characters to keep its kind: the app holds on to it while typing.
            let p = position(selection.location, in: text)
            if lines(text)[p.line].runs.isEmpty { result?.emptyLineBlock = block }
        }
        return result
    }

    /// Indent or outdent the list lines the selection touches.
    public static func indent(by delta: Int, in text: NSAttributedString, selection: NSRange) -> Edit? {
        edit(text, selection) { lines, start, end in
            var changed = false
            for i in start.line...end.line where lines[i].block.isList {
                let indent = min(6, max(0, lines[i].block.indent + delta))
                if indent != lines[i].block.indent {
                    lines[i].block = lines[i].block.withIndent(indent)
                    changed = true
                }
            }
            return changed
        }
    }

    /// Return at `location` (nothing selected). In a list or quote the new line continues it; on an empty item
    /// the list ends instead. After a heading or rule, the new line is body text. Nil: an ordinary line break.
    public static func returnPressed(in text: NSAttributedString, at location: Int) -> Edit? {
        edit(text, NSRange(location: location, length: 0)) { lines, start, end in
            let line = lines[start.line]
            switch line.block {
            case .bullet, .numbered, .check, .quote:
                if line.runs.isEmpty {
                    lines[start.line].block = line.block.indent > 0 ? line.block.withIndent(line.block.indent - 1) : .body
                    if case .numbered = lines[start.line].block { renumber(&lines, after: start.line - 1) }
                    start.offset = 0
                } else {
                    let (left, right) = split(line.runs, at: start.offset)
                    var next: RichBlock = line.block
                    if case .numbered(let indent, let n) = line.block { next = .numbered(indent: indent, number: n + 1) }
                    if case .check(let indent, _) = line.block { next = .check(indent: indent, checked: false) }
                    lines[start.line].runs = left
                    lines.insert(RichLine(next, right), at: start.line + 1)
                    renumber(&lines, after: start.line + 1)
                    start = Position(line: start.line + 1, offset: 0)
                }
            case .heading:
                let (left, right) = split(line.runs, at: start.offset)
                guard right.isEmpty else { return false }
                lines[start.line].runs = left
                lines.insert(RichLine(.body), at: start.line + 1)
                start = Position(line: start.line + 1, offset: 0)
            case .rule:
                lines.insert(RichLine(.body), at: start.line + 1)
                start = Position(line: start.line + 1, offset: 0)
            case .body, .raw:
                return false
            }
            end = start
            return true
        }
    }

    /// Backspace deleting `range`: on a list, quote or rule marker the line turns into an outdented or plain line
    /// instead (its text stays). Nil: an ordinary deletion.
    public static func backspace(in text: NSAttributedString, deleting range: NSRange) -> Edit? {
        guard range.length == 1, range.location < text.length,
              text.attribute(markerKey, at: range.location, effectiveRange: nil) != nil else { return nil }
        return edit(text, NSRange(location: NSMaxRange(range), length: 0)) { lines, start, end in
            let block = lines[start.line].block
            switch block {
            case .bullet, .numbered, .check:
                lines[start.line].block = block.indent > 0 ? block.withIndent(block.indent - 1) : .body
            case .quote, .rule:
                lines[start.line].block = .body
            default:
                return false
            }
            start.offset = 0
            end = start
            return true
        }
    }

    /// Tick or untick the checkbox of the line at `location`, if `location` is on its marker.
    public static func toggleCheckbox(in text: NSAttributedString, at location: Int) -> Edit? {
        let ranges = lineRanges(text)
        guard let index = ranges.firstIndex(where: { location >= $0.location && location <= NSMaxRange($0) }),
              location - ranges[index].location <= read(text, ranges[index]).markerLength else { return nil }
        return edit(text, NSRange(location: location, length: 0)) { lines, _, _ in
            guard case .check(let indent, let checked) = lines[index].block else { return false }
            lines[index].block = .check(indent: indent, checked: !checked)
            return true
        }
    }

    /// Insert a horizontal rule after the line at the selection; the cursor goes to the line after it.
    public static func insertRule(in text: NSAttributedString, selection: NSRange) -> Edit? {
        edit(text, selection) { lines, start, end in
            var at = end.line + 1
            if lines[end.line].runs.isEmpty, lines[end.line].block == .body {
                lines[end.line].block = .rule
            } else {
                lines.insert(RichLine(.rule), at: at)
                at += 1
            }
            if at >= lines.count || !lines[at].runs.isEmpty || lines[at].block != .body {
                lines.insert(RichLine(.body), at: at)
            }
            start = Position(line: at, offset: 0)
            end = start
            return true
        }
    }

    // MARK: - Helpers

    /// Number the numbered items following `index` on from it.
    private static func renumber(_ lines: inout [RichLine], after index: Int) {
        guard index >= 0, index < lines.count else { return }
        var previous: (indent: Int, number: Int)?
        if case .numbered(let indent, let n) = lines[index].block { previous = (indent, n) }
        var i = index + 1
        while i < lines.count, let prev = previous {
            guard case .numbered(let indent, _) = lines[i].block, indent == prev.indent else { break }
            lines[i].block = .numbered(indent: indent, number: prev.number + 1)
            previous = (indent, prev.number + 1)
            i += 1
        }
    }

    /// Split runs at a UTF-16 offset.
    static func split(_ runs: [RichRun], at offset: Int) -> ([RichRun], [RichRun]) {
        var left: [RichRun] = [], right: [RichRun] = []
        var position = 0
        for run in runs {
            let ns = run.text as NSString
            if position + ns.length <= offset {
                left.append(run)
            } else if position >= offset {
                right.append(run)
            } else {
                let cut = (run.text as NSString).rangeOfComposedCharacterSequence(at: offset - position).location
                var a = run, b = run
                a.text = ns.substring(to: cut)
                b.text = ns.substring(from: cut)
                if !a.text.isEmpty { left.append(a) }
                if !b.text.isEmpty { right.append(b) }
            }
            position += ns.length
        }
        return (left, right)
    }

    /// Run `body` on the (split) runs between two positions; raw runs are left alone.
    private static func forEachRun(_ lines: inout [RichLine], _ start: Position, _ end: Position, _ body: (inout RichRun) -> Void) {
        for i in start.line...end.line {
            let from = i == start.line ? start.offset : 0
            let to = i == end.line ? end.offset : Int.max
            let (before, rest) = split(lines[i].runs, at: from)
            let (middle, after) = split(rest, at: to == Int.max ? Int.max : to - from)
            var changed = middle
            for k in changed.indices where !changed[k].raw { body(&changed[k]) }
            lines[i].runs = merge(before + changed + after)
        }
    }

    private static func merge(_ runs: [RichRun]) -> [RichRun] {
        var out: [RichRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.style == run.style, last.link == run.link, last.raw == run.raw {
                out[out.count - 1].text += run.text
            } else {
                out.append(run)
            }
        }
        return out
    }

    // MARK: - Block codes

    public static func encode(_ block: RichBlock) -> String {
        switch block {
        case .body: "p"
        case .heading(let level): "h\(level)"
        case .bullet(let indent): "b\(indent)"
        case .numbered(let indent, let n): "n\(indent).\(n)"
        case .check(let indent, let checked): "c\(indent).\(checked ? 1 : 0)"
        case .quote: "q"
        case .rule: "r"
        case .raw: "x"
        }
    }

    public static func decode(_ code: String?) -> RichBlock {
        guard let code, let kind = code.first else { return .body }
        let numbers = code.dropFirst().split(separator: ".").compactMap { Int($0) }
        let first = numbers.first ?? 0, second = numbers.count > 1 ? numbers[1] : 0
        switch kind {
        case "h": return .heading(min(6, max(1, first)))
        case "b": return .bullet(indent: first)
        case "n": return .numbered(indent: first, number: second)
        case "c": return .check(indent: first, checked: second == 1)
        case "q": return .quote
        case "r": return .rule
        case "x": return .raw
        default: return .body
        }
    }
}

extension RichText {
    /// Where the checkbox of the checklist line at `location` is.
    public static func checkboxLocation(near location: Int, in text: NSAttributedString) -> Int? {
        let ranges = lineRanges(text)
        guard let index = ranges.firstIndex(where: { location >= $0.location && location <= NSMaxRange($0) }),
              case .check = read(text, ranges[index]).line.block else { return nil }
        return ranges[index].location
    }
}
