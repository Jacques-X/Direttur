import XCTest
@testable import Conductor

@MainActor
final class ShelfStoreTests: XCTestCase {

    private var directory: URL!
    private var sandbox: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-tests-\(UUID().uuidString)")
        directory = root.appendingPathComponent("Shelf")
        sandbox = root.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    private func makeFile(_ name: String, contents: String = "hello") throws -> URL {
        let url = sandbox.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testFilesAreStoredByReferenceAndNeverCopied() throws {
        let store = ShelfStore(directory: directory)
        let file = try makeFile("report.txt")
        let item = try XCTUnwrap(store.addFile(file))
        XCTAssertEqual(item.kind, .file)
        XCTAssertEqual(store.items.count, 1)
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: store.contentDirectory.path)) ?? []
        XCTAssertTrue(contents.isEmpty, "Nothing is copied into the shelf's own folder")
        XCTAssertEqual(store.resolve(item.id).url?.resolvingSymlinksInPath().path, file.resolvingSymlinksInPath().path)
    }

    func testFoldersAreRecognised() throws {
        let store = ShelfStore(directory: directory)
        let folder = sandbox.appendingPathComponent("Stuff")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(store.addFile(folder)?.kind, .folder)
    }

    func testTheSameFileIsNotAddedTwice() throws {
        let store = ShelfStore(directory: directory)
        let file = try makeFile("a.txt")
        XCTAssertNotNil(store.addFile(file))
        XCTAssertNil(store.addFile(file))
        XCTAssertEqual(store.items.count, 1)
    }

    func testMissingFilesAreNotAdded() {
        let store = ShelfStore(directory: directory)
        XCTAssertNil(store.addFile(sandbox.appendingPathComponent("nope.txt")))
    }

    func testRenamedOriginalIsFollowed() throws {
        let store = ShelfStore(directory: directory)
        let file = try makeFile("before.txt")
        let item = try XCTUnwrap(store.addFile(file))
        let renamed = sandbox.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file, to: renamed)
        let resolved = store.resolve(item.id)
        XCTAssertFalse(resolved.isMissing)
        XCTAssertEqual(resolved.url?.lastPathComponent, "after.txt")
        XCTAssertEqual(store.items.first?.title, "after.txt")
    }

    func testDeletedOriginalIsReportedMissing() throws {
        let store = ShelfStore(directory: directory)
        let file = try makeFile("gone.txt")
        let item = try XCTUnwrap(store.addFile(file))
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(store.resolve(item.id).isMissing)
    }

    func testTextIsTrimmedCappedAndDeduplicated() {
        let store = ShelfStore(directory: directory)
        XCTAssertNil(store.addText("   \n  "))
        let item = store.addText("  first line\nsecond line  ")
        XCTAssertEqual(item?.text, "first line\nsecond line")
        XCTAssertEqual(item?.title, "first line")
        XCTAssertNil(store.addText("first line\nsecond line"))
        let long = String(repeating: "x", count: ShelfStore.maxTextLength + 500)
        XCTAssertEqual(store.addText(long)?.text?.count, ShelfStore.maxTextLength)
    }

    func testLinksAreDeduplicated() throws {
        let store = ShelfStore(directory: directory)
        let url = try XCTUnwrap(URL(string: "https://example.com/page"))
        XCTAssertEqual(store.addURL(url)?.title, "example.com")
        XCTAssertNil(store.addURL(url))
    }

    func testImagesWithoutAFileAreSavedOnceAndRemovedWithTheItem() throws {
        let store = ShelfStore(directory: directory)
        let item = try XCTUnwrap(store.addImage(pngData: Data([0x89, 0x50, 0x4E, 0x47])))
        let url = try XCTUnwrap(store.resolve(item.id).url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        store.remove(item.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testNewestItemsComeFirst() {
        let store = ShelfStore(directory: directory)
        store.addText("one")
        store.addText("two")
        XCTAssertEqual(store.items.map(\.text), ["two", "one"])
    }

    func testItemsSurviveARestart() throws {
        let file = try makeFile("keep.txt")
        let first = ShelfStore(directory: directory)
        first.addFile(file)
        first.addText("note")
        let second = ShelfStore(directory: directory)
        XCTAssertEqual(second.items.count, 2)
        XCTAssertEqual(Set(second.items.map(\.kind)), [.file, .text])
    }

    func testOneDayRetentionRemovesOnlyOldItems() {
        let store = ShelfStore(directory: directory)
        let now = Date()
        store.addText("old", now: now.addingTimeInterval(-26 * 3600))
        store.addText("fresh", now: now.addingTimeInterval(-3600))
        store.applyRetention(.day, atLaunch: false, now: now)
        XCTAssertEqual(store.items.map(\.text), ["fresh"])
    }

    func testSessionRetentionClearsOnlyAtLaunch() {
        let store = ShelfStore(directory: directory)
        store.addText("a")
        store.applyRetention(.session, atLaunch: false)
        XCTAssertEqual(store.items.count, 1)
        store.applyRetention(.session, atLaunch: true)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testForeverRetentionKeepsEverything() {
        let store = ShelfStore(directory: directory)
        store.addText("a", now: Date(timeIntervalSince1970: 0))
        store.applyRetention(.forever, atLaunch: true)
        XCTAssertEqual(store.items.count, 1)
    }

    func testClearingEmptiesTheShelf() {
        let store = ShelfStore(directory: directory)
        store.addText("a")
        store.addImage(pngData: Data([1, 2, 3]))
        store.removeAll()
        XCTAssertTrue(store.items.isEmpty)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: store.contentDirectory.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty)
    }
}
