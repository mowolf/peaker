import Foundation

/// Photos of a peak book entry: image files in the peak book's `Photos` folder, linked from the entry's Markdown
/// body as images on their own lines (`![](Photos/2026-08-14%20Matterhorn.heic)`), so they show in any Markdown
/// editor too. The links are the only record of which photos belong to an entry. A link can also lead to a photo in the
/// photo library (`LibraryPhoto`), without a copy; only the app shows those.
public enum EntryPhotos {
    /// Folder for photos, next to the entries (shown in the Files app, backed up with them).
    public static let folder = "Photos"

    /// A photo linked in the photo library: "photos:cloud/<iCloud identifier>", or "photos:local/<identifier>" for one
    /// that isn't in iCloud (found on this device only).
    public enum LibraryPhoto: Sendable, Hashable {
        case cloud(String)
        case local(String)

        private static let cloudPrefix = "photos:cloud/", localPrefix = "photos:local/"

        /// As `paths` returns it; nil for a file's path.
        public init?(path: String) {
            if path.hasPrefix(Self.cloudPrefix) {
                self = .cloud(String(path.dropFirst(Self.cloudPrefix.count)))
            } else if path.hasPrefix(Self.localPrefix) {
                self = .local(String(path.dropFirst(Self.localPrefix.count)))
            } else {
                return nil
            }
        }

        public var path: String {
            switch self {
            case .cloud(let id): Self.cloudPrefix + id
            case .local(let id): Self.localPrefix + id
            }
        }

        /// From `url`; nil for other URLs.
        public init?(url: URL) {
            guard let path = url.absoluteString.removingPercentEncoding else { return nil }
            self.init(path: path)
        }

        /// To pass it where photos are files' URLs.
        public var url: URL? { URL(string: EntryPhotos.encode(path)) }
    }

    /// Paths of the local images the body links to, in order, without duplicates and percent-decoded
    /// ("Photos/2026-08-14 Matterhorn.heic"). Web images (`http…`) aren't photos of the entry.
    public static func paths(in body: String) -> [String] {
        var seen = Set<String>()
        return images(in: body).map(\.path).filter { path in
            guard !isRemote(path), !seen.contains(path) else { return false }
            seen.insert(path)
            return true
        }
    }

    /// The Markdown line linking a photo.
    public static func link(_ path: String) -> String {
        "![](\(encode(path)))"
    }

    /// The body with links to `paths` added at the end, each on its own line (after a blank line).
    public static func appending(_ paths: [String], to body: String) -> String {
        guard !paths.isEmpty else { return body }
        let links = paths.map(link).joined(separator: "\n")
        let trimmed = body.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        if trimmed.isEmpty { return links + "\n" }
        // Right after other photos at the end: no blank line between them.
        let lastLine = trimmed.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let separator = isPhotoLine(lastLine) ? "\n" : "\n\n"
        return trimmed + separator + links + "\n"
    }

    /// The body without the image(s) linking to `path`; a line left empty by that is removed with it.
    public static func removing(_ path: String, from body: String) -> String {
        var lines: [String] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let matches = images(in: line).filter { $0.path == path }
            guard !matches.isEmpty else { lines.append(line); continue }
            var kept = line
            for match in matches.reversed() {
                kept.removeSubrange(match.range)
            }
            if !kept.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(kept) }
        }
        // No run of blank lines left where the photo was.
        var result: [String] = []
        for line in lines {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, let last = result.last, last.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    /// The body with the photo `path` moved to `index` among the entry's photos (as `paths` lists them). Only the image
    /// links trade places; the text around them stays as it is. A repeated link to a photo stays where it is.
    public static func moving(_ path: String, to index: Int, in body: String) -> String {
        var seen = Set<String>()
        let slots = images(in: body).filter { !isRemote($0.path) && seen.insert($0.path).inserted }
        guard let from = slots.firstIndex(where: { $0.path == path }), slots.indices.contains(index), from != index
        else { return body }
        var links = slots.map { String(body[$0.range]) }
        links.insert(links.remove(at: from), at: index)
        var result = ""
        var end = body.startIndex
        for (slot, link) in zip(slots, links) {
            result += body[end..<slot.range.lowerBound]
            result += link
            end = slot.range.upperBound
        }
        return result + body[end...]
    }

    /// The body without lines that hold only local photos (for previews that show the photos apart).
    public static func text(of body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !isPhotoLine($0) }
            .joined(separator: "\n")
    }

    /// A free file name in `existing`: "<stem>.<ext>", else "<stem> 2.<ext>", … (compared without case).
    public static func uniqueFileName(stem: String, fileExtension: String, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        var name = "\(stem).\(fileExtension)"
        var n = 2
        while taken.contains(name.lowercased()) {
            name = "\(stem) \(n).\(fileExtension)"
            n += 1
        }
        return name
    }

    /// The `files` (names in the Photos folder) that none of the entries' `texts` mentions. Careful, as the others may
    /// be deleted: not only image links count, but the name anywhere in a text (a plain link, `[[name]]`, HTML),
    /// percent-encoded or not, in any case.
    public static func unused(files: [String], texts: [String]) -> [String] {
        // Fast for the usual case, where nearly every photo is linked as the app writes it.
        let linked = Set(texts.flatMap(paths(in:)))
        let left = files.filter { !linked.contains("\(folder)/\($0)") }
        guard !left.isEmpty else { return [] }
        let all = texts.flatMap { text in
            text.split(whereSeparator: \.isNewline).flatMap { line -> [String] in
                let line = String(line)
                guard line.contains("%"), let decoded = line.removingPercentEncoding else { return [line] }
                return [line, decoded]
            }
        }
        .joined(separator: "\n").lowercased()
        return left.filter { name in
            !all.contains(name.lowercased()) && !all.contains(encode(name).lowercased())
        }
    }

    // MARK: - Parsing

    struct ImageLink {
        var path: String
        var range: Range<String.Index>
    }

    /// `![alt](path)` and `![alt](<path>)`, optionally with a title (`![a](p "t")`).
    static func images(in text: String) -> [ImageLink] {
        var found: [ImageLink] = []
        var i = text.startIndex
        while let start = text[i...].range(of: "![") {
            guard let closeAlt = text[start.upperBound...].firstIndex(of: "]") else { break }
            let open = text.index(after: closeAlt)
            guard open < text.endIndex, text[open] == "(",
                  let close = text[open...].firstIndex(of: ")") else {
                i = start.upperBound
                continue
            }
            var target = text[text.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            if target.hasPrefix("<"), let end = target.firstIndex(of: ">") {
                target = String(target[target.index(after: target.startIndex)..<end])
            } else if let space = target.firstIndex(of: " ") {
                target = String(target[..<space])
            }
            if !target.isEmpty {
                found.append(ImageLink(path: target.removingPercentEncoding ?? target,
                                   range: start.lowerBound..<text.index(after: close)))
            }
            i = text.index(after: close)
        }
        return found
    }

    /// A line that holds nothing but local images.
    static func isPhotoLine(_ line: String) -> Bool {
        let images = images(in: line)
        guard !images.isEmpty, !images.contains(where: { isRemote($0.path) }) else { return false }
        var rest = line
        for image in images.reversed() { rest.removeSubrange(image.range) }
        return rest.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func isRemote(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:")
    }

    /// Spaces and brackets percent-encoded, so the link is valid Markdown everywhere.
    static func encode(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()<>[] ")
        allowed.insert(":")  // the scheme of a library photo stays readable
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }
}
