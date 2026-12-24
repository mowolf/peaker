import Foundation

/// Inline formatting of a stretch of text.
public struct InlineStyle: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let bold = InlineStyle(rawValue: 1)
    public static let italic = InlineStyle(rawValue: 2)
    public static let strikethrough = InlineStyle(rawValue: 4)
    public static let code = InlineStyle(rawValue: 8)
}

/// A stretch of text of one style.
public struct RichRun: Sendable, Equatable {
    public var text: String
    public var style: InlineStyle
    public var link: String?
    /// Markdown kept as written (an image, an HTML tag): shown as is and saved unchanged.
    public var raw: Bool

    public init(_ text: String, _ style: InlineStyle = [], link: String? = nil, raw: Bool = false) {
        self.text = text
        self.style = style
        self.link = link
        self.raw = raw
    }
}

/// What kind of line a line is. `indent` counts levels (two spaces each in the file).
public enum RichBlock: Sendable, Equatable, Hashable {
    case body
    case heading(Int)
    case bullet(indent: Int)
    case numbered(indent: Int, number: Int)
    case check(indent: Int, checked: Bool)
    case quote
    case rule
    /// Kept exactly as written and shown as such (code blocks, tables, HTML).
    case raw

    public var indent: Int {
        switch self {
        case .bullet(let i), .numbered(let i, _), .check(let i, _): i
        default: 0
        }
    }

    public var isList: Bool {
        switch self {
        case .bullet, .numbered, .check: true
        default: false
        }
    }

    func withIndent(_ indent: Int) -> RichBlock {
        switch self {
        case .bullet: .bullet(indent: indent)
        case .numbered(_, let n): .numbered(indent: indent, number: n)
        case .check(_, let c): .check(indent: indent, checked: c)
        default: self
        }
    }
}

/// One line of a note: its kind and its formatted text (without any Markdown syntax).
public struct RichLine: Sendable, Equatable {
    public var block: RichBlock
    public var runs: [RichRun]

    public init(_ block: RichBlock = .body, _ runs: [RichRun] = []) {
        self.block = block
        self.runs = runs
    }

    public var text: String { runs.map(\.text).joined() }
}

/// Markdown ⇄ lines of formatted text, for the WYSIWYG notes editor: the file stays Markdown, the editor shows
/// the formatting without the syntax. One Markdown line is one editor line, so a note reads back as written.
public enum RichMarkdown {
    // MARK: - Parsing

    public static func parse(_ markdown: String) -> [RichLine] {
        var lines: [RichLine] = []
        var fence: String?
        for part in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(part)
            if line.hasSuffix("\r") { line.removeLast() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            func raw() { lines.append(RichLine(.raw, line.isEmpty ? [] : [RichRun(line, raw: true)])) }
            if let open = fence {
                raw()
                if trimmed.hasPrefix(open) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                raw()
            } else if trimmed.hasPrefix("|") || Regex.html.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil {
                raw()
            } else {
                lines.append(parseLine(line))
            }
        }
        return lines
    }

    static func parseLine(_ line: String) -> RichLine {
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        func group(_ m: NSTextCheckingResult, _ i: Int) -> String {
            m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i))
        }
        func indent(_ s: String) -> Int { s.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2 }
        if let m = Regex.heading.firstMatch(in: line, range: all) {
            return RichLine(.heading(m.range(at: 1).length), parseInline(group(m, 2)))
        }
        if Regex.rule.firstMatch(in: line, range: all) != nil {
            return RichLine(.rule)
        }
        if let m = Regex.check.firstMatch(in: line, range: all) {
            return RichLine(.check(indent: indent(group(m, 1)), checked: group(m, 2) != " "), parseInline(group(m, 3)))
        }
        if let m = Regex.bullet.firstMatch(in: line, range: all) {
            return RichLine(.bullet(indent: indent(group(m, 1))), parseInline(group(m, 2)))
        }
        if let m = Regex.numbered.firstMatch(in: line, range: all) {
            return RichLine(.numbered(indent: indent(group(m, 1)), number: Int(group(m, 2)) ?? 1), parseInline(group(m, 3)))
        }
        if let m = Regex.quote.firstMatch(in: line, range: all) {
            return RichLine(.quote, parseInline(group(m, 1)))
        }
        return RichLine(.body, parseInline(line))
    }

    public static func parseInline(_ text: String) -> [RichRun] {
        var runs: [RichRun] = []
        parseInline(Array(text), style: [], link: nil, into: &runs)
        return runs
    }

    private static func parseInline(_ c: [Character], style base: InlineStyle, link: String?, into runs: inout [RichRun]) {
        var style = base
        var buffer = ""
        func flush() {
            if !buffer.isEmpty { append(RichRun(buffer, style, link: link), to: &runs) }
            buffer = ""
        }
        func has(_ s: [Character], at i: Int) -> Bool {
            i >= 0 && i + s.count <= c.count && c[i..<(i + s.count)].elementsEqual(s)
        }
        func isSpace(_ i: Int) -> Bool { i < 0 || i >= c.count || c[i].isWhitespace }
        func isWord(_ i: Int) -> Bool { i >= 0 && i < c.count && (c[i].isLetter || c[i].isNumber) }
        /// A later `marker` that could close (preceded by a non-space).
        func closer(_ marker: [Character], after i: Int) -> Bool {
            var j = i + 1
            while j + marker.count <= c.count {
                if c[j - 1] != "\\" && has(marker, at: j) && !isSpace(j - 1) { return true }
                j += 1
            }
            return false
        }

        var i = 0
        while i < c.count {
            let ch = c[i]
            if ch == "\\", i + 1 < c.count, punctuation.contains(c[i + 1]) {
                buffer.append(c[i + 1])
                i += 2
                continue
            }
            if ch == "`" {
                let ticks = c[i...].prefix { $0 == "`" }.count
                var j = i + ticks
                var end: Int?
                while j < c.count {
                    let n = c[j...].prefix { $0 == "`" }.count
                    if n == ticks { end = j; break }
                    j += max(n, 1)
                }
                if let end {
                    flush()
                    var code = String(c[(i + ticks)..<end])
                    if code.count >= 2, code.first == " ", code.last == " ", code.contains(where: { $0 != " " }) {
                        code = String(code.dropFirst().dropLast())
                    }
                    append(RichRun(code, style.union(.code), link: link), to: &runs)
                    i = end + ticks
                } else {
                    buffer += String(repeating: "`", count: ticks)
                    i += ticks
                }
                continue
            }
            if ch == "!", i + 1 < c.count, c[i + 1] == "[", let found = linkAt(c, i + 1) {
                flush()
                append(RichRun(String(c[i..<found.end]), style, link: link, raw: true), to: &runs)
                i = found.end
                continue
            }
            if ch == "[", link == nil, let found = linkAt(c, i) {
                flush()
                parseInline(found.text, style: style, link: found.url, into: &runs)
                i = found.end
                continue
            }
            if ch == "<", let end = tagEnd(c, i) {
                flush()
                append(RichRun(String(c[i..<end]), style, link: link, raw: true), to: &runs)
                i = end
                continue
            }
            if ch == "~", has(["~", "~"], at: i) {
                if style.contains(.strikethrough), !isSpace(i - 1) {
                    flush(); style.remove(.strikethrough)
                } else if !style.contains(.strikethrough), !isSpace(i + 2), closer(["~", "~"], after: i + 1) {
                    flush(); style.insert(.strikethrough)
                } else {
                    buffer += "~~"
                }
                i += 2
                continue
            }
            if ch == "*" || ch == "_" {
                var n = c[i...].prefix { $0 == ch }.count
                let after = i + n
                let canClose = !isSpace(i - 1) && (ch == "*" || !isWord(after))
                let canOpen = !isSpace(after) && (ch == "*" || !isWord(i - 1))
                flush()
                while n > 0 {
                    if canClose, n >= 2, style.contains(.bold) { style.remove(.bold); n -= 2; continue }
                    if canClose, style.contains(.italic) { style.remove(.italic); n -= 1; continue }
                    if canOpen, n >= 2, !style.contains(.bold), closer([ch, ch], after: after - 1) { style.insert(.bold); n -= 2; continue }
                    if canOpen, !style.contains(.italic), closer([ch], after: after - 1) { style.insert(.italic); n -= 1; continue }
                    break
                }
                buffer += String(repeating: ch, count: n)
                i = after
                continue
            }
            buffer.append(ch)
            i += 1
        }
        flush()
    }

    /// `[text](url)` starting at `i`.
    private static func linkAt(_ c: [Character], _ i: Int) -> (text: [Character], url: String, end: Int)? {
        var j = i + 1
        var depth = 0
        while j < c.count {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "[" { depth += 1 }
            if c[j] == "]" { if depth == 0 { break }; depth -= 1 }
            j += 1
        }
        guard j + 1 < c.count, c[j] == "]", c[j + 1] == "(" else { return nil }
        guard let close = c[(j + 2)...].firstIndex(of: ")") else { return nil }
        let target = String(c[(j + 2)..<close]).trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty, !target.contains("\n") else { return nil }
        return (Array(c[(i + 1)..<j]), target, close + 1)
    }

    /// End of an autolink (`<https://…>`) or HTML tag starting at `i`.
    private static func tagEnd(_ c: [Character], _ i: Int) -> Int? {
        let rest = String(c[i...])
        let ns = rest as NSString
        guard let m = Regex.tag.firstMatch(in: rest, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return i + ns.substring(with: m.range).count
    }

    private static func append(_ run: RichRun, to runs: inout [RichRun]) {
        guard !run.text.isEmpty else { return }
        if let last = runs.last, last.style == run.style, last.link == run.link, last.raw == run.raw {
            runs[runs.count - 1].text += run.text
        } else {
            runs.append(run)
        }
    }

    // MARK: - Writing

    public static func serialize(_ lines: [RichLine]) -> String {
        lines.map(serialize).joined(separator: "\n")
    }

    public static func serialize(_ line: RichLine) -> String {
        let text = serializeInline(line.runs)
        func pad(_ indent: Int) -> String { String(repeating: "  ", count: max(0, indent)) }
        switch line.block {
        case .raw: return line.text
        case .rule: return "---"
        case .heading(let level): return text.isEmpty ? "" : String(repeating: "#", count: level) + " " + text
        case .bullet(let indent): return pad(indent) + "- " + text
        case .numbered(let indent, let number): return pad(indent) + "\(number). " + text
        case .check(let indent, let checked): return pad(indent) + (checked ? "- [x] " : "- [ ] ") + text
        case .quote: return text.isEmpty ? ">" : "> " + text
        case .body: return escapeLineStart(text)
        }
    }

    public static func serializeInline(_ runs: [RichRun]) -> String {
        var out = ""
        var i = 0
        while i < runs.count {
            let link = runs[i].link
            var j = i
            while j < runs.count, runs[j].link == link { j += 1 }
            let group = runs[i..<j].map { var r = $0; r.link = nil; return r }
            if let link {
                out += "[" + serializeStyled(group) + "](" + link + ")"
            } else {
                out += serializeStyled(group)
            }
            i = j
        }
        return out
    }

    private static func serializeStyled(_ runs: [RichRun]) -> String {
        let order: [InlineStyle] = [.strikethrough, .bold, .italic]
        func marker(_ s: InlineStyle) -> String { s == .bold ? "**" : s == .italic ? "*" : "~~" }
        var stack: [InlineStyle] = []
        var out = ""
        var pending = ""
        func closeAll() {
            for s in stack.reversed() { out += marker(s) }
            stack = []
        }
        var merged: [RichRun] = []
        for run in runs { append(run, to: &merged) }
        for run in merged {
            if run.raw {
                closeAll()
                out += pending + run.text
                pending = ""
                continue
            }
            let style = run.style.subtracting(.code)
            var lead = "", core = run.text, trail = ""
            if !run.style.isEmpty {
                lead = String(core.prefix { $0.isWhitespace })
                core.removeFirst(lead.count)
                trail = String(core.reversed().prefix { $0.isWhitespace }.reversed())
                core.removeLast(trail.count)
            }
            if core.isEmpty {
                pending += run.text
                continue
            }
            var keep = 0
            while keep < stack.count, style.contains(stack[keep]) { keep += 1 }
            for s in stack[keep...].reversed() { out += marker(s) }
            stack.removeLast(stack.count - keep)
            out += pending + lead
            pending = ""
            for s in order where style.contains(s) && !stack.contains(s) {
                out += marker(s)
                stack.append(s)
            }
            out += run.style.contains(.code) ? codeSpan(core) : escape(core)
            pending = trail
        }
        closeAll()
        return out + pending
    }

    private static func codeSpan(_ text: String) -> String {
        var longest = 0, current = 0
        for ch in text {
            current = ch == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        let ticks = String(repeating: "`", count: longest + 1)
        let pad = text.hasPrefix("`") || text.hasSuffix("`") ? " " : ""
        return ticks + pad + text + pad + ticks
    }

    static let punctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

    /// Backslash the characters that would otherwise read as formatting.
    static func escape(_ text: String) -> String {
        let c = Array(text)
        func isWord(_ i: Int) -> Bool { i >= 0 && i < c.count && (c[i].isLetter || c[i].isNumber) }
        var out = ""
        for (i, ch) in c.enumerated() {
            switch ch {
            case "\\":
                out += i + 1 >= c.count || punctuation.contains(c[i + 1]) ? "\\\\" : "\\"
            case "*", "`", "[":
                out += "\\" + String(ch)
            case "_":
                out += isWord(i - 1) && isWord(i + 1) ? "_" : "\\_"
            case "~":
                out += (i > 0 && c[i - 1] == "~") || (i + 1 < c.count && c[i + 1] == "~") ? "\\~" : "~"
            case "<":
                out += i + 1 < c.count && (c[i + 1].isLetter || c[i + 1] == "/" || c[i + 1] == "!") ? "\\<" : "<"
            default:
                out.append(ch)
            }
        }
        return out
    }

    /// A body line must not start like a heading, list, quote, table or HTML.
    private static func escapeLineStart(_ text: String) -> String {
        var c = Array(text)
        guard let k = c.firstIndex(where: { $0 != " " && $0 != "\t" }) else { return text }
        let next: Character? = k + 1 < c.count ? c[k + 1] : nil
        switch c[k] {
        case "#", ">", "|":
            c.insert("\\", at: k)
        case "-", "+":
            if next == nil || next == " " || next == "\t" || next == c[k] { c.insert("\\", at: k) }
        case let d where d.isASCII && d.isNumber:
            let digits = c[k...].prefix { $0.isASCII && $0.isNumber }.count
            let at = k + digits
            if at < c.count, c[at] == "." || c[at] == ")", at + 1 == c.count || c[at + 1] == " " {
                c.insert("\\", at: at)
            }
        default:
            break
        }
        return String(c)
    }

    private enum Regex {
        // Force-tried: the patterns are constants.
        static let heading = try! NSRegularExpression(pattern: "^(#{1,6})(?:[ \\t]+(.*?))?[ \\t]*$")
        static let rule = try! NSRegularExpression(pattern: "^ {0,3}([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$")
        static let check = try! NSRegularExpression(pattern: "^([ \\t]*)[-*+] \\[([ xX])\\](?: (.*))?$")
        static let bullet = try! NSRegularExpression(pattern: "^([ \\t]*)[-*+] (.*)$")
        static let numbered = try! NSRegularExpression(pattern: "^([ \\t]*)(\\d{1,9})[.)] (.*)$")
        static let quote = try! NSRegularExpression(pattern: "^ {0,3}> ?(.*)$")
        static let html = try! NSRegularExpression(pattern: "^<(/?[A-Za-z]|!--)")
        static let tag = try! NSRegularExpression(pattern: "^(<[A-Za-z][A-Za-z0-9+.-]*:[^\\s<>]*>|</?[A-Za-z][A-Za-z0-9-]*(\\s[^<>]*)?/?>)")
    }
}
