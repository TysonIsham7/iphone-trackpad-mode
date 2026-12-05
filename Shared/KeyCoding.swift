import Foundation

enum KeyCoding {
    struct Mapped: Equatable {
        var code: UInt16
        var flags: KeyFlags
    }

    /// US layout. Unmapped characters are sent as Unicode text instead.
    static func key(for character: Character) -> Mapped? {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return nil
        }
        let value = scalar.value
        if value >= 97 && value <= 122 {
            return Mapped(code: letters[Int(value) - 97], flags: [])
        }
        if value >= 65 && value <= 90 {
            return Mapped(code: letters[Int(value) - 65], flags: .shift)
        }
        return characters[character]
    }

    /// USB HID keyboard usage to a Mac virtual keycode.
    static func macCode(hidUsage: UInt32) -> UInt16? {
        hidToMac[hidUsage]
    }

    static let arrowUp: UInt16 = 0x7E
    static let arrowDown: UInt16 = 0x7D
    static let arrowLeft: UInt16 = 0x7B
    static let arrowRight: UInt16 = 0x7C

    private static let letters: [UInt16] = [
        0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26,
        0x28, 0x25, 0x2E, 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11,
        0x20, 0x09, 0x0D, 0x07, 0x10, 0x06,
    ]

    private static let characters: [Character: Mapped] = {
        var map: [Character: Mapped] = [:]
        let plain: [(Character, UInt16)] = [
            ("1", 0x12), ("2", 0x13), ("3", 0x14), ("4", 0x15), ("5", 0x17),
            ("6", 0x16), ("7", 0x1A), ("8", 0x1C), ("9", 0x19), ("0", 0x1D),
            ("-", 0x1B), ("=", 0x18), ("[", 0x21), ("]", 0x1E), ("\\", 0x2A),
            (";", 0x29), ("'", 0x27), ("`", 0x32), (",", 0x2B), (".", 0x2F),
            ("/", 0x2C), (" ", 0x31), ("\t", 0x30), ("\n", 0x24),
        ]
        for (character, code) in plain {
            map[character] = Mapped(code: code, flags: [])
        }
        map["\u{8}"] = Mapped(code: 0x33, flags: [])
        map["\u{7F}"] = Mapped(code: 0x33, flags: [])
        let shifted: [(Character, UInt16)] = [
            ("!", 0x12), ("@", 0x13), ("#", 0x14), ("$", 0x15), ("%", 0x17),
            ("^", 0x16), ("&", 0x1A), ("*", 0x1C), ("(", 0x19), (")", 0x1D),
            ("_", 0x1B), ("+", 0x18), ("{", 0x21), ("}", 0x1E), ("|", 0x2A),
            (":", 0x29), ("\"", 0x27), ("~", 0x32), ("<", 0x2B), (">", 0x2F),
            ("?", 0x2C),
        ]
        for (character, code) in shifted {
            map[character] = Mapped(code: code, flags: .shift)
        }
        return map
    }()

    private static let hidToMac: [UInt32: UInt16] = [
        0x28: 0x24, // return
        0x29: 0x35, // escape
        0x2A: 0x33, // backspace
        0x2B: 0x30, // tab
        0x2C: 0x31, // space
        0x4F: 0x7C, // right
        0x50: 0x7B, // left
        0x51: 0x7D, // down
        0x52: 0x7E, // up
        0xE0: 0x3B, // left control
        0xE1: 0x38, // left shift
        0xE2: 0x3A, // left option
        0xE3: 0x37, // left command
        0xE4: 0x3E, // right control
        0xE5: 0x3C, // right shift
        0xE6: 0x3D, // right option
        0xE7: 0x37, // right command, same virtual key
    ]
}
