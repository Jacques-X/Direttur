import XCTest
@testable import Direttur

@MainActor
final class ShelfSelectionTests: XCTestCase {

    private let ids = (0..<5).map { _ in UUID() }

    func testAClickSelectsOnlyThatItem() {
        let result = ShelfSelection.click(ids[2], command: false, shift: false,
                                          selection: [ids[0], ids[1]], anchor: ids[0], order: ids)
        XCTAssertEqual(result, .init(selection: [ids[2]], anchor: ids[2]))
    }

    func testCommandClickAddsAndRemoves() {
        var result = ShelfSelection.click(ids[3], command: true, shift: false,
                                          selection: [ids[0]], anchor: ids[0], order: ids)
        XCTAssertEqual(result.selection, [ids[0], ids[3]])
        result = ShelfSelection.click(ids[0], command: true, shift: false,
                                      selection: result.selection, anchor: result.anchor, order: ids)
        XCTAssertEqual(result.selection, [ids[3]])
    }

    func testShiftClickSelectsTheRangeEitherWay() {
        let forward = ShelfSelection.click(ids[3], command: false, shift: true,
                                           selection: [ids[1]], anchor: ids[1], order: ids)
        XCTAssertEqual(forward.selection, Set(ids[1...3]))
        XCTAssertEqual(forward.anchor, ids[1], "The range keeps its starting point")
        let backward = ShelfSelection.click(ids[0], command: false, shift: true,
                                            selection: forward.selection, anchor: forward.anchor, order: ids)
        XCTAssertEqual(backward.selection, Set(ids[0...1]))
    }

    func testABoxSelectsWhatItTouches() {
        let result = ShelfSelection.box(touching: [ids[3], ids[1]], base: [], anchor: ids[0], order: ids)
        XCTAssertEqual(result.selection, [ids[1], ids[3]])
        XCTAssertEqual(result.anchor, ids[1], "The leftmost touched item becomes the anchor")
    }

    func testABoxWithCommandOrShiftAddsToTheSelection() {
        let result = ShelfSelection.box(touching: [ids[4]], base: [ids[0]], anchor: ids[0], order: ids)
        XCTAssertEqual(result.selection, [ids[0], ids[4]])
    }

    func testAnEmptyBoxKeepsTheAnchor() {
        let result = ShelfSelection.box(touching: [], base: [], anchor: ids[2], order: ids)
        XCTAssertEqual(result, .init(selection: [], anchor: ids[2]))
    }

    func testShiftClickWithoutAStartSelectsOne() {
        let result = ShelfSelection.click(ids[4], command: false, shift: true, selection: [], anchor: nil, order: ids)
        XCTAssertEqual(result.selection, [ids[4]])
    }

    // MARK: - Results next to their source

    func testConvertedFilesGoRightAfterTheirSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-after-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        func make(_ name: String) throws -> URL {
            let url = files.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            return url
        }
        let store = ShelfStore(directory: root.appendingPathComponent("Shelf"))
        let first = try XCTUnwrap(store.addFile(try make("a.png")))
        let second = try XCTUnwrap(store.addFile(try make("b.png")))
        // Newest first: b, a.
        XCTAssertEqual(store.items.map(\.id), [second.id, first.id])

        let converted = try XCTUnwrap(store.addFile(try make("b.jpg"), after: second.id))
        XCTAssertEqual(store.items.map(\.id), [second.id, converted.id, first.id])
        XCTAssertEqual(store.itemID(forFile: files.appendingPathComponent("b.jpg")), converted.id)

        let loose = try XCTUnwrap(store.addFile(try make("c.png"), after: nil))
        XCTAssertEqual(store.items.first?.id, loose.id, "Without a source it goes first")
    }

    func testDraggingAnItemOfASelectionCarriesTheWholeSelectionInTrayOrder() {
        let set: Set<UUID> = [ids[3], ids[1], ids[4]]
        XCTAssertEqual(ShelfSelection.dragSet(grabbed: ids[3], selection: set, order: ids), [ids[1], ids[3], ids[4]])
    }

    func testDraggingAnUnselectedItemCarriesOnlyThatItem() {
        XCTAssertEqual(ShelfSelection.dragSet(grabbed: ids[0], selection: [ids[1], ids[2]], order: ids), [ids[0]])
    }

    func testASelectionOfOneDragsJustThatItem() {
        XCTAssertEqual(ShelfSelection.dragSet(grabbed: ids[2], selection: [ids[2]], order: ids), [ids[2]])
        XCTAssertEqual(ShelfSelection.dragSet(grabbed: ids[2], selection: [], order: ids), [ids[2]])
    }
}
