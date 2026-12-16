import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut: a virtual key code plus Carbon modifier flags.
nonisolated struct Hotkey: Codable, Hashable, Sendable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    /// Human-readable key name captured when recording (e.g. "A", "F5", "Space").
    var keyLabel: String

    static let defaultCapture = Hotkey(keyCode: UInt32(kVK_ANSI_A),
                                       carbonModifiers: UInt32(controlKey | optionKey | cmdKey), keyLabel: "A")
    // ⌃← and ⌃→ alone belong to Mission Control (move between Spaces), so the pair adds ⌥.
    static let defaultNext = Hotkey(keyCode: UInt32(kVK_RightArrow),
                                    carbonModifiers: UInt32(controlKey | optionKey), keyLabel: "→")
    static let defaultPrevious = Hotkey(keyCode: UInt32(kVK_LeftArrow),
                                        carbonModifiers: UInt32(controlKey | optionKey), keyLabel: "←")
    static let defaultBatch = Hotkey(keyCode: UInt32(kVK_ANSI_T), carbonModifiers: UInt32(controlKey), keyLabel: "T")
    // The "<" and ">" keys. Registered only while a finished batch is shown.
    static let defaultBatchNext = Hotkey(keyCode: UInt32(kVK_ANSI_Period), carbonModifiers: UInt32(controlKey), keyLabel: ".")
    static let defaultBatchPrevious = Hotkey(keyCode: UInt32(kVK_ANSI_Comma), carbonModifiers: UInt32(controlKey), keyLabel: ",")
    /// The Next Question default before Previous Question existed; moved to the arrow pair on upgrade.
    static let legacyDefaultNext = Hotkey(keyCode: UInt32(kVK_ANSI_N),
                                          carbonModifiers: UInt32(controlKey | optionKey | cmdKey), keyLabel: "N")

    static func == (lhs: Hotkey, rhs: Hotkey) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.carbonModifiers == rhs.carbonModifiers
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(carbonModifiers)
    }

    var hasCommand: Bool { carbonModifiers & UInt32(cmdKey) != 0 }
    var hasControl: Bool { carbonModifiers & UInt32(controlKey) != 0 }
    var hasOption: Bool { carbonModifiers & UInt32(optionKey) != 0 }
    var hasShift: Bool { carbonModifiers & UInt32(shiftKey) != 0 }

    /// "⌃⌥⇧⌘A" in Apple's canonical modifier order.
    var displayString: String {
        var s = ""
        if hasControl { s += "⌃" }
        if hasOption { s += "⌥" }
        if hasShift { s += "⇧" }
        if hasCommand { s += "⌘" }
        return s + keyLabel
    }

    /// Spoken form for VoiceOver, e.g. "Control Option Command A".
    var accessibilityDescription: String {
        var parts: [String] = []
        if hasControl { parts.append("Control") }
        if hasOption { parts.append("Option") }
        if hasShift { parts.append("Shift") }
        if hasCommand { parts.append("Command") }
        parts.append(keyLabel)
        return parts.joined(separator: " ")
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if hasControl { flags.insert(.control) }
        if hasOption { flags.insert(.option) }
        if hasShift { flags.insert(.shift) }
        if hasCommand { flags.insert(.command) }
        return flags
    }

    /// Key equivalent for showing this shortcut next to a menu item.
    var menuKeyEquivalent: String {
        if let special = Self.menuKeyEquivalents[Int(keyCode)] { return special }
        return keyLabel.count == 1 ? keyLabel.lowercased() : ""
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    /// Builds a hotkey from a key-down event, or nil for modifier-only or unusable keys.
    static func from(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Hotkey? {
        let code = Int(keyCode)
        let label: String
        if let special = specialKeyNames[code] {
            label = special
        } else if let chars = characters?.trimmingCharacters(in: .whitespacesAndNewlines), !chars.isEmpty,
                  chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            label = chars.uppercased()
        } else {
            return nil
        }
        return Hotkey(keyCode: UInt32(keyCode),
                      carbonModifiers: carbonModifiers(from: modifiers.intersection(.deviceIndependentFlagsMask)),
                      keyLabel: label)
    }

    static let functionKeyCodes: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    static let specialKeyNames: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20"
    ]

    private static let menuKeyEquivalents: [Int: String] = [
        kVK_Return: "\r", kVK_Tab: "\t", kVK_Space: " ",
        kVK_LeftArrow: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
        kVK_RightArrow: String(UnicodeScalar(NSRightArrowFunctionKey)!),
        kVK_UpArrow: String(UnicodeScalar(NSUpArrowFunctionKey)!),
        kVK_DownArrow: String(UnicodeScalar(NSDownArrowFunctionKey)!),
        kVK_F1: String(UnicodeScalar(NSF1FunctionKey)!), kVK_F2: String(UnicodeScalar(NSF2FunctionKey)!),
        kVK_F3: String(UnicodeScalar(NSF3FunctionKey)!), kVK_F4: String(UnicodeScalar(NSF4FunctionKey)!),
        kVK_F5: String(UnicodeScalar(NSF5FunctionKey)!), kVK_F6: String(UnicodeScalar(NSF6FunctionKey)!),
        kVK_F7: String(UnicodeScalar(NSF7FunctionKey)!), kVK_F8: String(UnicodeScalar(NSF8FunctionKey)!),
        kVK_F9: String(UnicodeScalar(NSF9FunctionKey)!), kVK_F10: String(UnicodeScalar(NSF10FunctionKey)!),
        kVK_F11: String(UnicodeScalar(NSF11FunctionKey)!), kVK_F12: String(UnicodeScalar(NSF12FunctionKey)!)
    ]
}
