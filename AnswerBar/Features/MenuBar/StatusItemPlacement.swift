import Foundation

/// Where macOS puts AnswerBar's status items.
///
/// On macOS 26 an app's status item goes to the far left of the app icons when it is created or shown
/// again, and the far left is what macOS hides first when the menu bar is full (beside the notch of a
/// MacBook it fills quickly). When an item gets its autosave name, and again when a hidden item is
/// shown, macOS reads `NSStatusItem Preferred Position <autosave name>` from the app's defaults: 0 is
/// the rightmost place an app's item can have, next to the system icons, and 1 is just left of it.
/// Hiding an item deletes the value, and a ⌘-drag in the menu bar saves a new one.
///
/// The key is not public API. Measured on macOS 26.7 (MacBook Air); without it the items still work,
/// they only fall back to the far left.
enum StatusItemPlacement {
    /// Next to the system icons, to the right of every other app's icons.
    static let rightmost: Double = 0
    /// Just left of `rightmost`.
    static let nextToRightmost: Double = 1

    static func key(for autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    /// Names the place macOS gives the item when it next gets this autosave name or is shown again.
    static func set(_ position: Double, for autosaveName: String, in defaults: UserDefaults) {
        defaults.set(position, forKey: key(for: autosaveName))
    }

    /// Like `set`, but keeps a place that is already saved, such as one the user dragged the item to.
    static func setUnlessSaved(_ position: Double, for autosaveName: String, in defaults: UserDefaults) {
        guard defaults.object(forKey: key(for: autosaveName)) == nil else { return }
        set(position, for: autosaveName, in: defaults)
    }
}
