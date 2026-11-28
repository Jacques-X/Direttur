import AppIntents

// Generated from the config enums by a one-off script; keep in step with them (IntentEnumTests checks).

/// A window action, as a Shortcuts parameter. Mirrors `WindowAction` case for case (a test checks it); written out in full because the App Intents build step reads these tables from the source.
enum WindowActionOption: String, AppEnum {
    case leftHalf = "left_half"
    case rightHalf = "right_half"
    case topHalf = "top_half"
    case bottomHalf = "bottom_half"
    case leftThird = "left_third"
    case centerThird = "center_third"
    case rightThird = "right_third"
    case leftTwoThirds = "left_two_thirds"
    case centerTwoThirds = "center_two_thirds"
    case rightTwoThirds = "right_two_thirds"
    case leftFourth = "left_fourth"
    case centerLeftFourth = "center_left_fourth"
    case centerRightFourth = "center_right_fourth"
    case rightFourth = "right_fourth"
    case leftThreeFourths = "left_three_fourths"
    case centerThreeFourths = "center_three_fourths"
    case rightThreeFourths = "right_three_fourths"
    case topLeft = "top_left"
    case topRight = "top_right"
    case bottomLeft = "bottom_left"
    case bottomRight = "bottom_right"
    case maximize = "maximize"
    case almostMaximize = "almost_maximize"
    case maximizeHeight = "maximize_height"
    case center = "center"
    case centerHalf = "center_half"
    case makeLarger = "make_larger"
    case makeSmaller = "make_smaller"
    case makeWider = "make_wider"
    case makeNarrower = "make_narrower"
    case makeTaller = "make_taller"
    case makeShorter = "make_shorter"
    case moveLeft = "move_left"
    case moveRight = "move_right"
    case moveUp = "move_up"
    case moveDown = "move_down"
    case moveToNextDisplay = "move_to_next_display"
    case moveToPrevDisplay = "move_to_prev_display"
    case undo = "undo"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Window Action")
    static var caseDisplayRepresentations: [WindowActionOption: DisplayRepresentation] = [
        .leftHalf: DisplayRepresentation(title: "Left Half"),
        .rightHalf: DisplayRepresentation(title: "Right Half"),
        .topHalf: DisplayRepresentation(title: "Top Half"),
        .bottomHalf: DisplayRepresentation(title: "Bottom Half"),
        .leftThird: DisplayRepresentation(title: "Left Third"),
        .centerThird: DisplayRepresentation(title: "Center Third"),
        .rightThird: DisplayRepresentation(title: "Right Third"),
        .leftTwoThirds: DisplayRepresentation(title: "Left Two-Thirds"),
        .centerTwoThirds: DisplayRepresentation(title: "Center Two-Thirds"),
        .rightTwoThirds: DisplayRepresentation(title: "Right Two-Thirds"),
        .leftFourth: DisplayRepresentation(title: "Left Fourth"),
        .centerLeftFourth: DisplayRepresentation(title: "Center-Left Fourth"),
        .centerRightFourth: DisplayRepresentation(title: "Center-Right Fourth"),
        .rightFourth: DisplayRepresentation(title: "Right Fourth"),
        .leftThreeFourths: DisplayRepresentation(title: "Left Three-Fourths"),
        .centerThreeFourths: DisplayRepresentation(title: "Center Three-Fourths"),
        .rightThreeFourths: DisplayRepresentation(title: "Right Three-Fourths"),
        .topLeft: DisplayRepresentation(title: "Top Left"),
        .topRight: DisplayRepresentation(title: "Top Right"),
        .bottomLeft: DisplayRepresentation(title: "Bottom Left"),
        .bottomRight: DisplayRepresentation(title: "Bottom Right"),
        .maximize: DisplayRepresentation(title: "Maximize"),
        .almostMaximize: DisplayRepresentation(title: "Almost Maximize"),
        .maximizeHeight: DisplayRepresentation(title: "Maximize Height"),
        .center: DisplayRepresentation(title: "Center"),
        .centerHalf: DisplayRepresentation(title: "Center Half"),
        .makeLarger: DisplayRepresentation(title: "Make Larger"),
        .makeSmaller: DisplayRepresentation(title: "Make Smaller"),
        .makeWider: DisplayRepresentation(title: "Make Wider"),
        .makeNarrower: DisplayRepresentation(title: "Make Narrower"),
        .makeTaller: DisplayRepresentation(title: "Make Taller"),
        .makeShorter: DisplayRepresentation(title: "Make Shorter"),
        .moveLeft: DisplayRepresentation(title: "Move Left"),
        .moveRight: DisplayRepresentation(title: "Move Right"),
        .moveUp: DisplayRepresentation(title: "Move Up"),
        .moveDown: DisplayRepresentation(title: "Move Down"),
        .moveToNextDisplay: DisplayRepresentation(title: "Move to Next Display"),
        .moveToPrevDisplay: DisplayRepresentation(title: "Move to Prev Display"),
        .undo: DisplayRepresentation(title: "Undo"),
    ]
}

/// A strip action, as a Shortcuts parameter. Mirrors `StripAction` without `swipe`, which only makes sense on a mouse button.
enum StripActionOption: String, AppEnum {
    case focusLeft = "focus_left"
    case focusRight = "focus_right"
    case moveLeft = "move_left"
    case moveRight = "move_right"
    case cycleWidth = "cycle_width"
    case cycleWidthBack = "cycle_width_back"
    case centerWindow = "center_window"
    case jumpToFirst = "jump_to_first"
    case jumpToLast = "jump_to_last"
    case toggleFloating = "toggle_floating"
    case toggleOverview = "toggle_overview"
    case togglePin = "toggle_pin"
    case recallPinned = "recall_pinned"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Strip Action")
    static var caseDisplayRepresentations: [StripActionOption: DisplayRepresentation] = [
        .focusLeft: DisplayRepresentation(title: "Focus Left"),
        .focusRight: DisplayRepresentation(title: "Focus Right"),
        .moveLeft: DisplayRepresentation(title: "Move Window Left"),
        .moveRight: DisplayRepresentation(title: "Move Window Right"),
        .cycleWidth: DisplayRepresentation(title: "Cycle Width"),
        .cycleWidthBack: DisplayRepresentation(title: "Cycle Width (Reverse)"),
        .centerWindow: DisplayRepresentation(title: "Center Window"),
        .jumpToFirst: DisplayRepresentation(title: "Jump to First"),
        .jumpToLast: DisplayRepresentation(title: "Jump to Last"),
        .toggleFloating: DisplayRepresentation(title: "Float / Tile Window"),
        .toggleOverview: DisplayRepresentation(title: "Window Overview"),
        .togglePin: DisplayRepresentation(title: "Pin Window to Side"),
        .recallPinned: DisplayRepresentation(title: "Show Pinned Window"),
    ]
}

/// A system action, as a Shortcuts parameter. Mirrors `MouseButtonAction` without `none`.
enum SystemActionOption: String, AppEnum {
    case back = "back"
    case forward = "forward"
    case missionControl = "mission_control"
    case appExpose = "app_expose"
    case launchpad = "launchpad"
    case showDesktop = "show_desktop"
    case nextTab = "next_tab"
    case prevTab = "prev_tab"
    case middleClick = "middle_click"
    case copy = "copy"
    case paste = "paste"
    case previousSpace = "previous_space"
    case nextSpace = "next_space"
    case scrollUp = "scroll_up"
    case scrollDown = "scroll_down"
    case scrollLeft = "scroll_left"
    case scrollRight = "scroll_right"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "System Action")
    static var caseDisplayRepresentations: [SystemActionOption: DisplayRepresentation] = [
        .back: DisplayRepresentation(title: "Back"),
        .forward: DisplayRepresentation(title: "Forward"),
        .missionControl: DisplayRepresentation(title: "Mission Control"),
        .appExpose: DisplayRepresentation(title: "App Exposé"),
        .launchpad: DisplayRepresentation(title: "Launchpad"),
        .showDesktop: DisplayRepresentation(title: "Show Desktop"),
        .nextTab: DisplayRepresentation(title: "Next Tab"),
        .prevTab: DisplayRepresentation(title: "Previous Tab"),
        .middleClick: DisplayRepresentation(title: "Middle Click"),
        .copy: DisplayRepresentation(title: "Copy"),
        .paste: DisplayRepresentation(title: "Paste"),
        .previousSpace: DisplayRepresentation(title: "Previous Space"),
        .nextSpace: DisplayRepresentation(title: "Next Space"),
        .scrollUp: DisplayRepresentation(title: "Scroll Up"),
        .scrollDown: DisplayRepresentation(title: "Scroll Down"),
        .scrollLeft: DisplayRepresentation(title: "Scroll Left"),
        .scrollRight: DisplayRepresentation(title: "Scroll Right"),
    ]
}

/// A file format Convert can write, as a Shortcuts parameter. Mirrors `ConvertTarget` case for case.
enum ConvertTargetOption: String, AppEnum {
    case jpg
    case png
    case heic
    case webp
    case avif
    case tiff
    case bmp
    case gif
    case pdf
    case txt
    case docx
    case rtf
    case html
    case odt
    case mp4
    case mov
    case m4a
    case wav
    case aiff

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Format")
    static var caseDisplayRepresentations: [ConvertTargetOption: DisplayRepresentation] = [
        .jpg: DisplayRepresentation(title: "JPG"),
        .png: DisplayRepresentation(title: "PNG"),
        .heic: DisplayRepresentation(title: "HEIC"),
        .webp: DisplayRepresentation(title: "WEBP"),
        .avif: DisplayRepresentation(title: "AVIF"),
        .tiff: DisplayRepresentation(title: "TIFF"),
        .bmp: DisplayRepresentation(title: "BMP"),
        .gif: DisplayRepresentation(title: "GIF"),
        .pdf: DisplayRepresentation(title: "PDF"),
        .txt: DisplayRepresentation(title: "TXT"),
        .docx: DisplayRepresentation(title: "DOCX"),
        .rtf: DisplayRepresentation(title: "RTF"),
        .html: DisplayRepresentation(title: "HTML"),
        .odt: DisplayRepresentation(title: "ODT"),
        .mp4: DisplayRepresentation(title: "MP4"),
        .mov: DisplayRepresentation(title: "MOV"),
        .m4a: DisplayRepresentation(title: "M4A"),
        .wav: DisplayRepresentation(title: "WAV"),
        .aiff: DisplayRepresentation(title: "AIFF"),
    ]
}
