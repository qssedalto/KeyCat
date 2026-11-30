import Foundation
import Carbon

enum DeskCatCharacterMode {

    static let chinesePunctuation: [String: String] = [
        "`": "·",
        "~": "～",
        "!": "！",
        "$": "¥",
        "^": "……",
        "(": "（",
        ")": "）",
        "_": "——",
        "[": "【",
        "]": "】",
        "{": "「",
        "}": "」",
        "\\": "、",
        "|": "｜",
        ";": "；",
        ":": "：",
        "'": "‘",
        "\"": "“",
        ",": "，",
        ".": "。",
        "<": "《",
        ">": "》",
        "?": "？"
    ]

    static func currentSourceID() -> String {
        guard let source =
            TISCopyCurrentKeyboardInputSource()?
                .takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(
                source,
                kTISPropertyInputSourceID
            )
        else {
            return ""
        }

        return Unmanaged<CFString>
            .fromOpaque(pointer)
            .takeUnretainedValue() as String
    }

    static func isChinese() -> Bool {

        let override = UserDefaults.standard.string(
            forKey: "characterPunctuationMode"
        ) ?? "auto"

        if override == "zh" {
            return true
        }

        if override == "en" {
            return false
        }

        guard let source =
            TISCopyCurrentKeyboardInputSource()?
                .takeRetainedValue()
        else {
            return false
        }

        var sourceID = ""

        if let pointer = TISGetInputSourceProperty(
            source,
            kTISPropertyInputSourceID
        ) {
            sourceID = (
                Unmanaged<CFString>
                    .fromOpaque(pointer)
                    .takeUnretainedValue() as String
            ).lowercased()
        }

        // Normal keyboard layouts, including ABC and US.
        if sourceID.hasPrefix("com.apple.keylayout.") {
            return false
        }

        // Read the language of the selected input source.
        if let pointer = TISGetInputSourceProperty(
            source,
            kTISPropertyInputSourceLanguages
        ) {
            let value = Unmanaged<AnyObject>
                .fromOpaque(pointer)
                .takeUnretainedValue()

            if let languages = value as? [String],
               let primary = languages.first {

                let language = primary.lowercased()

                if language.hasPrefix("zh") ||
                   language.hasPrefix("yue") ||
                   language.hasPrefix("cmn") {
                    return true
                }

                if language.hasPrefix("en") {
                    return false
                }
            }
        }

        // Fallback identification for Chinese IMEs.
        return sourceID.contains(".scim") ||
               sourceID.contains(".tcim") ||
               sourceID.contains("pinyin") ||
               sourceID.contains("shuangpin") ||
               sourceID.contains("cantonese")
    }

    static func convert(
        _ character: String,
        chinese: Bool
    ) -> String {
        guard chinese else {
            return character
        }

        return chinesePunctuation[character] ??
               character
    }
}
