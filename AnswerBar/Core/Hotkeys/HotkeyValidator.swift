import Carbon.HIToolbox
import Foundation

/// Why a shortcut cannot be used.
nonisolated enum HotkeyProblem: Equatable, Sendable {
    case needsModifier
    case reserved(String)
    case systemShortcut
    case duplicate(String)

    var message: String {
        switch self {
        case .needsModifier:
            "Use at least one of Control (⌃), Option (⌥) or Command (⌘)."
        case .reserved(let reason):
            reason
        case .systemShortcut:
            "macOS already uses this shortcut (System Settings → Keyboard → Keyboard Shortcuts)."
        case .duplicate(let other):
            "This shortcut is already assigned to “\(other)”."
        }
    }
}

/// Checks shortcuts against reserved combinations, macOS system shortcuts and each other.
nonisolated enum HotkeyValidator {
    /// Combinations that are always rejected because macOS or nearly every app relies on them.
    static let reservedCombos: [(keyCode: Int, modifiers: Int, reason: String)] = [
        (kVK_ANSI_Q, controlKey | cmdKey, "⌃⌘Q locks the screen."),
        (kVK_Escape, optionKey | cmdKey, "⌥⌘⎋ opens Force Quit."),
        (kVK_Space, cmdKey, "⌘Space opens Spotlight."),
        (kVK_Space, controlKey | cmdKey, "⌃⌘Space opens the Character Viewer."),
        (kVK_Tab, cmdKey, "⌘⇥ switches apps."),
        (kVK_ANSI_F, controlKey | cmdKey, "⌃⌘F toggles full screen."),
        (kVK_ANSI_3, shiftKey | cmdKey, "⇧⌘3 takes a screenshot."),
        (kVK_ANSI_4, shiftKey | cmdKey, "⇧⌘4 takes a screenshot."),
        (kVK_ANSI_5, shiftKey | cmdKey, "⇧⌘5 opens the Screenshot app.")
    ]

    /// Returns the first problem with `hotkey`, or nil when it can be used.
    /// - Parameters:
    ///   - others: the app's other shortcuts by name, to detect duplicates.
    ///   - systemHotkeys: enabled macOS symbolic hotkeys (injectable for tests).
    static func problem(with hotkey: Hotkey, others: [String: Hotkey],
                        systemHotkeys: [Hotkey] = SystemHotkeys.enabled()) -> HotkeyProblem? {
        let isFunctionKey = Hotkey.functionKeyCodes.contains(Int(hotkey.keyCode))
        if !(hotkey.hasCommand || hotkey.hasControl || hotkey.hasOption) && !isFunctionKey {
            return .needsModifier
        }
        if let reserved = reservedCombos.first(where: {
            UInt32($0.keyCode) == hotkey.keyCode && UInt32($0.modifiers) == hotkey.carbonModifiers
        }) {
            return .reserved(reserved.reason)
        }
        // ⌘ or ⇧⌘ with a printable key collides with common app commands (copy, save, quit…).
        let commandOnly = UInt32(cmdKey)
        let shiftCommand = UInt32(cmdKey | shiftKey)
        if (hotkey.carbonModifiers == commandOnly || hotkey.carbonModifiers == shiftCommand) && !isFunctionKey {
            return .reserved("⌘ and ⇧⌘ shortcuts collide with app commands. Add ⌃ or ⌥.")
        }
        if systemHotkeys.contains(hotkey) {
            return .systemShortcut
        }
        if let duplicate = others.first(where: { $0.value == hotkey }) {
            return .duplicate(duplicate.key)
        }
        return nil
    }
}

/// Reads the enabled macOS symbolic hotkeys (Mission Control, Spotlight, screenshots…).
nonisolated enum SystemHotkeys {
    static func enabled() -> [Hotkey] {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let array = unmanaged?.takeRetainedValue() as? [[String: Any]] else {
            return []
        }
        return array.compactMap { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int,
                  code >= 0, code < 0xFFFF,
                  let keyCode = UInt32(exactly: code),
                  // `exactly:` instead of `UInt32(_:)`, which would trap on a negative or oversized value.
                  let allModifiers = UInt32(exactly: modifiers) else { return nil }
            let relevant = allModifiers & UInt32(cmdKey | shiftKey | optionKey | controlKey)
            return Hotkey(keyCode: keyCode, carbonModifiers: relevant, keyLabel: "")
        }
    }
}
