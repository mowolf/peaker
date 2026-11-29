import Foundation
import Testing
@testable import PeakerKit

struct RichMarkdownTests {
    @Test func parsesBlocksWithoutSyntax() {
        let lines = RichMarkdown.parse("# Title\n- rope\n  - [x] helmet\n3. Hut\n> quiet\n---\nplain")
        #expect(lines.map(\.block) == [.heading(1), .bullet(indent: 0), .check(indent: 1, checked: true),
                                       .numbered(indent: 0, number: 3), .quote, .rule, .body])
        #expect(lines.map(\.text) == ["Title", "rope", "helmet", "Hut", "quiet", "", "plain"])
    }

    @Test func parsesInline() {
        let runs = RichMarkdown.parseInline("a **big** *pack*, ~~ice~~ `axe` and [map](https://x.org)")
        #expect(runs == [
            RichRun("a "), RichRun("big", .bold), RichRun(" "), RichRun("pack", .italic), RichRun(", "),
            RichRun("ice", .strikethrough), RichRun(" "), RichRun("axe", .code), RichRun(" and "),
            RichRun("map", link: "https://x.org"),
        ])
        #expect(RichMarkdown.parseInline("***both***") == [RichRun("both", [.bold, .italic])])
        #expect(RichMarkdown.parseInline("snake_case_name 2 * 3") == [RichRun("snake_case_name 2 * 3")])
        #expect(RichMarkdown.parseInline("\\*not\\*") == [RichRun("*not*")])
        #expect(RichMarkdown.parseInline("**a***b*") == [RichRun("a", .bold), RichRun("b", .italic)])
    }

    @Test func roundTrips() {
        let notes = [
            "# Matterhorn\n\nStarted at **4am** from the *Hörnli* hut.\n- [ ] rope\n- [x] helmet\n1. one\n2. two\n> windy\n---\nend",
            "Mixed ***bold italic*** and ~~gone~~ `code` [link](https://a.b/c)",
            "  - nested\n    - deeper",
            "```\n# not a heading\n- nor a list\n```",
            "| a | b |\n|---|---|",
            "Weird: C:\\Users, 5 * 3 = 15, snake_case",
            "![photo](img.jpg) <br>",
        ]
        for note in notes {
            let lines = RichMarkdown.parse(note)
            #expect(RichMarkdown.parse(RichMarkdown.serialize(lines)) == lines, "\(note)")
        }
        #expect(RichMarkdown.serialize(RichMarkdown.parse(notes[0])) == notes[0])
        #expect(RichMarkdown.serialize(RichMarkdown.parse(notes[3])) == notes[3])
    }

    @Test func escapesTypedSyntax() {
        // Text typed in the editor that would otherwise read as Markdown.
        let lines = [RichLine(.body, [RichRun("# not a title")]), RichLine(.body, [RichRun("- no list *really*")]),
                     RichLine(.body, [RichRun("1. no number")]), RichLine(.bullet(indent: 0), [RichRun("[ ] no box")]),
                     RichLine(.body, [RichRun("bold ", .bold), RichRun("end")])]
        let markdown = RichMarkdown.serialize(lines)
        #expect(markdown == "\\# not a title\n\\- no list \\*really\\*\n1\\. no number\n- \\[ ] no box\n**bold** end")
        #expect(RichMarkdown.parse(markdown) == lines.map { line in
            var line = line
            if line.runs.last?.text == "end" { line.runs = [RichRun("bold", .bold), RichRun(" end")] }
            return line
        })
    }
}

struct RichTextTests {
    private func text(_ markdown: String) -> NSAttributedString { RichText.attributed(RichMarkdown.parse(markdown)) }
    private func markdown(_ text: NSAttributedString) -> String { RichMarkdown.serialize(RichText.lines(text)) }

    @Test func showsNoSyntax() {
        let t = text("# Gear\n- rope\n- [ ] helmet\n2. hut\nsome **bold**")
        #expect(t.string == "Gear\n•\trope\n\u{FFFC}\thelmet\n2.\thut\nsome bold")
        #expect(markdown(t) == "# Gear\n- rope\n- [ ] helmet\n2. hut\nsome **bold**")
    }

    @Test func typingAndDeletingKeepsStructure() {
        let t = NSMutableAttributedString(attributedString: text("- rope"))
        // Typed text gets the attributes of the text before it.
        let attrs = t.attributes(at: 3, effectiveRange: nil)
        t.insert(NSAttributedString(string: "s", attributes: attrs), at: t.length)
        #expect(markdown(t) == "- ropes")
        // Deleting the line's bullet by selection leaves a plain line.
        t.deleteCharacters(in: NSRange(location: 0, length: 1))
        #expect(markdown(t) == "ropes")
        #expect(RichText.canonical(t, selection: NSRange(location: 3, length: 0)).text.string == "ropes")
    }

    @Test func returnContinuesLists() {
        let t = text("1. one\n2. two")
        guard let e = RichText.returnPressed(in: t, at: 6) else { Issue.record("no edit"); return }
        #expect(markdown(e.text) == "1. one\n2. \n3. two")
        #expect(e.selection == NSRange(location: 10, length: 0))
        // Return on the empty item ends the list.
        let ended = RichText.returnPressed(in: e.text, at: 10)
        #expect(ended.map { markdown($0.text) } == "1. one\n\n2. two" || ended.map { markdown($0.text) } == "1. one\n\n3. two")
        let check = RichText.returnPressed(in: text("- [x] a"), at: 3)
        #expect(check.map { markdown($0.text) } == "- [x] a\n- [ ] ")
        #expect(RichText.returnPressed(in: text("plain"), at: 5) == nil)
        #expect(RichText.returnPressed(in: text("# Title"), at: 5).map { markdown($0.text) } == "# Title\n")
    }

    @Test func backspaceOnMarkerEndsItem() {
        let t = text("a\n  - b")
        let e = RichText.backspace(in: t, deleting: NSRange(location: 3, length: 1))
        #expect(e.map { markdown($0.text) } == "a\n- b")
        let plain = RichText.backspace(in: e!.text, deleting: NSRange(location: 3, length: 1))
        #expect(plain.map { markdown($0.text) } == "a\nb")
        #expect(RichText.backspace(in: text("ab"), deleting: NSRange(location: 1, length: 1)) == nil)
    }

    @Test func toolbarEdits() {
        let t = text("one\ntwo")
        let bold = RichText.toggle(.bold, in: t, selection: NSRange(location: 1, length: 4))
        #expect(bold.map { markdown($0.text) } == "o**ne**\n**t**wo")
        let unbold = RichText.toggle(.bold, in: bold!.text, selection: bold!.selection)
        #expect(unbold.map { markdown($0.text) } == "one\ntwo")
        let list = RichText.setLines(.numbered, in: t, selection: NSRange(location: 0, length: 7))
        #expect(list.map { markdown($0.text) } == "1. one\n2. two")
        #expect(list?.selection == NSRange(location: 3, length: 10))
        let back = RichText.setLines(.numbered, in: list!.text, selection: list!.selection)
        #expect(back.map { markdown($0.text) } == "one\ntwo")
        let checked = RichText.setLines(.check, in: t, selection: NSRange(location: 5, length: 0))
        #expect(checked.map { markdown($0.text) } == "one\n- [ ] two")
        let ticked = RichText.toggleCheckbox(in: checked!.text, at: 4)
        #expect(ticked.map { markdown($0.text) } == "one\n- [x] two")
        let title = RichText.setLines(.heading(1), in: text(""), selection: NSRange(location: 0, length: 0))
        #expect(title?.emptyLineBlock == .heading(1))
        let indented = RichText.indent(by: 1, in: list!.text, selection: NSRange(location: 3, length: 0))
        #expect(indented.map { markdown($0.text) } == "  1. one\n2. two")
    }

    @Test func positions() {
        let t = text("- [ ] 🏔 peak\nnext")
        let p = RichText.position(t.length, in: t)
        #expect(p == RichText.Position(line: 1, offset: 4))
        #expect(RichText.textStart(near: 0, in: t) == 2)
        #expect(RichText.typing(at: 4, in: t).block == .check(indent: 0, checked: false))
        #expect(markdown(t) == "- [ ] 🏔 peak\nnext")
    }
}
