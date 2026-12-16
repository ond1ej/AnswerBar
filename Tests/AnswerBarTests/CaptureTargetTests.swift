import AppKit
import CoreGraphics
import Testing
@testable import AnswerBar

@Suite("Capture target")
@MainActor
struct CaptureTargetTests {
    /// Regression: on macOS 26 an AnswerBar window reported a window number above `UInt32.max`,
    /// and `CGWindowID(windowNumber)` trapped on every capture.
    @Test func windowNumbersOutsideTheWindowIDRangeAreSkippedInsteadOfCrashing() {
        let numbers = [42, 0, -1, Int(UInt32.max), Int(UInt32.max) + 1, Int.max]
        #expect(DisplayResolver.windowIDs(fromWindowNumbers: numbers) == [42, UInt32.max])
    }

    @Test func resolvingWithTheHostAppsWindowsDoesNotCrash() {
        let target = DisplayResolver.resolve(.mainDisplay)
        #expect(target.displayID == CGMainDisplayID())
        #expect(target.menuBarHeight >= NSStatusBar.system.thickness)
    }

    @Test func menuBarMaskIsNeverZero() {
        #expect(DisplayResolver.menuBarHeight(of: nil) == NSStatusBar.system.thickness)
    }
}
