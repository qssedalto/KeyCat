import Cocoa
import Carbon

@MainActor
final class DeskCatInputCollector {

    private let store: DeskCatStatisticsStore

    private var lastMouseScroll: TimeInterval = -100
    private var lastButton: [String: TimeInterval] = [:]
    private var lastGesture: [String: TimeInterval] = [:]

    private var fingers = 0
    private var maximumFingers = 0
    private var sessionGestures = Set<String>()

    init(store: DeskCatStatisticsStore) {
        self.store = store
    }

    private var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    func resetSessions() {
        fingers = 0
        maximumFingers = 0
        sessionGestures.removeAll()
        lastMouseScroll = -100
        lastButton.removeAll()
        lastGesture.removeAll()
    }

    // Only functional keys receive individual names.
    private let functionalKeys: [Int: String] = [
        36: "Return",
        48: "Tab",
        49: "Space",
        51: "Backspace",
        53: "Escape",
        76: "Keypad Enter",
        115: "Home",
        116: "Page Up",
        117: "Forward Delete",
        119: "End",
        121: "Page Down",
        123: "Left",
        124: "Right",
        125: "Down",
        126: "Up",
        114: "Help",
        71: "Keypad Clear",
        102: "Eisu", 104: "Kana",
        105: "F13", 107: "F14", 113: "F15", 106: "F16",
        64: "F17", 79: "F18", 80: "F19", 90: "F20"
    ]

    private let specialCodes: Set<Int> = [
        57, 122, 120, 99, 118, 96, 97,
        98, 100, 101, 109, 103, 111
    ]


    // macOS virtual key codes: physical key labels.
    // Only used for combinations, never ordinary typed text.
    private let shortcutKeyNames: [Int: String] = [
        // Letters A-Z
        0: "A", 11: "B", 8: "C",
        2: "D", 14: "E", 3: "F",
        5: "G", 4: "H", 34: "I",
        38: "J", 40: "K", 37: "L",
        46: "M", 45: "N", 31: "O",
        35: "P", 12: "Q", 15: "R",
        1: "S", 17: "T", 32: "U",
        9: "V", 13: "W", 7: "X",
        16: "Y", 6: "Z",

        // Number row
        29: "0", 18: "1", 19: "2",
        20: "3", 21: "4", 23: "5",
        22: "6", 26: "7", 28: "8",
        25: "9",

        // Punctuation
        24: "=", 27: "-",
        30: "]", 33: "[",
        39: "'", 41: ";",
        42: "\\", 43: ",",
        44: "/", 47: ".",
        50: "`", 10: "§",

        // Function keys
        122: "F1", 120: "F2",
        99: "F3", 118: "F4",
        96: "F5", 97: "F6",
        98: "F7", 100: "F8",
        101: "F9", 109: "F10",
        103: "F11", 111: "F12",
        105: "F13", 107: "F14",
        113: "F15", 106: "F16",
        64: "F17", 79: "F18",
        80: "F19", 90: "F20",

        // Navigation and editing
        36: "Return",
        48: "Tab",
        49: "Space",
        51: "Backspace",
        53: "Escape",
        57: "CapsLock",
        114: "Help",
        115: "Home",
        116: "Page Up",
        117: "Forward Delete",
        119: "End",
        121: "Page Down",
        123: "Left",
        124: "Right",
        125: "Down",
        126: "Up",

        // Numeric keypad
        65: "Keypad .",
        67: "Keypad *",
        69: "Keypad +",
        71: "Keypad Clear",
        75: "Keypad /",
        76: "Keypad Enter",
        78: "Keypad -",
        81: "Keypad =",
        82: "Keypad 0",
        83: "Keypad 1",
        84: "Keypad 2",
        85: "Keypad 3",
        86: "Keypad 4",
        87: "Keypad 5",
        88: "Keypad 6",
        89: "Keypad 7",
        91: "Keypad 8",
        92: "Keypad 9",

        // International keyboard keys
        93: "Yen",
        94: "Underscore",
        95: "Keypad Comma",
        102: "Eisu",
        104: "Kana"
    ]


    // Numeric keypad keys are kept as daily frequencies, never as a timed
    // sequence of digits or operators. Enter/Clear remain functional keys.
    private let keypadCharacterCodes: Set<Int> = [
        65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 95
    ]

    private let characterKeyCodes: Set<Int> = [
        // Letters A-Z
        0, 11, 8, 2, 14, 3, 5, 4, 34,
        38, 40, 37, 46, 45, 31, 35, 12,
        15, 1, 17, 32, 9, 13, 7, 16, 6,

        // Number row
        29, 18, 19, 20, 21, 23, 22, 26, 28, 25,

        // Punctuation
        24, 27, 30, 33, 39, 41, 42,
        43, 44, 47, 50
    ]

    private let shiftedCharacters: [String: String] = [
        "`": "~",
        "1": "!",
        "2": "@",
        "3": "#",
        "4": "$",
        "5": "%",
        "6": "^",
        "7": "&",
        "8": "*",
        "9": "(",
        "0": ")",
        "-": "_",
        "=": "+",
        "[": "{",
        "]": "}",
        "\\": "|",
        ";": ":",
        "'": "\"",
        ",": "<",
        ".": ">",
        "/": "?"
    ]

    private func physicalCharacter(
        code: Int,
        shift: Bool,
        caps: Bool,
        chinese: Bool
    ) -> (category: String, name: String)? {

        guard characterKeyCodes.contains(code),
              let base = shortcutKeyNames[code]
        else {
            return nil
        }

        if base.count == 1,
           base.range(of: "^[A-Z]$",
                      options: .regularExpression) != nil {

            let uppercase = shift != caps

            return (
                uppercase
                    ? "char_daily_upper"
                    : "char_daily_lower",
                uppercase
                    ? base.uppercased()
                    : base.lowercased()
            )
        }

        let englishValue = shift
            ? shiftedCharacters[base] ?? base
            : base

        let value = DeskCatCharacterMode.convert(
            englishValue,
            chinese: chinese
        )

        if value.range(
            of: "^[0-9]$",
            options: .regularExpression
        ) != nil {
            return ("char_daily_digit", value)
        }

        return ("char_daily_symbol", value)
    }

    private func recordCharacterFrequency(
        code: Int,
        shift: Bool,
        caps: Bool,
        timeMS: Int64
    ) {
        // Do not collect character frequencies during
        // macOS Secure Event Input.
        guard !IsSecureEventInputEnabled()
        else { return }

        let chinese = DeskCatCharacterMode.isChinese()

        let character: (category: String, name: String)
        if keypadCharacterCodes.contains(code), let name = shortcutKeyNames[code] {
            character = ("char_daily_keypad", name)
        } else {
            guard let value = physicalCharacter(
                code: code,
                shift: shift,
                caps: caps,
                chinese: chinese
            ) else { return }
            character = value
        }

        let date = Date(
            timeIntervalSince1970: Double(timeMS) / 1000
        )

        let day = Calendar.current.startOfDay(for: date)

        let dayMS = Int64(
            day.timeIntervalSince1970 * 1000
        )

        // Store daily frequencies, never a chronological
        // sequence of translated characters.
        record(
            character.category,
            character.name,
            (shift
                ? "character_daily_shift_"
                : "character_daily_plain_") +
                (chinese ? "zh" : "en"),
            timeMS: dayMS
        )
    }

    private func record(
        _ category: String,
        _ name: String,
        _ source: String,
        timeMS: Int64? = nil,
        count: Int64 = 1
    ) {

        guard DeskCatFeatures.allowsMetric(category, source: source) else { return }
        store.record(
            category,
            name,
            source,
            timeMS: timeMS,
            count: count
        )

        DeskCatAppActivityMonitor.recordInput(
            store: store,
            category: category,
            count: count
        )
    }

    func keyDown(
        _ code: Int,
        event: CGEvent,
        fnHeld: Bool
    ) {
        guard !IsSecureEventInputEnabled() else { return }
        let observed = Date().timeIntervalSince1970

        let elapsed =
            ProcessInfo.processInfo.systemUptime -
            Double(event.timestamp) / 1_000_000_000

        let timeMS = Int64(
            (observed -
            ((0...10).contains(elapsed) ? elapsed : 0))
            * 1000
        )

        let flags = event.flags

        let command = flags.contains(.maskCommand)
        let control = flags.contains(.maskControl)
        let option = flags.contains(.maskAlternate)
        let shift = flags.contains(.maskShift)
        let caps = flags.contains(.maskAlphaShift)

        let functionLike =
            specialCodes.contains(code) ||
            functionalKeys[code] != nil ||
            [64, 79, 80, 90, 105, 106, 107, 113]
                .contains(code)

        let fn = fnHeld ||
            (!functionLike &&
             flags.contains(.maskSecondaryFn))

        let shiftFunctional =
            shift && functionLike

        let isShortcut =
            command || control || option ||
            fn || shiftFunctional

        let repeated = event.getIntegerValueField(
            .keyboardEventAutorepeat
        ) != 0

        if repeated {
            record(
                "key_repeat",
                functionalKeys[code] ?? (specialCodes.contains(code) ? shortcutKeyNames[code] : nil) ??
                    "Character repeat",
                "quartz",
                timeMS: timeMS
            )

            return
        }

        // Preserve anonymous millisecond activity.
        if !specialCodes.contains(code) {

            let label: String

            if let functional = functionalKeys[code] {
                label = functional

            } else if isShortcut {
                label = "Shortcut base key"

            } else if characterKeyCodes.contains(code) || keypadCharacterCodes.contains(code) {
                label = "Character key (anonymous)"

            } else {
                label = "Unclassified key"
            }

            record(
                "keyboard",
                label,
                "quartz",
                timeMS: timeMS
            )
        }

        // Shift + character is typing, not a shortcut.
        if !isShortcut {
            recordCharacterFrequency(
                code: code,
                shift: shift,
                caps: caps,
                timeMS: timeMS
            )

            return
        }

        var modifiers: [String] = []

        if command { modifiers.append("Cmd") }
        if control { modifiers.append("Ctrl") }
        if option { modifiers.append("Opt") }
        if shift { modifiers.append("Shift") }
        if fn { modifiers.append("Fn") }

        let key = shortcutKeyNames[code] ??
            "Keycode \(code)"

        let name =
            modifiers.joined(separator: "+") +
            "+" + key

        record(
            "shortcut",
            name,
            "quartz",
            timeMS: timeMS
        )
    }

    func modifier(_ code: Int) {
        guard !IsSecureEventInputEnabled() else { return }
        let names: [Int: String] = [
            54: "Right Command",
            55: "Left Command",
            56: "Left Shift",
            58: "Left Option",
            59: "Left Control",
            60: "Right Shift",
            61: "Right Option",
            62: "Right Control",
            63: "Fn"
        ]

        if let name = names[code] {
            record("modifier", name, "quartz")
        }
    }

    func special(_ name: String) {
        guard !IsSecureEventInputEnabled() else { return }
        let allowed = Set(
            (1...12).map { "F\($0)" }
            + ["CapsLock", "ScreenLock"]
        )

        guard allowed.contains(name) else { return }

        record("keyboard", name, "special")
    }

    func rawContacts(_ count: Int) {
        if fingers == 0 && count > 0 {
            maximumFingers = count
            sessionGestures.removeAll()
        }

        maximumFingers = max(maximumFingers, count)

        if count == 0 && fingers > 0 {
            if maximumFingers == 1 {
                record(
                    "trackpad_contact",
                    "Single finger session",
                    "trackpad"
                )
            }

            maximumFingers = 0
            sessionGestures.removeAll()
        }

        fingers = count
    }

    private func padGesture(_ name: String) {
        if fingers > 0 {
            guard sessionGestures.insert(name).inserted
            else { return }

        } else {
            // Fallback when the raw contact stream is absent.
            guard now - (lastGesture[name] ?? -100) > 0.35
            else {
                lastGesture[name] = now
                return
            }
        }

        lastGesture[name] = now

        record(
            "trackpad_gesture", name, "trackpad"
        )
    }

    func popup(_ kind: String) {
        let mouseButtons: [String: String] = [
            "MouseLeft": "Left button",
            "MouseRight": "Right button",
            "MouseMiddle": "Middle button",
            "MouseForward": "Forward",
            "MouseBack": "Back",
            "MouseThumb": "Thumb button",
            "MouseTop": "Top button"
        ]

        if let name = mouseButtons[kind] {
            guard now - (lastButton[kind] ?? -100)
                    > 0.06 else { return }

            lastButton[kind] = now
            record("mouse_click", name, "mouse")
            return
        }

        if kind.hasPrefix("Scroll") {
            let previous = lastMouseScroll
            lastMouseScroll = now

            guard now - previous > 0.35 else {
                return
            }

            let horizontal =
                kind.hasSuffix("Left") ||
                kind.hasSuffix("Right")

            record(
                "mouse_scroll",
                horizontal ? "Horizontal" : "Vertical",
                "mouse"
            )
            return
        }

        if kind == "PadTap" || kind == "PadRight" {
            guard now - (lastButton[kind] ?? -100)
                    > 0.06 else { return }

            lastButton[kind] = now

            record(
                "trackpad_click",
                kind == "PadRight"
                    ? "Secondary click" : "Tap",
                "trackpad"
            )
            return
        }

        if kind.hasPrefix("PadScroll") ||
           kind == "PadHorizontal" ||
           kind == "PadVertical" {
            padGesture("Two-finger scroll")

        } else if kind.hasPrefix("PadZoom") {
            padGesture("Pinch")

        } else if kind.hasPrefix("PadRotate") {
            padGesture("Rotate")

        } else if kind == "PadSmartZoom" {
            padGesture("Smart zoom")

        } else if kind.hasPrefix("Pad3Swipe") {
            padGesture("Three-finger swipe")

        } else if kind.hasPrefix("Pad4Swipe") {
            padGesture("Four-finger swipe")

        } else if kind.hasPrefix("Pad5Swipe") {
            padGesture("Five-finger swipe")

        } else if kind.hasPrefix("PadSwipe") {
            padGesture("Swipe")
        }
    }

    func clipboard(_ kind: String) {
        if kind == "paste" {
            record(
                "clipboard_paste",
                "Paste request",
                "clipboard"
            )
        } else {
            record(
                "clipboard_copy", kind, "clipboard"
            )
        }
    }
}

extension AppDelegate {

    func statisticsKeyDown(
        _ code: Int, event: CGEvent
    ) {
        guard statusReports, !privacy else { return }
        if DeskCatFeatures.enabled(.appActivity) { appActivityMonitor.noteQuitRequest(code: code, event: event) }
        guard DeskCatFeatures.enabled(.keyboardStatistics) else { return }

        inputCollector.keyDown(
            code,
            event: event,
            fnHeld: heldModifiers.contains(63)
        )
    }

    func statisticsModifier(_ code: Int) {
        guard statusReports, !privacy else { return }
        guard DeskCatFeatures.enabled(.keyboardStatistics) else { return }
        inputCollector.modifier(code)
    }

    func statisticsSpecial(_ name: String) {
        guard statusReports, !privacy else { return }
        guard DeskCatFeatures.enabled(.keyboardStatistics) else { return }
        inputCollector.special(name)
    }

    func statisticsPopup(_ kind: String) {
        guard statusReports, !privacy else { return }
        inputCollector.popup(kind)
    }

    func statisticsContacts(_ count: Int) {
        guard statusReports else { return }

        if privacy || !DeskCatFeatures.enabled(.trackpadStatistics) || !DeskCatFeatures.enabled(.trackpad) {
            inputCollector.resetSessions()
            return
        }

        inputCollector.rawContacts(count)
    }

    func statisticsClipboard(_ kind: String) {
        guard statusReports, !privacy else { return }
        inputCollector.clipboard(kind)
    }
}
