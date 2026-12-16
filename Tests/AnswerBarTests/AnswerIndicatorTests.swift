import AppKit
import Testing
@testable import AnswerBar

/// On macOS 26 an app's status item goes to the far left of the app icons when it is created or shown
/// again, unless the app's defaults name a place for it, and the far left is what macOS hides first
/// when the menu bar beside the notch is full. AnswerBar names the rightmost place for the answer each
/// time it appears, and the place just left of it for the menu icon.
@Suite("Menu bar answer item", .serialized)
struct AnswerIndicatorTests {
    private static let suiteName = "app.answerbar.tests.statusitemplacement"
    private static let testItemName = "AnswerBarTestAnswer"
    private let capturing = MenuBarDisplay.status(symbol: "camera.viewfinder", text: "Capturing",
                                                  accessibility: "AnswerBar is capturing the screen")
    private let defaults: UserDefaults

    init() {
        UserDefaults().removePersistentDomain(forName: Self.suiteName)
        defaults = UserDefaults(suiteName: Self.suiteName)!
    }

    private func makeIndicator() -> AnswerIndicator {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.testItemName
        return AnswerIndicator(item: item, defaults: defaults)
    }

    private func savedPlace(of name: String) -> Double? {
        (defaults.object(forKey: StatusItemPlacement.key(for: name)) as? NSNumber)?.doubleValue
    }

    @Test func staysOutOfTheMenuBarUntilThereIsSomethingToShow() {
        let indicator = makeIndicator()
        defer { NSStatusBar.system.removeStatusItem(indicator.item) }
        #expect(!indicator.item.isVisible)
        #expect(indicator.item.button?.image == nil)
    }

    @Test func showingContentPutsTheAnswerAtTheRightEnd() {
        let indicator = makeIndicator()
        defer { NSStatusBar.system.removeStatusItem(indicator.item) }
        indicator.show(capturing)
        #expect(indicator.item.isVisible)
        #expect(savedPlace(of: Self.testItemName) == StatusItemPlacement.rightmost)
        #expect(indicator.item.button?.image != nil)
        #expect(indicator.item.button?.accessibilityLabel() == "AnswerBar is capturing the screen")
    }

    @Test func leavesTheMenuBarWhenThereIsNothingToShow() {
        let indicator = makeIndicator()
        defer { NSStatusBar.system.removeStatusItem(indicator.item) }
        indicator.show(capturing)
        indicator.show(.hidden)
        #expect(!indicator.item.isVisible)
        #expect(indicator.item.button?.image == nil)
    }

    /// macOS deletes an item's place when the item is hidden, so it is written again on every show.
    @Test func comesBackAtTheRightEndAfterBeingHidden() {
        let indicator = makeIndicator()
        defer { NSStatusBar.system.removeStatusItem(indicator.item) }
        indicator.show(capturing)
        indicator.show(.hidden)
        defaults.removeObject(forKey: StatusItemPlacement.key(for: Self.testItemName))
        indicator.show(capturing)
        #expect(indicator.item.isVisible)
        #expect(savedPlace(of: Self.testItemName) == StatusItemPlacement.rightmost)
    }

    /// Records the place each item has when it is created, which is when macOS reads it.
    private func placesAtCreation() -> [String: Double] {
        var seen: [String: Double] = [:]
        let items = MenuBarController.makeStatusItems(defaults: defaults) { name, length in
            seen[name] = savedPlace(of: name)
            return NSStatusBar.system.statusItem(withLength: length)
        }
        NSStatusBar.system.removeStatusItem(items.answer)
        NSStatusBar.system.removeStatusItem(items.control)
        return seen
    }

    @Test func menuIconGoesJustLeftOfTheAnswer() {
        let seen = placesAtCreation()
        #expect(seen[MenuBarController.answerItemName] == StatusItemPlacement.rightmost)
        #expect(seen[MenuBarController.controlItemName] == StatusItemPlacement.nextToRightmost)
    }

    /// A ⌘-drag in the menu bar saves a new place; the menu icon keeps it.
    @Test func menuIconKeepsThePlaceTheUserDraggedItTo() {
        defaults.set(312.0, forKey: StatusItemPlacement.key(for: MenuBarController.controlItemName))
        let seen = placesAtCreation()
        #expect(seen[MenuBarController.controlItemName] == 312)
        #expect(seen[MenuBarController.answerItemName] == StatusItemPlacement.rightmost)
    }
}
