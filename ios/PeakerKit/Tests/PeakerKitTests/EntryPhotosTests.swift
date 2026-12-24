import Foundation
import Testing
@testable import PeakerKit

struct EntryPhotosTests {
    @Test func findsLocalPhotos() {
        let body = """
        # Matterhorn
        ![](Photos/2026-08-14%20Matterhorn.heic)
        Text with ![inline](Photos/b.jpg "title") and ![web](https://x.org/a.jpg).
        ![](<Photos/c d.png>) ![](Photos/2026-08-14%20Matterhorn.heic)
        ![not closed](Photos/x.jpg
        """
        #expect(EntryPhotos.paths(in: body) == ["Photos/2026-08-14 Matterhorn.heic", "Photos/b.jpg", "Photos/c d.png"])
        #expect(EntryPhotos.paths(in: "no photos [link](a.jpg)") == [])
    }

    @Test func linksAreEncoded() {
        #expect(EntryPhotos.link("Photos/2026-08-14 Piz (Bernina).heic") == "![](Photos/2026-08-14%20Piz%20%28Bernina%29.heic)")
        #expect(EntryPhotos.paths(in: EntryPhotos.link("Photos/a (1) ü.heic")) == ["Photos/a (1) ü.heic"])
    }

    @Test func appendsAtTheEnd() {
        #expect(EntryPhotos.appending(["Photos/a.heic"], to: "") == "![](Photos/a.heic)\n")
        #expect(EntryPhotos.appending(["Photos/a.heic", "Photos/b.heic"], to: "# Day\nNice.\n\n")
                == "# Day\nNice.\n\n![](Photos/a.heic)\n![](Photos/b.heic)\n")
        // Next to the photos already at the end.
        #expect(EntryPhotos.appending(["Photos/b.heic"], to: "Nice.\n\n![](Photos/a.heic)\n")
                == "Nice.\n\n![](Photos/a.heic)\n![](Photos/b.heic)\n")
        #expect(EntryPhotos.appending([], to: "x") == "x")
    }

    @Test func removesPhotos() {
        let body = "Nice.\n\n![](Photos/a.heic)\n\n![](Photos/b.heic)\nSee ![](Photos/a.heic) here."
        #expect(EntryPhotos.removing("Photos/a.heic", from: body) == "Nice.\n\n![](Photos/b.heic)\nSee  here.")
        #expect(EntryPhotos.removing("Photos/c.heic", from: body) == body)
        let encoded = EntryPhotos.appending(["Photos/a b.heic"], to: "Nice.")
        #expect(EntryPhotos.removing("Photos/a b.heic", from: encoded) == "Nice.\n")
    }

    @Test func textLeavesOutPhotoLines() {
        let body = "Nice.\n![](Photos/a.heic) ![](Photos/b.heic)\n![web](https://x.org/a.jpg)\nSee ![](Photos/a.heic)"
        #expect(EntryPhotos.text(of: body) == "Nice.\n![web](https://x.org/a.jpg)\nSee ![](Photos/a.heic)")
    }

    @Test func movesPhotos() {
        let body = "One\n![a](Photos/a%20x.heic)\nTwo ![](https://x.org/w.jpg)\n![](Photos/b.heic) ![](photos:cloud/C)\n![](Photos/b.heic)\nEnd\n"
        let last = EntryPhotos.moving("Photos/a x.heic", to: 2, in: body)
        #expect(last == "One\n![](Photos/b.heic)\nTwo ![](https://x.org/w.jpg)\n![](photos:cloud/C) ![a](Photos/a%20x.heic)\n![](Photos/b.heic)\nEnd\n")
        #expect(EntryPhotos.paths(in: last) == ["Photos/b.heic", "photos:cloud/C", "Photos/a x.heic"])
        #expect(EntryPhotos.moving("Photos/a x.heic", to: 0, in: last) == body)
        // Nothing to move.
        #expect(EntryPhotos.moving("Photos/a x.heic", to: 0, in: body) == body)
        #expect(EntryPhotos.moving("Photos/a x.heic", to: 3, in: body) == body)
        #expect(EntryPhotos.moving("Photos/none.heic", to: 1, in: body) == body)
    }

    @Test func uniqueNames() {
        #expect(EntryPhotos.uniqueFileName(stem: "Day", fileExtension: "heic", existing: []) == "Day.heic")
        #expect(EntryPhotos.uniqueFileName(stem: "Day", fileExtension: "heic", existing: ["day.HEIC", "Day 2.heic"])
                == "Day 3.heic")
    }

    @Test func linksToLibraryPhotos() throws {
        for photo in [EntryPhotos.LibraryPhoto.cloud("9F983DBA-EC35:001:AbC+/d(1)=%20"), .local("9F983DBA-EC35/L0/001")] {
            let body = EntryPhotos.appending([photo.path], to: "Nice.")
            #expect(EntryPhotos.paths(in: body) == [photo.path])
            #expect(EntryPhotos.text(of: body) == "Nice.\n\n")
            #expect(EntryPhotos.LibraryPhoto(path: photo.path) == photo)
            #expect(EntryPhotos.LibraryPhoto(url: try #require(photo.url)) == photo)
            #expect(EntryPhotos.removing(photo.path, from: body) == "Nice.\n")
        }
        #expect(EntryPhotos.link("photos:local/A/L0/001") == "![](photos:local/A/L0/001)")
        #expect(EntryPhotos.LibraryPhoto(path: "Photos/a.heic") == nil)
        #expect(EntryPhotos.LibraryPhoto(url: URL(fileURLWithPath: "/x/Photos/a.heic")) == nil)
    }

    @Test func findsUnusedFiles() {
        let texts = [
            "![](Photos/2026-08-14%20Piz%20%28Bernina%29.heic)\nand ![](<Photos/c d.png>)",
            "[a link](Photos/linked.jpg) ![[Wiki.heic]] <img src=\"Photos/html.jpg\">",
            "100% steep, see ![](photos/Other%20Case.HEIC)",
            "---\ncover: Photos/front.heic\n---\n",
        ]
        let used = ["2026-08-14 Piz (Bernina).heic", "c d.png", "linked.jpg", "Wiki.heic", "html.jpg", "other case.heic",
                    "front.heic"]
        #expect(EntryPhotos.unused(files: used + ["left.heic", "2026-08-14 Piz.heic"], texts: texts)
                == ["left.heic", "2026-08-14 Piz.heic"])
        #expect(EntryPhotos.unused(files: ["a.heic"], texts: []) == ["a.heic"])
        // Composed and decomposed accents are the same name.
        #expect(EntryPhotos.unused(files: ["Gru\u{308}n.heic"], texts: ["![](Photos/Gr%C3%BCn.heic)"]).isEmpty)
    }
}
