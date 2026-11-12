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
}
