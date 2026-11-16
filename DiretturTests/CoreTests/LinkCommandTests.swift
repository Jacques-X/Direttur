import XCTest
@testable import Direttur

final class LinkCommandTests: XCTestCase {

    private func parse(_ string: String) throws -> LinkCommand {
        try LinkCommand.parse(try XCTUnwrap(URL(string: string)))
    }

    func testWindowStripAndSystemActions() throws {
        XCTAssertEqual(try parse("direttur://window/left-half"), .action(.window(.leftHalf)))
        XCTAssertEqual(try parse("direttur://window/next-display"), .action(.window(.moveToNextDisplay)))
        XCTAssertEqual(try parse("direttur://window/move-to-prev-display"), .action(.window(.moveToPrevDisplay)))
        XCTAssertEqual(try parse("direttur://strip/overview"), .action(.strip(.toggleOverview)))
        XCTAssertEqual(try parse("direttur://strip/focus-left"), .action(.strip(.focusLeft)))
        XCTAssertEqual(try parse("direttur://system/mission-control"), .action(.system(.missionControl)))
    }

    func testNamesIgnoreCase() throws {
        XCTAssertEqual(try parse("direttur://Window/Left-Half"), .action(.window(.leftHalf)))
    }

    func testPauseShelfTextAndSettings() throws {
        XCTAssertEqual(try parse("direttur://pause"), .pause)
        XCTAssertEqual(try parse("direttur://resume"), .resume)
        XCTAssertEqual(try parse("direttur://toggle-pause"), .action(.pause))
        XCTAssertEqual(try parse("direttur://grab-text"), .action(.grabText))
        XCTAssertEqual(try parse("direttur://shelf/toggle"), .action(.toggleShelf))
        XCTAssertEqual(try parse("direttur://shelf/open"), .shelfOpen)
        XCTAssertEqual(try parse("direttur://shelf/add?text=Hello%20there"), .shelfAddText("Hello there"))
        XCTAssertEqual(try parse("direttur://shelf/add?url=https://example.com/a"),
                       .shelfAddURL(URL(string: "https://example.com/a")!))
        XCTAssertEqual(try parse("direttur://settings"), .settings(pane: nil))
        XCTAssertEqual(try parse("direttur://settings/shortcuts"), .settings(pane: "shortcuts"))
        XCTAssertEqual(try parse("direttur://module/strip/toggle"), .module("strip", .toggle))
    }

    func testFilesConvertAndMerge() throws {
        XCTAssertEqual(try parse("direttur://shelf/add?file=/tmp/a%20b.pdf"),
                       .shelfAddFiles([URL(fileURLWithPath: "/tmp/a b.pdf")]))
        XCTAssertEqual(try parse("direttur://convert?to=JPEG&file=/tmp/a.png"),
                       .convert(files: [URL(fileURLWithPath: "/tmp/a.png")], target: .jpg))
        XCTAssertEqual(try parse("direttur://merge?file=/tmp/a.pdf&file=/tmp/b.png"),
                       .merge([URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.png")]))
    }

    func testOnlyFileRoutesNeedPermission() throws {
        XCTAssertEqual(try parse("direttur://window/maximize").safety, .harmless)
        XCTAssertEqual(try parse("direttur://shelf/add?text=x").safety, .harmless)
        XCTAssertEqual(try parse("direttur://shelf/add?file=/tmp/x").safety, .touchesFiles)
        XCTAssertEqual(try parse("direttur://convert?to=png&file=/tmp/x.jpg").safety, .touchesFiles)
        XCTAssertEqual(try parse("direttur://merge?file=/tmp/a.pdf&file=/tmp/b.pdf").safety, .touchesFiles)
    }

    func testBadLinksAreRejected() {
        for bad in ["https://window/left-half", "direttur://", "direttur://window", "direttur://window/sideways",
                    "direttur://system/none", "direttur://launch-rockets", "direttur://merge?file=/tmp/a.pdf",
                    "direttur://convert?file=/tmp/a.pdf", "direttur://convert?to=xyz&file=/tmp/a.pdf",
                    "direttur://module/strip", "direttur://module/rocket/on", "direttur://shelf/add"] {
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
        for link in ["direttur://module/keyboard/off", "direttur://module/input/toggle", "direttur://pause",
                     "direttur://resume", "direttur://toggle-pause"] {
            XCTAssertEqual(try parse(link).safety, .changesSettings, link)
        }
        for link in ["direttur://system/paste", "direttur://system/copy", "direttur://system/middle-click",
                     "direttur://system/back"] {
            XCTAssertEqual(try parse(link).safety, .sendsInput, link)
        }
        for link in ["direttur://system/mission-control", "direttur://system/next-space",
                     "direttur://strip/overview", "direttur://settings", "direttur://shelf/toggle"] {
            XCTAssertEqual(try parse(link).safety, .harmless, link)
        }
    }

    func testTheLogKeepsTheRouteButNotTheValues() throws {
        let url = try XCTUnwrap(URL(string: "direttur://shelf/add?text=my%20secret%20note"))
        let logged = LinkCommand.loggableRoute(of: url)
        XCTAssertEqual(logged, "direttur://shelf/add?…")
        XCTAssertFalse(logged.contains("secret"))
        XCTAssertEqual(LinkCommand.loggableRoute(of: try XCTUnwrap(URL(string: "direttur://window/left-half"))),
                       "direttur://window/left-half")
    }
}
