import AppKit
import Carbon.HIToolbox
import OSLog

/// Registers AnswerBar's global shortcuts with the Carbon hot-key API.
///
/// `RegisterEventHotKey` delivers only the registered combinations to this app, so AnswerBar
/// never observes other keystrokes and needs no Accessibility or Input Monitoring permission.
final class HotkeyManager {
    enum Action: UInt32, CaseIterable, Sendable {
        case capture = 1
        case next = 2
        case previous = 3
        case batch = 4
        case batchNext = 5
        case batchPrevious = 6

        var title: String {
            switch self {
            case .capture: "Capture and Analyze"
            case .next: "Next Question"
            case .previous: "Previous Question"
            case .batch: "Start or Finish Batch"
            case .batchNext: "Next Answer in Batch"
            case .batchPrevious: "Previous Answer in Batch"
            }
        }

        var settingsKey: WritableKeyPath<AppSettings, Hotkey?> {
            switch self {
            case .capture: \.captureHotkey
            case .next: \.nextHotkey
            case .previous: \.previousHotkey
            case .batch: \.batchHotkey
            case .batchNext: \.batchNextHotkey
            case .batchPrevious: \.batchPreviousHotkey
            }
        }

        var defaultHotkey: Hotkey {
            switch self {
            case .capture: .defaultCapture
            case .next: .defaultNext
            case .previous: .defaultPrevious
            case .batch: .defaultBatch
            case .batchNext: .defaultBatchNext
            case .batchPrevious: .defaultBatchPrevious
            }
        }

        /// Batch navigation is registered only while a finished batch is shown, so the rest of
        /// the time its keys reach the other apps (a browser, for example) as usual.
        var needsShownBatch: Bool { self == .batchNext || self == .batchPrevious }

        /// The shortcut each action should have registered right now (nil: none).
        static func registrations(for settings: AppSettings, batchShown: Bool) -> [Action: Hotkey?] {
            var result: [Action: Hotkey?] = [:]
            for action in allCases {
                result[action] = action.needsShownBatch && !batchShown ? nil : settings[keyPath: action.settingsKey]
            }
            return result
        }

        /// The other actions' shortcuts by title, for duplicate checks while recording `self`.
        func otherShortcuts(in settings: AppSettings) -> [String: Hotkey] {
            var result: [String: Hotkey] = [:]
            for other in Self.allCases where other != self {
                if let hotkey = settings[keyPath: other.settingsKey] { result[other.title] = hotkey }
            }
            return result
        }
    }

    enum RegistrationError: LocalizedError, Equatable {
        case alreadyInUse
        case failed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .alreadyInUse: "Another app already uses this shortcut."
            case .failed(let status): "The shortcut could not be registered (error \(status))."
            }
        }
    }

    var onAction: ((Action) -> Void)?
    private(set) var isSuspended = false
    private(set) var registrationErrors: [Action: RegistrationError] = [:]

    private var refs: [Action: EventHotKeyRef] = [:]
    private var hotkeys: [Action: Hotkey] = [:]
    private var handlerRef: EventHandlerRef?
    private static let signature: OSType = 0x414E_5342 // "ANSB"
    private let log = Logger(subsystem: "app.answerbar.mac", category: "hotkeys")

    init() {
        installHandler()
    }

    /// Sets (or clears, with nil) the shortcut for `action`. Returns the registration error, if any.
    @discardableResult
    func set(_ hotkey: Hotkey?, for action: Action) -> RegistrationError? {
        unregister(action)
        hotkeys[action] = hotkey
        registrationErrors[action] = nil
        guard let hotkey, !isSuspended else { return nil }
        let error = register(hotkey, for: action)
        registrationErrors[action] = error
        return error
    }

    /// Temporarily releases all shortcuts (while the user records a new one).
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        for action in Action.allCases { unregister(action) }
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        for action in Action.allCases {
            if let hotkey = hotkeys[action] {
                registrationErrors[action] = register(hotkey, for: action)
            }
        }
    }

    private func register(_ hotkey: Hotkey, for action: Action) -> RegistrationError? {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(hotkey.keyCode, hotkey.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            log.error("Hotkey registration failed for action \(action.rawValue, privacy: .public): \(status)")
            return status == OSStatus(eventHotKeyExistsErr) ? .alreadyInUse : .failed(status)
        }
        refs[action] = ref
        return nil
    }

    private func unregister(_ action: Action) {
        if let ref = refs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
        }
    }

    private func installHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), hotKeyEventHandler, 1, &eventType, context, &handlerRef)
    }

    fileprivate func handle(id: UInt32) {
        guard !isSuspended, let action = Action(rawValue: id) else { return }
        onAction?(action)
    }
}

/// Carbon callback. Hot-key events are dispatched on the main thread's event loop.
private nonisolated func hotKeyEventHandler(_ handler: EventHandlerCallRef?, _ event: EventRef?,
                                            _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr else { return status }
    let id = hotKeyID.id
    let address = UInt(bitPattern: userData)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        let manager = Unmanaged<HotkeyManager>.fromOpaque(pointer).takeUnretainedValue()
        manager.handle(id: id)
    }
    return noErr
}
