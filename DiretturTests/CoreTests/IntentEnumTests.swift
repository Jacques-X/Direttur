import XCTest
@testable import Direttur

/// The Shortcuts parameter enums are written out in full (the App Intents build step reads them from the
/// source), so these tests keep them in step with the enums they mirror.
final class IntentEnumTests: XCTestCase {

    func testWindowOptionsMirrorWindowActions() {
        XCTAssertEqual(Set(WindowActionOption.allCases.map(\.rawValue)), Set(WindowAction.allCases.map(\.rawValue)))
        XCTAssertEqual(WindowActionOption.allCases.count, WindowAction.allCases.count)
        for option in WindowActionOption.allCases {
            XCTAssertNotNil(WindowAction(rawValue: option.rawValue), option.rawValue)
        }
    }

    func testStripOptionsAreEveryStripActionExceptSwipe() {
        let expected = Set(StripAction.allCases.map(\.rawValue)).subtracting([StripAction.swipe.rawValue])
        XCTAssertEqual(Set(StripActionOption.allCases.map(\.rawValue)), expected)
    }

    func testSystemOptionsAreEveryButtonActionExceptNone() {
        let expected = Set(MouseButtonAction.allCases.map(\.rawValue)).subtracting([MouseButtonAction.none.rawValue])
        XCTAssertEqual(Set(SystemActionOption.allCases.map(\.rawValue)), expected)
    }

    func testConvertOptionsMirrorConvertTargets() {
        XCTAssertEqual(Set(ConvertTargetOption.allCases.map(\.rawValue)), Set(ConvertTarget.allCases.map(\.rawValue)))
    }

    func testEveryCaseHasATitle() {
        XCTAssertEqual(WindowActionOption.caseDisplayRepresentations.count, WindowActionOption.allCases.count)
        XCTAssertEqual(StripActionOption.caseDisplayRepresentations.count, StripActionOption.allCases.count)
        XCTAssertEqual(SystemActionOption.caseDisplayRepresentations.count, SystemActionOption.allCases.count)
        XCTAssertEqual(ConvertTargetOption.caseDisplayRepresentations.count, ConvertTargetOption.allCases.count)
        XCTAssertEqual(ModuleChoice.caseDisplayRepresentations.count, ModuleChoice.allCases.count)
    }

    func testModuleAndSwitchChoicesMatchLinks() {
        XCTAssertEqual(Set(ModuleChoice.allCases.map(\.rawValue)), Set(LinkCommand.modules))
        for choice in SwitchChoice.allCases {
            XCTAssertNotNil(LinkCommand.Switch(rawValue: choice.rawValue), choice.rawValue)
        }
    }
}
