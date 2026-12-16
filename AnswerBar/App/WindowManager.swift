import AppKit
import SwiftUI

/// The app's windows. AnswerBar is a menu bar app, so it becomes a regular app (Dock icon,
/// app switcher) only while one of these windows is open.
enum AppWindow: String, CaseIterable {
    case onboarding, settings, history, studyLibrary, practice, currentResults

    var title: String {
        switch self {
        case .onboarding: "Welcome to AnswerBar"
        case .settings: "AnswerBar Settings"
        case .history: "History"
        case .studyLibrary: "Study Library"
        case .practice: "AnswerBar Practice Test"
        case .currentResults: "Current Results"
        }
    }

    var size: NSSize {
        switch self {
        case .onboarding: NSSize(width: 640, height: 560)
        case .settings: NSSize(width: 780, height: 560)
        case .history: NSSize(width: 900, height: 600)
        case .studyLibrary: NSSize(width: 760, height: 540)
        case .practice: NSSize(width: 680, height: 760)
        case .currentResults: NSSize(width: 620, height: 640)
        }
    }

    var resizable: Bool { self != .onboarding }
}

final class WindowManager: NSObject, NSWindowDelegate {
    private var windows: [AppWindow: NSWindow] = [:]
    private let makeContent: (AppWindow) -> AnyView

    init(makeContent: @escaping (AppWindow) -> AnyView) {
        self.makeContent = makeContent
    }

    func show(_ kind: AppWindow) {
        NSApp.setActivationPolicy(.regular)
        if let window = windows[kind] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if kind.resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: kind.size), styleMask: style,
                              backing: .buffered, defer: false)
        window.title = kind.title
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: makeContent(kind))
        window.setContentSize(kind.size)
        window.minSize = NSSize(width: min(kind.size.width, 560), height: min(kind.size.height, 420))
        window.identifier = kind == .practice ? DisplayResolver.practiceWindowIdentifier
                                              : NSUserInterfaceItemIdentifier(kind.rawValue)
        window.setFrameAutosaveName("AnswerBar.\(kind.rawValue)")
        if !window.setFrameUsingName("AnswerBar.\(kind.rawValue)") { window.center() }
        window.delegate = self
        windows[kind] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close(_ kind: AppWindow) {
        windows[kind]?.close()
    }

    func isOpen(_ kind: AppWindow) -> Bool { windows[kind]?.isVisible ?? false }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let kind = windows.first(where: { $0.value === window })?.key else { return }
        windows[kind] = nil
        // Back to a menu-bar-only app once the last window closes.
        if windows.values.allSatisfy({ !$0.isVisible }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
