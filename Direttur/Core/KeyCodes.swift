import CoreGraphics

/// Bidirectional mapping between CGKeyCode values and human-readable string names.
/// Used for config serialisation and the key recorder UI.
enum KeyCodes {

    // MARK: - Name → Code

    static func code(for name: String) -> CGKeyCode? {
        // Names in the settings are already lower case; only a hand-typed one needs lowercasing.
        nameToCode[name] ?? nameToCode[name.lowercased()]
    }

    // MARK: - Code → Name

    static func name(for code: CGKeyCode) -> String? {
        codeToName[code]
    }

    // MARK: - Tables

    static let nameToCode: [String: CGKeyCode] = {
        var d: [String: CGKeyCode] = [:]
        for (code, name) in codeToName { d[name] = code }
        return d
    }()

    static let codeToName: [CGKeyCode: String] = [
        // Letters
        0:   "a",
        1:   "s",
        2:   "d",
        3:   "f",
        4:   "h",
        5:   "g",
        6:   "z",
        7:   "x",
        8:   "c",
        9:   "v",
        11:  "b",
        12:  "q",
        13:  "w",
        14:  "e",
        15:  "r",
        16:  "y",
        17:  "t",
        31:  "o",
        32:  "u",
        34:  "i",
        35:  "p",
        37:  "l",
        38:  "j",
        40:  "k",
        45:  "n",
        46:  "m",

        // Numbers
        10:  "non_us_backslash",
        18:  "1",
        19:  "2",
        20:  "3",
        21:  "4",
        22:  "6",
        23:  "5",
        24:  "equal_sign",
        25:  "9",
        26:  "7",
        27:  "hyphen",
        28:  "8",
        29:  "0",

        // Punctuation
        30:  "close_bracket",
        33:  "open_bracket",
        36:  "return",
        39:  "quote",
        41:  "semicolon",
        42:  "backslash",
        43:  "comma",
        44:  "slash",
        47:  "period",
        50:  "grave_accent_and_tilde",

        // Special
        48:  "tab",
        49:  "spacebar",
        51:  "delete_or_backspace",
        // 52 is the Enter key on some older Apple keyboards / numpad layouts
        52:  "keypad_enter_alt",
        53:  "escape",
        55:  "left_cmd",
        56:  "left_shift",
        57:  "caps_lock",
        58:  "left_option",
        59:  "left_ctrl",
        60:  "right_shift",
        61:  "right_option",
        62:  "right_ctrl",
        63:  "fn",
        64:  "f17",
        65:  "keypad_period",
        67:  "keypad_multiply",
        69:  "keypad_plus",
        71:  "keypad_num_lock",
        72:  "volume_up",
        73:  "volume_down",
        74:  "mute",
        75:  "keypad_divide",
        76:  "keypad_enter",
        78:  "keypad_hyphen",
        79:  "f18",
        80:  "f19",
        81:  "keypad_equal_sign",
        82:  "keypad_0",
        83:  "keypad_1",
        84:  "keypad_2",
        85:  "keypad_3",
        86:  "keypad_4",
        87:  "keypad_5",
        88:  "keypad_6",
        89:  "keypad_7",
        91:  "keypad_8",
        92:  "keypad_9",
        96:  "f5",
        97:  "f6",
        98:  "f7",
        99:  "f3",
        100: "f8",
        101: "f9",
        103: "f11",
        105: "f13",
        106: "f16",
        107: "f14",
        109: "f10",
        111: "f12",
        113: "f15",
        114: "insert",
        115: "home",
        116: "page_up",
        117: "delete_forward",
        118: "f4",
        119: "end",
        120: "f2",
        121: "page_down",
        122: "f1",
        123: "left",
        124: "right",
        125: "down",
        126: "up",
        // Right modifiers
        54:  "right_cmd",
    ]

    // Display name used in the key recorder UI
    static func displayName(for code: CGKeyCode) -> String {
        let sym = codeToName[code] ?? "key\(code)"
        // Prettify
        let pretty: [String: String] = [
            "left": "←", "right": "→", "up": "↑", "down": "↓",
            "return": "↩", "tab": "⇥", "spacebar": "Space",
            "delete_or_backspace": "⌫", "delete_forward": "⌦",
            "escape": "⎋", "keypad_enter_alt": "⌤", "caps_lock": "⇪",
            "left_cmd": "⌘", "right_cmd": "⌘",
            "left_shift": "⇧", "right_shift": "⇧",
            "left_option": "⌥", "right_option": "⌥",
            "left_ctrl": "⌃", "right_ctrl": "⌃",
            "page_up": "⇞", "page_down": "⇟",
            "home": "↖", "end": "↘",
        ]
        return pretty[sym] ?? sym.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func displayName(for modifiers: [String]) -> String {
        modifiers.compactMap { mod -> String? in
            switch mod.lowercased() {
            case "ctrl", "control": return "⌃"
            case "option", "opt", "alt": return "⌥"
            case "cmd", "command": return "⌘"
            case "shift": return "⇧"
            default: return nil
            }
        }.joined()
    }
}
