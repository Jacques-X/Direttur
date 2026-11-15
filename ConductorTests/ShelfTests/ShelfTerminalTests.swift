import XCTest
@testable import Conductor

final class ShelfTerminalTests: XCTestCase {

    func testDroppedPathsAreQuotedForTheShell() {
        XCTAssertEqual(ShelfTerminal.shellQuoted("/Users/me/My Files/a.mov"), "'/Users/me/My Files/a.mov'")
        XCTAssertEqual(ShelfTerminal.shellQuoted("/tmp/it's here"), #"'/tmp/it'\''s here'"#)
        XCTAssertEqual(ShelfTerminal.shellQuoted("/tmp/$HOME `x`"), "'/tmp/$HOME `x`'")
    }

    func testClipboardEntriesOfTheSameTextAreDuplicates() {
        let a = ClipboardEntry(kind: .text, copiedAt: Date(), text: "hello")
        let b = ClipboardEntry(kind: .text, copiedAt: Date(), text: "hello")
        XCTAssertEqual(a.signature, b.signature)
        XCTAssertEqual(ClipboardEntry(kind: .files, copiedAt: Date(),
                                      fileURLs: [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]).title, "a +1")
    }

    func testBookmarksSurviveAConfigRoundTripAndOldFilesHaveNone() throws {
        var config = ShelfConfig()
        XCTAssertTrue(config.terminalBookmarks.isEmpty)
        config.terminalBookmarks = [TerminalBookmark(name: "Code", path: "/Users/me/Code")]
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ShelfConfig.self, from: data)
        XCTAssertEqual(decoded.terminalBookmarks, config.terminalBookmarks)
        let old = try JSONDecoder().decode(ShelfConfig.self, from: Data("{\"enabled\":true}".utf8))
        XCTAssertTrue(old.terminalBookmarks.isEmpty)
    }

    func testBookmarkNamesComeFromTheFolder() {
        XCTAssertEqual(TerminalBookmark.defaultName(for: "/Users/me/Projects/"), "Projects")
        XCTAssertEqual(TerminalBookmark.defaultName(for: NSHomeDirectory()), "Home")
        XCTAssertEqual(TerminalBookmark.defaultName(for: "/"), "/")
    }
}
