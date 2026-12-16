import AppKit
import CoreGraphics
import os

/// Everything the off-main capture step needs, resolved on the main actor.
nonisolated struct CaptureTarget: Sendable {
    var displayID: CGDirectDisplayID
    var displayName: String
    /// Height of the menu bar strip to mask, in points. Never 0: an auto-hidden menu bar can still
    /// be on screen at capture time, so the system menu bar thickness is the floor.
    var menuBarHeight: CGFloat
    /// The same for the main display, used when the chosen display is gone by capture time and
    /// the capture falls back to the main display.
    var mainDisplayMenuBarHeight: CGFloat
    /// AnswerBar's own windows to leave out of the capture (settings, history, onboarding).
    var excludedWindowIDs: Set<CGWindowID>

    /// The mask height for the display that was actually captured.
    func menuBarHeight(forCaptured capturedID: CGDirectDisplayID) -> CGFloat {
        capturedID == displayID ? menuBarHeight : mainDisplayMenuBarHeight
    }
}

/// Picks the display to capture.
enum DisplayResolver {
    /// Window identifier of the practice-test window. It is the one AnswerBar window that is
    /// intentionally captured, so users can test the full pipeline.
    static let practiceWindowIdentifier = NSUserInterfaceItemIdentifier("practice")

    static func resolve(_ choice: DisplayChoice) -> CaptureTarget {
        let displayID: CGDirectDisplayID
        switch choice {
        case .activeApplication:
            displayID = displayOfFrontmostApplication() ?? displayUnderPointer() ?? CGMainDisplayID()
        case .pointer:
            displayID = displayUnderPointer() ?? CGMainDisplayID()
        case .mainDisplay:
            displayID = CGMainDisplayID()
        }
        let screen = NSScreen.screens.first { $0.displayID == displayID }
        let ownWindows = NSApp.windows.filter { $0.isVisible && $0.identifier != practiceWindowIdentifier }
        let excluded = windowIDs(fromWindowNumbers: ownWindows.map(\.windowNumber))
        if excluded.count < ownWindows.count {
            // Seen on macOS 26.7: a visible AnswerBar window reported a number above UInt32.max.
            log.info("Windows without a capture window ID: \(windowsWithoutCaptureID(), privacy: .public)")
        }
        let mainScreen = NSScreen.screens.first { $0.displayID == CGMainDisplayID() }
        return CaptureTarget(displayID: displayID,
                             displayName: screen?.localizedName ?? "Display \(displayID)",
                             menuBarHeight: menuBarHeight(of: screen),
                             mainDisplayMenuBarHeight: menuBarHeight(of: mainScreen),
                             excludedWindowIDs: excluded)
    }

    /// Window-server IDs for `NSWindow.windowNumber` values. Numbers that are not positive or do not
    /// fit a `CGWindowID` are skipped: `CGWindowID(_:)` would trap on them, and no window with such
    /// a number can be part of a ScreenCaptureKit capture, whose window IDs are `CGWindowID`.
    nonisolated static func windowIDs(fromWindowNumbers numbers: [Int]) -> Set<CGWindowID> {
        Set(numbers.compactMap { $0 > 0 ? CGWindowID(exactly: $0) : nil })
    }

    /// Visible AnswerBar windows whose number is not a usable `CGWindowID`, as "Class:number" pairs
    /// (diagnostics only; no titles or contents).
    static func windowsWithoutCaptureID() -> String {
        NSApp.windows
            .filter { $0.isVisible && windowIDs(fromWindowNumbers: [$0.windowNumber]).isEmpty }
            .map { "\(type(of: $0)):\($0.windowNumber)" }
            .joined(separator: ",")
    }

    private static let log = Logger(subsystem: "app.answerbar.mac", category: "capture")

    /// The visible menu bar height, or the system menu bar thickness when it is auto-hidden.
    static func menuBarHeight(of screen: NSScreen?) -> CGFloat {
        let visible = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 0
        let safeTop = screen?.safeAreaInsets.top ?? 0 // the notch area on built-in displays
        return max(visible, safeTop, NSStatusBar.system.thickness)
    }

    /// The display containing the largest on-screen window of the frontmost app.
    /// Window bounds and owner PIDs are readable without Screen Recording permission.
    static func displayOfFrontmostApplication() -> CGDirectDisplayID? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var best: (area: CGFloat, center: CGPoint)?
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40 else { continue }
            let area = bounds.width * bounds.height
            if best == nil || area > best!.area {
                best = (area, CGPoint(x: bounds.midX, y: bounds.midY))
            }
        }
        guard let center = best?.center else { return nil }
        return display(containing: center)
    }

    static func displayUnderPointer() -> CGDirectDisplayID? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }?.displayID
    }

    /// `point` in global display coordinates (origin at the top-left of the main display).
    static func display(containing point: CGPoint) -> CGDirectDisplayID? {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
