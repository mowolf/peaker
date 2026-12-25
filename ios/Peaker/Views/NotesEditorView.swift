import PeakerKit
import SwiftUI
import UIKit

/// Full-screen notes editor, in the spirit of Apple Notes: what you see is the formatted text (large headings,
/// bold, bullets, checkboxes), never the Markdown syntax. A floating bar above the keyboard formats the text;
/// lists continue on Return. The note is still saved as plain Markdown, so the file reads the same in any other
/// editor (`RichMarkdown`).
struct NotesEditorView: View {
    @Binding var text: String
    let title: String
    /// Write the text to its file.
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RichNoteView(text: $text)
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

/// `UITextView` editing a note as formatted text (`RichText`), writing Markdown to the binding.
private struct RichNoteView: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> NoteTextView {
        let view = NoteTextView(frame: .zero, textContainer: nil)
        let coordinator = context.coordinator
        view.delegate = coordinator
        view.backgroundColor = .systemBackground
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.autocapitalizationType = .sentences
        view.smartDashesType = .no
        view.adjustsFontForContentSizeCategory = true
        view.linkTextAttributes = [.foregroundColor: UIColor.tintColor]
        let bar = FormatBar(coordinator: coordinator)
        view.inputAccessoryView = bar
        coordinator.bar = bar
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = coordinator
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        view.onLayoutChange = { [weak coordinator] in coordinator?.restyle() }
        coordinator.textView = view
        coordinator.load(text)
        // A new note: straight to typing.
        if text.isEmpty {
            Task { @MainActor in view.becomeFirstResponder() }
        }
        return view
    }

    func updateUIView(_ view: NoteTextView, context: Context) {
        context.coordinator.parent = self
        // A first line in the Title style comes back as a heading where the entry has no title: not a change from outside.
        let shown = context.coordinator.markdown
        if text != shown, text != PeakEntry.demotingTitle(shown) { context.coordinator.load(text) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// A state of the text for undo.
    final class Snapshot: NSObject {
        let text: NSAttributedString
        let selection: NSRange
        init(text: NSAttributedString, selection: NSRange) {
            self.text = text
            self.selection = selection
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: RichNoteView
        weak var textView: NoteTextView?
        weak var bar: FormatBar?
        /// The Markdown last read from or written to the binding.
        var markdown = ""
        /// The kind of the empty line the cursor is on, when it can't carry it itself (a new heading).
        private var pendingBlock: (location: Int, block: RichBlock)?
        /// Bold etc. switched on or off with nothing selected, for what's typed next at `location`.
        private var pendingStyle: (location: Int, style: InlineStyle)?
        private var isApplying = false

        init(parent: RichNoteView) { self.parent = parent }

        // MARK: Loading and saving

        func load(_ text: String) {
            guard let view = textView else { return }
            markdown = text
            replaceAll(RichText.attributed(RichMarkdown.parse(text)), selection: NSRange(location: 0, length: 0))
            view.undoManager?.removeAllActions()
        }

        private func publish() {
            guard let view = textView else { return }
            let new = RichMarkdown.serialize(RichText.lines(view.textStorage))
            guard new != markdown else { return }
            markdown = new
            parent.text = new
        }

        // MARK: Typing

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard textView.markedTextRange == nil else { return true }
            let storage = textView.textStorage
            if text == "\n", range.length == 0 {
                if let pending = pendingBlock, pending.location == range.location {
                    // Return on an empty new heading: it stays empty, the next line is body text.
                    pendingBlock = nil
                    textView.typingAttributes = NoteStyle.typingAttributes(.body, [], traits: textView.traitCollection)
                    return true
                }
                if let edit = RichText.returnPressed(in: storage, at: range.location) {
                    perform(edit)
                    return false
                }
            } else if text.isEmpty, range.length == 1, let edit = RichText.backspace(in: storage, deleting: range) {
                perform(edit)
                return false
            }
            updateTyping(at: range.location)
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            normalize()
            publish()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplying else { return }
            let selection = textView.selectedRange
            // Keep the cursor off the bullets and checkboxes: typing there would go before them.
            if selection.length == 0, textView.markedTextRange == nil,
               let start = RichText.textStart(near: selection.location, in: textView.textStorage) {
                textView.selectedRange = NSRange(location: start, length: 0)
                return
            }
            if let pending = pendingBlock, pending.location != selection.location || selection.length > 0 { pendingBlock = nil }
            if let pending = pendingStyle, pending.location != selection.location || selection.length > 0 { pendingStyle = nil }
            updateTyping(at: selection.location)
        }

        /// What typing at `location` produces: the line's kind and the style of the text before it.
        private func updateTyping(at location: Int) {
            guard let view = textView else { return }
            var (block, style) = RichText.typing(at: location, in: view.textStorage)
            if let pending = pendingBlock, pending.location == location { block = pending.block }
            if let pending = pendingStyle, pending.location == location { style = pending.style }
            view.typingAttributes = NoteStyle.typingAttributes(block, style, traits: view.traitCollection)
            if view.selectedRange.length > 0 {
                // A selection: show its start's style unless all of it differs; good enough for the bar.
                (block, style) = RichText.typing(at: view.selectedRange.location + 1, in: view.textStorage)
            }
            bar?.update(block: block, style: style)
        }

        /// Rebuild the text from its lines after typing: fix markers a deletion broke, restyle what was typed.
        private func normalize() {
            guard let view = textView else { return }
            let canonical = RichText.canonical(view.textStorage, selection: view.selectedRange)
            if canonical.text.string == view.textStorage.string {
                restyle(canonical.text)
            } else {
                // Characters changed (a marker removed): the typing undo steps no longer fit.
                replaceAll(canonical.text, selection: canonical.selection)
                view.undoManager?.removeAllActions()
            }
        }

        // MARK: Edits

        /// Apply an edit as one undoable step.
        private func perform(_ edit: RichText.Edit) {
            guard let view = textView else { return }
            let before = Snapshot(text: NSAttributedString(attributedString: view.textStorage), selection: view.selectedRange)
            replaceAll(edit.text, selection: edit.selection)
            pendingBlock = edit.emptyLineBlock.map { (location: edit.selection.location, block: $0) }
            pendingStyle = nil
            updateTyping(at: edit.selection.location)
            view.undoManager?.registerUndo(withTarget: self, selector: #selector(restore(_:)), object: before)
            publish()
        }

        @objc private func restore(_ snapshot: Snapshot) {
            guard let view = textView else { return }
            let current = Snapshot(text: NSAttributedString(attributedString: view.textStorage), selection: view.selectedRange)
            replaceAll(snapshot.text, selection: snapshot.selection, styled: true)
            pendingBlock = nil
            updateTyping(at: view.selectedRange.location)
            view.undoManager?.registerUndo(withTarget: self, selector: #selector(restore(_:)), object: current)
            publish()
        }

        func toggle(_ style: InlineStyle) {
            guard let view = textView else { return }
            let selection = view.selectedRange
            if selection.length == 0 {
                var current = RichText.typing(at: selection.location, in: view.textStorage).style
                if let pending = pendingStyle, pending.location == selection.location { current = pending.style }
                current.formSymmetricDifference(style)
                pendingStyle = (selection.location, current)
                updateTyping(at: selection.location)
            } else if let edit = RichText.toggle(style, in: view.textStorage, selection: selection) {
                perform(edit)
            }
        }

        func setLines(_ kind: RichText.LineKind) {
            guard let view = textView else { return }
            let selection = view.selectedRange
            let empty = pendingBlock.flatMap { $0.location == selection.location ? $0.block : nil }
            if let edit = RichText.setLines(kind, in: view.textStorage, selection: selection, emptyLineBlock: empty) {
                perform(edit)
            }
        }

        func indent(_ delta: Int) {
            guard let view = textView,
                  let edit = RichText.indent(by: delta, in: view.textStorage, selection: view.selectedRange) else { return }
            perform(edit)
        }

        func insertRule() {
            guard let view = textView,
                  let edit = RichText.insertRule(in: view.textStorage, selection: view.selectedRange) else { return }
            perform(edit)
        }

        func hideKeyboard() { textView?.resignFirstResponder() }

        // MARK: Checkboxes

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = textView else { return }
            let point = gesture.location(in: view)
            guard let position = view.closestPosition(to: point) else { return }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            guard let box = RichText.checkboxLocation(near: offset, in: view.textStorage),
                  let start = view.position(from: view.beginningOfDocument, offset: box),
                  let end = view.position(from: start, offset: 1),
                  let range = view.textRange(from: start, to: end),
                  view.firstRect(for: range).insetBy(dx: -12, dy: -8).contains(point),
                  var edit = RichText.toggleCheckbox(in: view.textStorage, at: box) else { return }
            edit.selection = view.selectedRange  // ticking doesn't change the text's length
            perform(edit)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        // MARK: Styling

        /// Replace the whole text (semantic attributes only; styled here), keeping the scroll position.
        private func replaceAll(_ text: NSAttributedString, selection: NSRange, styled isStyled: Bool = false) {
            guard let view = textView else { return }
            isApplying = true
            defer { isApplying = false }
            let offset = view.contentOffset
            let styled = isStyled ? text : NoteStyle.styled(text, width: view.lineWidth, traits: view.traitCollection)
            view.textStorage.beginEditing()
            view.textStorage.setAttributedString(styled)
            view.textStorage.endEditing()
            let length = view.textStorage.length
            let location = min(selection.location, length)
            view.selectedRange = NSRange(location: location, length: min(selection.length, length - location))
            view.layoutIfNeeded()
            view.setContentOffset(offset, animated: false)
            view.scrollRangeToVisible(view.selectedRange)
        }

        /// Set the styling of the text from its semantic attributes, leaving the characters alone.
        private func restyle(_ semantic: NSAttributedString) {
            guard let view = textView else { return }
            let styled = NoteStyle.styled(semantic, width: view.lineWidth, traits: view.traitCollection)
            let storage = view.textStorage
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
        }

        /// After a width or appearance change: rules and checkboxes drawn anew.
        func restyle() {
            guard let view = textView, view.markedTextRange == nil else { return }
            normalize()
            updateTyping(at: view.selectedRange.location)
        }
    }
}

/// The text view, telling its coordinator when the line width or appearance changes.
final class NoteTextView: UITextView {
    var onLayoutChange: (() -> Void)?
    private var lastWidth: CGFloat = 0

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (view: NoteTextView, _: UITraitCollection) in
            view.onLayoutChange?()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Width available to a line of text.
    var lineWidth: CGFloat {
        let width = bounds.width - textContainerInset.left - textContainerInset.right - 2 * textContainer.lineFragmentPadding
        return width > 50 ? width : 300
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            // Not while laying out: restyling changes the text storage.
            Task { @MainActor [weak self] in self?.onLayoutChange?() }
        }
    }
}

/// Fonts, colours, indents and images for the note's semantic attributes.
@MainActor
private enum NoteStyle {
    static func styled(_ semantic: NSAttributedString, width: CGFloat, traits: UITraitCollection) -> NSAttributedString {
        let out = NSMutableAttributedString(string: semantic.string)
        let ns = semantic.string as NSString
        semantic.enumerateAttributes(in: NSRange(location: 0, length: semantic.length)) { attributes, range, _ in
            let block = RichText.decode(attributes[RichText.blockKey] as? String)
            let style = InlineStyle(rawValue: (attributes[RichText.styleKey] as? Int) ?? 0)
            var styled = textAttributes(block, style, traits: traits)
            if let link = attributes[RichText.linkKey] as? String {
                styled[.link] = URL(string: link) ?? link
            }
            if attributes[RichText.rawKey] != nil { styled[.foregroundColor] = UIColor.secondaryLabel }
            if attributes[RichText.markerKey] != nil {
                styled = markerAttributes(block, traits: traits)
                // The image stands on the attachment character; the tab after it keeps the plain marker look.
                var i = range.location
                while i < NSMaxRange(range) {
                    var piece = styled
                    if ns.character(at: i) == 0xFFFC, let image = attachment(block, width: width, traits: traits) {
                        piece[.attachment] = image
                    }
                    for (key, value) in semanticKeys(attributes) { piece[key] = value }
                    out.setAttributes(piece, range: NSRange(location: i, length: 1))
                    i += 1
                }
                return
            }
            for (key, value) in semanticKeys(attributes) { styled[key] = value }
            out.setAttributes(styled, range: range)
        }
        return out
    }

    private static func semanticKeys(_ attributes: [NSAttributedString.Key: Any]) -> [(NSAttributedString.Key, Any)] {
        [RichText.blockKey, RichText.markerKey, RichText.styleKey, RichText.linkKey, RichText.rawKey]
            .compactMap { key in attributes[key].map { (key, $0) } }
    }

    static func typingAttributes(_ block: RichBlock, _ style: InlineStyle, traits: UITraitCollection) -> [NSAttributedString.Key: Any] {
        var attributes = textAttributes(block == .rule ? .body : block, style, traits: traits)
        attributes[RichText.blockKey] = RichText.encode(block == .rule ? .body : block)
        attributes[RichText.styleKey] = style.rawValue
        return attributes
    }

    private static func body(_ traits: UITraitCollection) -> UIFont {
        .preferredFont(forTextStyle: .body, compatibleWith: traits)
    }

    private static func textAttributes(_ block: RichBlock, _ style: InlineStyle, traits: UITraitCollection) -> [NSAttributedString.Key: Any] {
        var font: UIFont = switch block {
        case .heading(1): .preferredFont(forTextStyle: .title1, compatibleWith: traits).withTraits(.traitBold)
        case .heading(2): .preferredFont(forTextStyle: .title2, compatibleWith: traits).withTraits(.traitBold)
        case .heading(3): .preferredFont(forTextStyle: .title3, compatibleWith: traits).withTraits(.traitBold)
        case .heading: .preferredFont(forTextStyle: .headline, compatibleWith: traits)
        case .raw: .monospacedSystemFont(ofSize: body(traits).pointSize * 0.9, weight: .regular)
        default: body(traits)
        }
        var color = UIColor.label
        var attributes: [NSAttributedString.Key: Any] = [:]
        if style.contains(.code) {
            font = .monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: style.contains(.bold) ? .bold : .regular)
            attributes[.backgroundColor] = UIColor.secondarySystemFill
        } else {
            if style.contains(.bold) { font = font.withTraits(.traitBold) }
            if style.contains(.italic) { font = font.withTraits(.traitItalic) }
        }
        if style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        switch block {
        case .check(_, true):
            color = .secondaryLabel
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        case .quote, .raw:
            color = .secondaryLabel
        default:
            break
        }
        attributes[.font] = font
        attributes[.foregroundColor] = color
        attributes[.paragraphStyle] = paragraph(block, traits: traits)
        return attributes
    }

    private static func markerAttributes(_ block: RichBlock, traits: UITraitCollection) -> [NSAttributedString.Key: Any] {
        let font = UIFont.monospacedDigitSystemFont(ofSize: body(traits).pointSize, weight: .semibold)
        return [.font: font, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: paragraph(block, traits: traits)]
    }

    private static func paragraph(_ block: RichBlock, traits: UITraitCollection) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacing = 4
        let size = body(traits).pointSize
        switch block {
        case .heading(let level):
            p.paragraphSpacingBefore = level <= 2 ? 10 : 6
        case .bullet, .numbered, .check:
            let indent = CGFloat(block.indent) * size * 1.4
            let marker = size * 1.8
            p.firstLineHeadIndent = indent
            p.headIndent = indent + marker
            p.tabStops = [NSTextTab(textAlignment: .natural, location: indent + marker)]
            p.defaultTabInterval = marker
            p.paragraphSpacing = 3
        case .quote:
            p.headIndent = size
            p.tabStops = [NSTextTab(textAlignment: .natural, location: size)]
        case .rule:
            p.paragraphSpacingBefore = 4
        default:
            break
        }
        return p
    }

    // MARK: Images

    private static var cache: [String: NSTextAttachment] = [:]

    private static func attachment(_ block: RichBlock, width: CGFloat, traits: UITraitCollection) -> NSTextAttachment? {
        let size = body(traits).pointSize
        let key = "\(RichText.encode(block.withoutIndent))-\(Int(width))-\(size)-\(traits.userInterfaceStyle.rawValue)"
        if let cached = cache[key] { return cached }
        let font = body(traits)
        let attachment = NSTextAttachment()
        switch block {
        case .check(_, let checked):
            let config = UIImage.SymbolConfiguration(pointSize: size * 1.05, weight: .regular)
            let color = (checked ? UIColor.tintColor : UIColor.tertiaryLabel).resolvedColor(with: traits)
            guard let image = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle", withConfiguration: config)?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return nil }
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2,
                                       width: image.size.width, height: image.size.height)
        case .quote:
            let bar = CGSize(width: 3, height: font.lineHeight)
            let color = UIColor.tertiaryLabel.resolvedColor(with: traits)
            attachment.image = UIGraphicsImageRenderer(size: bar).image { _ in
                color.setFill()
                UIBezierPath(roundedRect: CGRect(origin: .zero, size: bar), cornerRadius: 1.5).fill()
            }
            attachment.bounds = CGRect(x: 0, y: font.descender, width: bar.width, height: bar.height)
        case .rule:
            let line = CGSize(width: max(20, width - 8), height: 12)
            let color = UIColor.separator.resolvedColor(with: traits)
            attachment.image = UIGraphicsImageRenderer(size: line).image { _ in
                color.setFill()
                UIRectFill(CGRect(x: 0, y: line.height / 2 - 0.5, width: line.width, height: 1))
            }
            attachment.bounds = CGRect(origin: CGPoint(x: 0, y: font.descender), size: line)
        default:
            return nil
        }
        cache[key] = attachment
        return attachment
    }
}

private extension RichBlock {
    /// For caching images: the indent doesn't change them.
    var withoutIndent: RichBlock {
        switch self {
        case .check(_, let checked): .check(indent: 0, checked: checked)
        default: self
        }
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)) else { return self }
        return UIFont(descriptor: descriptor, size: 0)
    }
}

// MARK: - Format bar

/// The formatting bar above the keyboard: a floating, rounded bar with some space around it, scrolling
/// sideways when its buttons don't fit; "hide keyboard" stays at its end.
private final class FormatBar: UIView {
    private weak var coordinator: RichNoteView.Coordinator?
    private var buttons: [Kind: UIButton] = [:]
    private let height: CGFloat = 64

    private enum Kind: Hashable { case bold, italic, strikethrough, bullet, numbered, check, style }

    init(coordinator: RichNoteView.Coordinator) {
        self.coordinator = coordinator
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 64))
        autoresizingMask = .flexibleWidth
        backgroundColor = .clear
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }

    private func build() {
        let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        background.layer.cornerRadius = 22
        background.layer.cornerCurve = .continuous
        background.clipsToBounds = true
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.contentInset = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let styleButton = button("textformat", String(localized: "Text style"), .style, nil)
        styleButton.menu = UIMenu(children: [
            UIAction(title: String(localized: "Title"), image: UIImage(systemName: "textformat.size.larger")) { [weak self] _ in self?.coordinator?.setLines(.heading(1)) },
            UIAction(title: String(localized: "Heading"), image: UIImage(systemName: "textformat.size")) { [weak self] _ in self?.coordinator?.setLines(.heading(2)) },
            UIAction(title: String(localized: "Subheading"), image: UIImage(systemName: "textformat.size.smaller")) { [weak self] _ in self?.coordinator?.setLines(.heading(3)) },
            UIAction(title: String(localized: "Body"), image: UIImage(systemName: "text.alignleft")) { [weak self] _ in self?.coordinator?.setLines(.body) },
            UIAction(title: String(localized: "Quote"), image: UIImage(systemName: "text.quote")) { [weak self] _ in self?.coordinator?.setLines(.quote) },
        ])
        styleButton.showsMenuAsPrimaryAction = true
        let items: [UIView] = [
            styleButton,
            button("bold", String(localized: "Bold"), .bold) { $0.toggle(.bold) },
            button("italic", String(localized: "Italic"), .italic) { $0.toggle(.italic) },
            button("strikethrough", String(localized: "Strikethrough"), .strikethrough) { $0.toggle(.strikethrough) },
            divider(),
            button("checklist", String(localized: "Checklist"), .check) { $0.setLines(.check) },
            button("list.bullet", String(localized: "Bulleted list"), .bullet) { $0.setLines(.bullet) },
            button("list.number", String(localized: "Numbered list"), .numbered) { $0.setLines(.numbered) },
            button("decrease.indent", String(localized: "Outdent"), nil) { $0.indent(-1) },
            button("increase.indent", String(localized: "Indent"), nil) { $0.indent(1) },
            divider(),
            button("minus", String(localized: "Line"), nil) { $0.insertRule() },
        ]
        items.forEach(stack.addArrangedSubview)

        let hide = button("keyboard.chevron.compact.down", String(localized: "Hide keyboard"), nil) { $0.hideKeyboard() }
        hide.translatesAutoresizingMaskIntoConstraints = false
        let edge = divider()
        edge.translatesAutoresizingMaskIntoConstraints = false
        background.contentView.addSubview(scroll)
        background.contentView.addSubview(edge)
        background.contentView.addSubview(hide)

        NSLayoutConstraint.activate([
            // Space around the bar: off the screen edges and off the keyboard.
            background.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 12),
            background.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),
            background.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            background.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),

            scroll.leadingAnchor.constraint(equalTo: background.contentView.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: background.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.contentView.bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: edge.leadingAnchor, constant: -2),
            edge.centerYAnchor.constraint(equalTo: background.contentView.centerYAnchor),
            edge.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -2),
            hide.trailingAnchor.constraint(equalTo: background.contentView.trailingAnchor, constant: -6),
            hide.centerYAnchor.constraint(equalTo: background.contentView.centerYAnchor),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    private func button(_ symbol: String, _ label: String, _ kind: Kind?,
                        _ action: (@MainActor @Sendable (RichNoteView.Coordinator) -> Void)?) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        config.baseForegroundColor = .label
        config.background.cornerRadius = 12
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        if let action {
            button.addAction(UIAction { [weak self] _ in
                guard let coordinator = self?.coordinator else { return }
                action(coordinator)
            }, for: .primaryActionTriggered)
        }
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 42),
            button.heightAnchor.constraint(equalToConstant: 40),
        ])
        if let kind { buttons[kind] = button }
        return button
    }

    private func divider() -> UIView {
        let view = UIView()
        view.backgroundColor = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 1),
            view.heightAnchor.constraint(equalToConstant: 22),
        ])
        return view
    }

    /// Highlight the buttons for the formatting at the cursor.
    func update(block: RichBlock, style: InlineStyle) {
        let active: [Kind: Bool] = [
            .bold: style.contains(.bold),
            .italic: style.contains(.italic),
            .strikethrough: style.contains(.strikethrough),
            .bullet: { if case .bullet = block { true } else { false } }(),
            .numbered: { if case .numbered = block { true } else { false } }(),
            .check: { if case .check = block { true } else { false } }(),
            .style: { switch block { case .heading, .quote: true; default: false } }(),
        ]
        for (kind, button) in buttons {
            let on = active[kind] ?? false
            button.configuration?.background.backgroundColor = on ? .tertiarySystemFill : .clear
            button.configuration?.baseForegroundColor = on ? .tintColor : .label
            button.isSelected = false
            button.accessibilityTraits = on ? [.button, .selected] : .button
        }
    }
}
