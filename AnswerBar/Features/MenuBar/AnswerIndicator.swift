import AppKit

/// The answer indicator in the menu bar: an image only, with no action, no highlight and no menu.
///
/// It leaves the menu bar when there is nothing to show. Each time it comes back it is placed at the
/// right end of the app icons, next to the system icons (see `StatusItemPlacement`), so on a full menu
/// bar macOS hides other apps' icons before it. Without that, macOS 26 put it back at the far left,
/// the first place it hides, and the answer silently never appeared.
final class AnswerIndicator {
    let item: NSStatusItem
    private let defaults: UserDefaults
    private var lastDisplay: MenuBarDisplay?

    init(item: NSStatusItem, defaults: UserDefaults = .standard) {
        self.item = item
        self.defaults = defaults
        if let button = item.button {
            button.target = nil
            button.action = nil
            (button.cell as? NSButtonCell)?.highlightsBy = []
            button.imagePosition = .imageOnly
            button.setAccessibilityRole(.staticText)
        }
        hide()
    }

    func show(_ display: MenuBarDisplay) {
        guard display != lastDisplay else { return }
        lastDisplay = display
        guard let button = item.button else { return }
        switch display {
        case .hidden:
            hide()
        case .status(_, _, let accessibility), .answer(_, _, _, _, let accessibility):
            button.image = AnswerBarRenderer.image(for: display)
            button.setAccessibilityLabel(accessibility)
            button.setAccessibilityElement(true)
            button.toolTip = accessibility
            if !item.isVisible {
                // Hiding deleted the saved place; without it the item would come back at the far left.
                if let name = item.autosaveName {
                    StatusItemPlacement.set(StatusItemPlacement.rightmost, for: name, in: defaults)
                }
                item.isVisible = true
            }
        }
    }

    private func hide() {
        item.isVisible = false
        guard let button = item.button else { return }
        button.image = nil
        button.toolTip = nil
        button.setAccessibilityLabel(nil)
        button.setAccessibilityElement(false)
    }
}
