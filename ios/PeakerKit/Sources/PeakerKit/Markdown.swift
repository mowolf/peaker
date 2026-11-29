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
}
