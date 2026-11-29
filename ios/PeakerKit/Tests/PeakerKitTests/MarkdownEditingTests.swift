import Foundation
import Testing
@testable import PeakerKit

struct MarkdownEditingTests {
    private func kinds(_ text: String) -> [(MarkdownSpan.Kind, String)] {
        let ns = text as NSString
        return MarkdownEditing.spans(text).map { ($0.kind, ns.substring(with: $0.range)) }
    }

    @Test func headingAndInline() {
        let spans = kinds("## Gear\nA **big** *pack* and ~~ice~~ `axe`")
        #expect(spans.contains { $0.0 == .heading(2) && $0.1 == "## Gear" })
        #expect(spans.contains { $0.0 == .syntax && $0.1 == "## " })
        #expect(spans.contains { $0.0 == .bold && $0.1 == "**big**" })
        #expect(spans.contains { $0.0 == .italic && $0.1 == "*pack*" })
        #expect(spans.contains { $0.0 == .strikethrough && $0.1 == "~~ice~~" })
        #expect(spans.contains { $0.0 == .code && $0.1 == "`axe`" })
        // Bold isn't also read as italics.
        #expect(!spans.contains { $0.0 == .italic && $0.1.contains("big") })
    }

    @Test func lists() {
        let spans = kinds("- [x] Helmet\n- [ ] Rope\n1. Hut\n> quiet\n---")
        #expect(spans.contains { $0.0 == .checkbox(checked: true) && $0.1 == "[x]" })
        #expect(spans.contains { $0.0 == .done && $0.1 == "Helmet" })
        #expect(spans.contains { $0.0 == .checkbox(checked: false) && $0.1 == "[ ]" })
        #expect(!spans.contains { $0.0 == .done && $0.1 == "Rope" })
        #expect(spans.contains { $0.0 == .listMarker && $0.1 == "1. " })
        #expect(spans.contains { $0.0 == .quote && $0.1 == "> quiet" })
        #expect(spans.contains { $0.0 == .rule && $0.1 == "---" })
    }

    @Test func returnContinuesLists() {
        let bullet = MarkdownEditing.returnPressed("- tent", at: 6)
        #expect(bullet == .init(range: NSRange(location: 6, length: 0), text: "\n- ", cursor: 9))
        #expect(MarkdownEditing.returnPressed("  9. a", at: 6)?.text == "\n  10. ")
        #expect(MarkdownEditing.returnPressed("- [x] a", at: 7)?.text == "\n- [ ] ")
        // Empty item: the marker goes, ending the list.
        #expect(MarkdownEditing.returnPressed("- a\n- ", at: 6) == .init(range: NSRange(location: 4, length: 2), text: "", cursor: 4))
        // Plain text, or the cursor inside the marker: an ordinary line break.
        #expect(MarkdownEditing.returnPressed("plain", at: 5) == nil)
        #expect(MarkdownEditing.returnPressed("- a", at: 1) == nil)
    }

    @Test func checkbox() {
        let text = "x\n- [ ] Rope"
        #expect(MarkdownEditing.toggleCheckbox(text, at: 4) == .init(range: NSRange(location: 5, length: 1), text: "x", cursor: 4))
        #expect(MarkdownEditing.toggleCheckbox("- [X] a", at: 0)?.text == " ")
        #expect(MarkdownEditing.toggleCheckbox(text, at: 10) == nil)  // on the text, not the box
        #expect(MarkdownEditing.toggleCheckbox(text, at: 0) == nil)
    }

    @Test func difference() {
        let d = MarkdownEditing.difference(from: "a ridge b", to: "a **ridge** b")
        #expect(("a ridge b" as NSString).replacingCharacters(in: d.range, with: d.text) == "a **ridge** b")
        let e = MarkdownEditing.difference(from: "🏔️ x", to: "🏔️ y")
        #expect(("🏔️ x" as NSString).replacingCharacters(in: e.range, with: e.text) == "🏔️ y")
        #expect(MarkdownEditing.characterOffset(MarkdownEditing.utf16Offset(2, in: "🏔️ab"), in: "🏔️ab") == 2)
    }

    @Test func listPrefixes() {
        #expect(Markdown.toggleLinePrefix("a\nb", selection: 0..<3, prefix: "1. ").text == "1. a\n2. b")
        #expect(Markdown.toggleLinePrefix("- a", selection: 2..<2, prefix: "- [ ] ").text == "- [ ] a")
        #expect(Markdown.toggleLinePrefix("- [x] a", selection: 6..<6, prefix: "- [ ] ").text == "a")
        #expect(Markdown.toggleLinePrefix("1. a\n2. b", selection: 0..<9, prefix: "1. ").text == "a\nb")
        #expect(Markdown.clearHeading("## Gear\nx", selection: 4..<4) == .init(text: "Gear\nx", selection: 1..<1))
    }
}
