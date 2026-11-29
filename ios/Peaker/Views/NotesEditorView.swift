import PeakerKit
import SwiftUI
import UIKit

/// Full-screen notes editor, in the spirit of Apple Notes: the Markdown shows formatted while typing (large
/// headings, bold, checklists), a bar above the keyboard formats the text, lists continue on Return.
/// The text stays plain Markdown, so the file reads the same in any other editor.
struct NotesEditorView: View {
    @Binding var text: String
    let title: String
    /// Write the text to its file.
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MarkdownTextView(text: $text)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") { dismiss() }
                    }
                }
        }
        // Save shortly after each change, and when closing.
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            save()
        }
        .onDisappear(perform: save)
    }
}

/// `UITextView` with live Markdown styling (`MarkdownEditing.spans`) and the formatting bar.
private struct MarkdownTextView: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .systemBackground
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.autocapitalizationType = .sentences
        view.smartDashesType = .no  // "---" stays a rule, "--" doesn't become "—" in lists
        view.adjustsFontForContentSizeCategory = true
        view.text = text
        view.inputAccessoryView = context.coordinator.makeToolbar()
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        context.coordinator.textView = view
        context.coordinator.restyle()
        // A new note: straight to typing.
        if text.isEmpty {
            Task { @MainActor in view.becomeFirstResponder() }
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            view.text = text
            context.coordinator.restyle()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: MarkdownTextView
        weak var textView: UITextView?

        init(parent: MarkdownTextView) { self.parent = parent }

        // MARK: Typing

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", range.length == 0,
                  let change = MarkdownEditing.returnPressed(textView.text, at: range.location) else { return true }
            apply(change.range, change.text, cursor: change.cursor)
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            restyle()
        }

        // MARK: Checkboxes

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = textView else { return }
            let point = gesture.location(in: view)
            guard let position = view.closestPosition(to: point) else { return }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            guard let change = MarkdownEditing.toggleCheckbox(view.text, at: offset) else { return }
            let selection = view.selectedRange
            apply(change.range, change.text, cursor: nil)
            view.selectedRange = selection
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        // MARK: Formatting bar

        func makeToolbar() -> UIToolbar {
            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            func item(_ symbol: String, _ label: String, _ action: @escaping @MainActor @Sendable () -> Void) -> UIBarButtonItem {
                let item = UIBarButtonItem(primaryAction: UIAction(title: label, image: UIImage(systemName: symbol)) { _ in
                    action()
                })
                item.accessibilityLabel = label
                return item
            }
            let styles = UIMenu(children: [
                UIAction(title: "Title", image: UIImage(systemName: "textformat.size.larger")) { [weak self] _ in self?.linePrefix("# ") },
                UIAction(title: "Heading", image: UIImage(systemName: "textformat.size")) { [weak self] _ in self?.linePrefix("## ") },
                UIAction(title: "Subheading", image: UIImage(systemName: "textformat.size.smaller")) { [weak self] _ in self?.linePrefix("### ") },
                UIAction(title: "Body", image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
                    self?.edit { Markdown.clearHeading($0, selection: $1) }
                },
                UIAction(title: "Quote", image: UIImage(systemName: "text.quote")) { [weak self] _ in self?.linePrefix("> ") },
            ])
            let textStyle = UIBarButtonItem(title: nil, image: UIImage(systemName: "textformat"), primaryAction: nil, menu: styles)
            textStyle.accessibilityLabel = "Text style"
            let space = UIBarButtonItem.flexibleSpace()
            bar.items = [
                textStyle, space,
                item("bold", "Bold") { [weak self] in self?.wrap("**") }, space,
                item("italic", "Italic") { [weak self] in self?.wrap("*") }, space,
                item("strikethrough", "Strikethrough") { [weak self] in self?.wrap("~~") }, space,
                item("list.bullet", "Bulleted list") { [weak self] in self?.linePrefix("- ") }, space,
                item("list.number", "Numbered list") { [weak self] in self?.linePrefix("1. ") }, space,
                item("checklist", "Checklist") { [weak self] in self?.linePrefix("- [ ] ") }, space,
                item("keyboard.chevron.compact.down", "Hide keyboard") { [weak self] in self?.textView?.resignFirstResponder() },
            ]
            bar.sizeToFit()
            return bar
        }

        private func wrap(_ marker: String) {
            edit { Markdown.toggleWrap($0, selection: $1, marker: marker) }
        }

        private func linePrefix(_ prefix: String) {
            edit { Markdown.toggleLinePrefix($0, selection: $1, prefix: prefix) }
        }

        /// Run a `Markdown` edit (character offsets) on the text and selection, through the text view's own
        /// editing so it can be undone.
        private func edit(_ make: (String, Range<Int>) -> Markdown.Edit) {
            guard let view = textView else { return }
            let old: String = view.text
            let sel = view.selectedRange
            let lower = MarkdownEditing.characterOffset(sel.location, in: old)
            let upper = MarkdownEditing.characterOffset(sel.location + sel.length, in: old)
            let result = make(old, lower..<max(lower, upper))
            let diff = MarkdownEditing.difference(from: old, to: result.text)
            apply(diff.range, diff.text, cursor: nil)
            let start = MarkdownEditing.utf16Offset(result.selection.lowerBound, in: result.text)
            let end = MarkdownEditing.utf16Offset(result.selection.upperBound, in: result.text)
            view.selectedRange = NSRange(location: start, length: end - start)
        }

        /// Replace `range` with `text` as if typed (undo works), then update the binding and the styling.
        private func apply(_ range: NSRange, _ text: String, cursor: Int?) {
            guard let view = textView,
                  let start = view.position(from: view.beginningOfDocument, offset: range.location),
                  let end = view.position(from: start, offset: range.length),
                  let textRange = view.textRange(from: start, to: end) else { return }
            view.replace(textRange, withText: text)
            parent.text = view.text
            restyle()
            if let cursor { view.selectedRange = NSRange(location: cursor, length: 0) }
        }

        // MARK: Styling

        func restyle() {
            guard let view = textView else { return }
            let storage = view.textStorage
            let all = NSRange(location: 0, length: storage.length)
            let body = UIFont.preferredFont(forTextStyle: .body)
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 4
            let base: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: UIColor.label,
                                                       .paragraphStyle: paragraph]
            storage.beginEditing()
            storage.setAttributes(base, range: all)
            for span in MarkdownEditing.spans(view.text) where NSMaxRange(span.range) <= storage.length {
                style(storage, span)
            }
            storage.endEditing()
            view.typingAttributes = base
        }

        private func style(_ storage: NSTextStorage, _ span: MarkdownSpan) {
            let r = span.range
            switch span.kind {
            case .heading(let level):
                let font: UIFont = switch level {
                case 1: .preferredFont(forTextStyle: .title1).withTraits(.traitBold)
                case 2: .preferredFont(forTextStyle: .title2).withTraits(.traitBold)
                case 3: .preferredFont(forTextStyle: .title3).withTraits(.traitBold)
                default: .preferredFont(forTextStyle: .headline)
                }
                storage.addAttribute(.font, value: font, range: r)
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = level <= 2 ? 8 : 4
                paragraph.paragraphSpacing = 4
                storage.addAttribute(.paragraphStyle, value: paragraph, range: r)
            case .syntax, .rule:
                storage.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: r)
            case .bold:
                addTraits(.traitBold, storage, r)
            case .italic:
                addTraits(.traitItalic, storage, r)
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .code:
                let size = UIFont.preferredFont(forTextStyle: .body).pointSize * 0.92
                storage.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), range: r)
                storage.addAttribute(.backgroundColor, value: UIColor.secondarySystemFill, range: r)
            case .listMarker:
                storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: r)
                storage.addAttribute(.font, value: UIFont.preferredFont(forTextStyle: .body).withTraits(.traitBold), range: r)
            case .checkbox(let checked):
                storage.addAttribute(.foregroundColor, value: checked ? UIColor.systemGreen : UIColor.secondaryLabel, range: r)
                storage.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize,
                                                                               weight: .bold), range: r)
            case .done:
                storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: r)
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .quote:
                storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: r)
                addTraits(.traitItalic, storage, r)
            }
        }

        /// Add bold/italic to whatever font each part of the range has (e.g. italics inside a heading).
        private func addTraits(_ traits: UIFontDescriptor.SymbolicTraits, _ storage: NSTextStorage, _ range: NSRange) {
            storage.enumerateAttribute(.font, in: range, options: []) { value, part, _ in
                let font = (value as? UIFont) ?? .preferredFont(forTextStyle: .body)
                storage.addAttribute(.font, value: font.withTraits(traits), range: part)
            }
        }
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)) else { return self }
        return UIFont(descriptor: descriptor, size: 0)
    }
}
