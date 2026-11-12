import XCTest
@testable import Conductor

final class LinkCommandTests: XCTestCase {

    private func parse(_ string: String) throws -> LinkCommand {
        try LinkCommand.parse(try XCTUnwrap(URL(string: string)))
    }

    func testWindowStripAndSystemActions() throws {
        XCTAssertEqual(try parse("conductor://window/left-half"), .action(.window(.leftHalf)))
        XCTAssertEqual(try parse("conductor://window/next-display"), .action(.window(.moveToNextDisplay)))
        XCTAssertEqual(try parse("conductor://window/move-to-prev-display"), .action(.window(.moveToPrevDisplay)))
        XCTAssertEqual(try parse("conductor://strip/overview"), .action(.strip(.toggleOverview)))
        XCTAssertEqual(try parse("conductor://strip/focus-left"), .action(.strip(.focusLeft)))
        XCTAssertEqual(try parse("conductor://system/mission-control"), .action(.system(.missionControl)))
    }

    func testNamesIgnoreCase() throws {
        XCTAssertEqual(try parse("conductor://Window/Left-Half"), .action(.window(.leftHalf)))
    }

    func testPauseShelfTextAndSettings() throws {
        XCTAssertEqual(try parse("conductor://pause"), .pause)
        XCTAssertEqual(try parse("conductor://resume"), .resume)
        XCTAssertEqual(try parse("conductor://toggle-pause"), .action(.pause))
        XCTAssertEqual(try parse("conductor://grab-text"), .action(.grabText))
        XCTAssertEqual(try parse("conductor://shelf/toggle"), .action(.toggleShelf))
        XCTAssertEqual(try parse("conductor://shelf/open"), .shelfOpen)
        XCTAssertEqual(try parse("conductor://shelf/add?text=Hello%20there"), .shelfAddText("Hello there"))
        XCTAssertEqual(try parse("conductor://shelf/add?url=https://example.com/a"),
                       .shelfAddURL(URL(string: "https://example.com/a")!))
        XCTAssertEqual(try parse("conductor://settings"), .settings(pane: nil))
        XCTAssertEqual(try parse("conductor://settings/shortcuts"), .settings(pane: "shortcuts"))
        XCTAssertEqual(try parse("conductor://module/strip/toggle"), .module("strip", .toggle))
    }

    func testFilesConvertAndMerge() throws {
        XCTAssertEqual(try parse("conductor://shelf/add?file=/tmp/a%20b.pdf"),
                       .shelfAddFiles([URL(fileURLWithPath: "/tmp/a b.pdf")]))
        XCTAssertEqual(try parse("conductor://convert?to=JPEG&file=/tmp/a.png"),
                       .convert(files: [URL(fileURLWithPath: "/tmp/a.png")], target: .jpg))
        XCTAssertEqual(try parse("conductor://merge?file=/tmp/a.pdf&file=/tmp/b.png"),
                       .merge([URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.png")]))
    }

    func testOnlyFileRoutesNeedPermission() throws {
        XCTAssertEqual(try parse("conductor://window/maximize").safety, .harmless)
        XCTAssertEqual(try parse("conductor://shelf/add?text=x").safety, .harmless)
        XCTAssertEqual(try parse("conductor://shelf/add?file=/tmp/x").safety, .touchesFiles)
        XCTAssertEqual(try parse("conductor://convert?to=png&file=/tmp/x.jpg").safety, .touchesFiles)
        XCTAssertEqual(try parse("conductor://merge?file=/tmp/a.pdf&file=/tmp/b.pdf").safety, .touchesFiles)
    }

    func testBadLinksAreRejected() {
        for bad in ["https://window/left-half", "conductor://", "conductor://window", "conductor://window/sideways",
                    "conductor://system/none", "conductor://launch-rockets", "conductor://merge?file=/tmp/a.pdf",
                    "conductor://convert?file=/tmp/a.pdf", "conductor://convert?to=xyz&file=/tmp/a.pdf",
                    "conductor://module/strip", "conductor://module/rocket/on", "conductor://shelf/add"] {
            XCTAssertThrowsError(try parse(bad), bad)
        }
    }

    func testEveryLinkableActionMakesALinkThatParsesBack() throws {
        var actions: [BindingAction] = WindowAction.allCases.map { .window($0) }
        actions += StripAction.allCases.map { .strip($0) }
        actions += MouseButtonAction.allCases.filter { $0 != .none }.map { .system($0) }
        actions += [.pause, .toggleShelf, .grabText]
        for action in actions {
            let link = try XCTUnwrap(LinkCommand.link(for: action), "\(action)")
            XCTAssertEqual(try LinkCommand.parse(link), .action(action), link.absoluteString)
        }
        XCTAssertNil(LinkCommand.link(for: .keystroke(KeySpec(key: "a", modifiers: []))))
    }

    func testLinksThatChangeSettingsOrSendInputNeedPermission() throws {
        for link in ["conductor://module/keyboard/off", "conductor://module/input/toggle", "conductor://pause",
                     "conductor://resume", "conductor://toggle-pause"] {
            XCTAssertEqual(try parse(link).safety, .changesSettings, link)
        }
        for link in ["conductor://system/paste", "conductor://system/copy", "conductor://system/middle-click",
                     "conductor://system/back"] {
            XCTAssertEqual(try parse(link).safety, .sendsInput, link)
        }
        for link in ["conductor://system/mission-control", "conductor://system/next-space",
                     "conductor://strip/overview", "conductor://settings", "conductor://shelf/toggle"] {
            XCTAssertEqual(try parse(link).safety, .harmless, link)
        }
    }

    func testTheLogKeepsTheRouteButNotTheValues() throws {
        let url = try XCTUnwrap(URL(string: "conductor://shelf/add?text=my%20secret%20note"))
        let logged = LinkCommand.loggableRoute(of: url)
        XCTAssertEqual(logged, "conductor://shelf/add?…")
        XCTAssertFalse(logged.contains("secret"))
        XCTAssertEqual(LinkCommand.loggableRoute(of: try XCTUnwrap(URL(string: "conductor://window/left-half"))),
                       "conductor://window/left-half")
    }
}
