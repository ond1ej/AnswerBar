import AnswerBarKit
import AppKit
import OSLog
import ServiceManagement
import SwiftUI

/// Settings sidebar sections.
enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, shortcuts, providers, behavior, verification, studyLibrary, history, privacy, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Keyboard Shortcuts"
        case .providers: "AI Providers"
        case .behavior: "AI Behavior"
        case .verification: "Verification"
        case .studyLibrary: "Study Library"
        case .history: "History"
        case .privacy: "Privacy"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .providers: "cpu"
        case .behavior: "slider.horizontal.3"
        case .verification: "checkmark.seal"
        case .studyLibrary: "books.vertical"
        case .history: "clock.arrow.circlepath"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}

/// Wires services, the session manager, hotkeys, the menu bar and windows together.
@Observable
final class AppCoordinator {
    let services: AppServices
    let manager: CaptureSessionManager
    var settingsSection: SettingsSection = .general
    private(set) var hotkeyErrors: [HotkeyManager.Action: String] = [:]

    @ObservationIgnored let hotkeys = HotkeyManager()
    @ObservationIgnored private(set) var windows: WindowManager!
    @ObservationIgnored private var menuBar: MenuBarController?
    @ObservationIgnored private var appliedHotkeys: [HotkeyManager.Action: Hotkey?]?
    @ObservationIgnored private let log = Logger(subsystem: "app.answerbar.mac", category: "app")

    init(services: AppServices) {
        self.services = services
        self.manager = CaptureSessionManager(
            pipeline: LiveCapturePipeline(planner: services, engine: services.engine),
            history: HistorySinkAdapter(store: services.history))
        self.windows = WindowManager { [unowned self] kind in self.content(for: kind) }
    }

    func start() {
        hotkeys.onAction = { [weak self] action in
            switch action {
            case .capture: self?.capture()
            case .next: self?.manager.next()
            case .previous: self?.manager.previous()
            case .batch: self?.toggleBatch()
            case .batchNext: if self?.manager.activeBatch != nil { self?.manager.next() }
            case .batchPrevious: if self?.manager.activeBatch != nil { self?.manager.previous() }
            }
        }
        observeSettings()
        menuBar = MenuBarController(coordinator: self)
        if !services.settings.onboardingCompleted {
            windows.show(.onboarding)
        }
        logStartupDiagnostics()
    }

    /// One privacy-safe status line for remote troubleshooting (`log show --predicate 'subsystem == "app.answerbar.mac"'`).
    /// Contains states and booleans only: no keys, tokens, e-mail addresses or screen content.
    private func logStartupDiagnostics() {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let settings = services.settings
        let configured = ProviderKind.allCases.filter { services.providers.isConfigured($0) }.map(\.rawValue)
        let hotkeyState = HotkeyManager.Action.allCases.map { action in
            "\(action)=\(hotkeys.registrationErrors[action] == nil ? "ok" : "failed")"
        }.joined(separator: ",")
        log.notice("""
            AnswerBar \(version, privacy: .public) started; screenRecording=\(ScreenRecordingPermission.isGranted, privacy: .public) \
            onboarded=\(settings.onboardingCompleted, privacy: .public) provider=\(settings.activeProvider.rawValue, privacy: .public) \
            configured=\(configured.joined(separator: ","), privacy: .public) hotkeys=\(hotkeyState, privacy: .public) \
            history=\(settings.historyEnabled, privacy: .public) study=\(self.services.studyLibrary.readyCount, privacy: .public)
            """)
        let unidentified = DisplayResolver.windowsWithoutCaptureID()
        if !unidentified.isEmpty {
            log.notice("Visible windows without a capture window ID: \(unidentified, privacy: .public)")
        }
    }

    /// A single capture, or one more screenshot while a batch is collecting.
    func capture() {
        manager.answersPerPage = services.settings.answersPerPage
        manager.startCapture()
    }

    /// Starts batch mode, or finishes the collecting batch and shows its first answer.
    func toggleBatch() {
        manager.answersPerPage = services.settings.answersPerPage
        manager.toggleBatch()
        log.notice("Batch \(self.manager.isCollectingBatch ? "started" : "finished", privacy: .public); screenshots=\(self.manager.activeBatch?.capturedCount ?? 0, privacy: .public)")
    }

    func showSettings(_ section: SettingsSection? = nil) {
        if let section { settingsSection = section }
        windows.show(.settings)
    }

    // MARK: Hotkeys

    private func observeSettings() {
        withObservationTracking {
            let settings = services.settings
            let batchShown = manager.activeBatch.map { !$0.isCollecting } ?? false
            applyHotkeys(HotkeyManager.Action.registrations(for: settings, batchShown: batchShown))
            manager.answersPerPage = settings.answersPerPage
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSettings() }
        }
    }

    private func applyHotkeys(_ wanted: [HotkeyManager.Action: Hotkey?]) {
        if appliedHotkeys == wanted { return }
        appliedHotkeys = wanted
        var errors: [HotkeyManager.Action: String] = [:]
        for action in HotkeyManager.Action.allCases {
            if let error = hotkeys.set(wanted[action] ?? nil, for: action) { errors[action] = error.localizedDescription }
        }
        hotkeyErrors = errors
    }

    /// While recording a new shortcut, the existing ones are released so they can be re-recorded.
    func beginRecordingShortcut() { hotkeys.suspend() }

    func endRecordingShortcut() {
        hotkeys.resume()
        var errors: [HotkeyManager.Action: String] = [:]
        for (action, error) in hotkeys.registrationErrors { errors[action] = error.localizedDescription }
        hotkeyErrors = errors
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                log.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Windows

    private func content(for kind: AppWindow) -> AnyView {
        let view: AnyView
        switch kind {
        case .onboarding: view = AnyView(OnboardingView())
        case .settings: view = AnyView(SettingsView())
        case .history: view = AnyView(HistoryView())
        case .studyLibrary: view = AnyView(StudyLibraryView())
        case .practice: view = AnyView(PracticeTestView())
        case .currentResults: view = AnyView(CurrentResultsView())
        }
        return AnyView(view
            .environment(self)
            .environment(services)
            .environment(services.settingsStore)
            .environment(services.chatGPT)
            .environment(services.studyLibrary)
            .environment(services.history)
            .environment(manager))
    }
}
