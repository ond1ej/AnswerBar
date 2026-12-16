import AnswerBarKit
import SwiftUI

/// First-run guide: welcome, permission, provider, shortcuts, behavior, study library, practice, done.
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome, permission, provider, shortcuts, behavior, studyLibrary, practice, done

        var title: String {
            switch self {
            case .welcome: "Welcome to AnswerBar"
            case .permission: "Allow Screen Recording"
            case .provider: "Choose an AI Provider"
            case .shortcuts: "Keyboard Shortcuts"
            case .behavior: "Accuracy and Verification"
            case .studyLibrary: "Your Study Materials"
            case .practice: "Try the Practice Test"
            case .done: "You're All Set"
            }
        }
    }

    @Environment(AppCoordinator.self) private var coordinator
    @Environment(AppServices.self) private var services
    @Environment(SettingsStore.self) private var store
    @State private var step: Step = .welcome
    @State private var permissionGranted = ScreenRecordingPermission.isGranted

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(step.title).font(.largeTitle.bold())
                    content
                }
                .padding(32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                ProgressDots(count: Step.allCases.count, current: step.rawValue)
                Spacer()
                if step != .welcome {
                    Button("Back") { move(-1) }
                }
                if step == .done {
                    Button("Finish") { finish() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue") { move(1) }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 640, height: 560)
    }

    @ViewBuilder
    private var content: some View {
        @Bindable var store = store
        switch step {
        case .welcome:
            Text("AnswerBar reads the practice questions on your screen when you press a shortcut and shows suggested answers right in the menu bar, like “5. (E)”.")
            Text("It supports single-choice, multiple-choice and true/false questions in Czech and English. Explanations and sources are one click away.")
                .foregroundStyle(.secondary)
            Label("Use AnswerBar for practice and self-study, and follow the rules of your school or exam.",
                  systemImage: "graduationcap")
            Label("Nothing is captured until you press the shortcut. Screenshots are never saved.",
                  systemImage: "hand.raised")
        case .permission:
            Text("macOS asks for Screen Recording permission so AnswerBar can capture the display when you press the shortcut.")
            Label(permissionGranted ? "Permission granted" : "Permission not granted yet",
                  systemImage: permissionGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(permissionGranted ? .green : .orange)
            HStack {
                Button("Request Access") {
                    ScreenRecordingPermission.request()
                    permissionGranted = ScreenRecordingPermission.isGranted
                }
                Button("Open System Settings…") { NSWorkspace.shared.open(ScreenRecordingPermission.settingsURL) }
                Button("Check Again") { permissionGranted = ScreenRecordingPermission.isGranted }
            }
            Text("In System Settings → Privacy & Security → Screen & System Audio Recording, turn on AnswerBar. macOS may ask you to quit and reopen the app.")
                .font(.callout).foregroundStyle(.secondary)
        case .provider:
            Picker("Provider", selection: $store.settings.activeProvider) {
                ForEach(ProviderKind.allCases) { Text($0.displayName).tag($0) }
            }
            Form {
                ProviderDetailView(kind: store.settings.activeProvider)
                    .id(store.settings.activeProvider)
            }
            .formStyle(.grouped)
            .frame(minHeight: 260)
        case .shortcuts:
            Form {
                shortcutRecorder(.capture, hotkey: $store.settings.captureHotkey)
                shortcutRecorder(.next, hotkey: $store.settings.nextHotkey)
                shortcutRecorder(.previous, hotkey: $store.settings.previousHotkey)
                shortcutRecorder(.batch, hotkey: $store.settings.batchHotkey)
                shortcutRecorder(.batchNext, hotkey: $store.settings.batchNextHotkey)
                shortcutRecorder(.batchPrevious, hotkey: $store.settings.batchPreviousHotkey)
            }
            .formStyle(.grouped)
            Text("Each capture replaces the previous answers. Next and Previous Question move through them. For many questions in a row, start a batch, capture each question, and finish the batch: the answers then appear one by one in order.")
                .font(.callout).foregroundStyle(.secondary)
        case .behavior:
            Picker("Mode", selection: $store.settings.performanceMode) {
                ForEach(PerformanceMode.allCases) { mode in
                    Text("\(mode.displayName) — \(mode.summary)").tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            Toggle("Verify factual answers with web search", isOn: $store.settings.webVerification)
            Text("Answers that cannot be determined reliably are shown as unresolved (?) instead of guessed.")
                .font(.callout).foregroundStyle(.secondary)
        case .studyLibrary:
            Text("Optionally add your own notes, textbooks (PDF) or photos. AnswerBar searches them on this Mac and sends only the few most relevant passages with each analysis.")
            Button("Open Study Library…") { coordinator.windows.show(.studyLibrary) }
            Text("You can skip this and add materials later.").font(.callout).foregroundStyle(.secondary)
        case .practice:
            Text("Open the practice test, keep it visible, and press \(store.settings.captureHotkey?.displayString ?? "your capture shortcut"). Compare AnswerBar's result with the answer key.")
            Button("Open Practice Test…") { coordinator.windows.show(.practice) }
                .buttonStyle(.borderedProminent)
            if let session = coordinator.manager.activeSession {
                Text("Latest capture: \(session.phase.label)\(session.phase == .ready ? " — \(session.questions.count) questions" : "")")
                    .foregroundStyle(.secondary)
            }
        case .done:
            Text("AnswerBar lives in your menu bar. Use the checklist icon for History, Study Library and Settings.")
            Label("Capture and Analyze: \(store.settings.captureHotkey?.displayString ?? "not set")", systemImage: "camera.viewfinder")
            Label("Next Question: \(store.settings.nextHotkey?.displayString ?? "not set")", systemImage: "arrow.right.circle")
            Label("Previous Question: \(store.settings.previousHotkey?.displayString ?? "not set")", systemImage: "arrow.left.circle")
            Label("Start or Finish Batch: \(store.settings.batchHotkey?.displayString ?? "not set")", systemImage: "rectangle.stack")
            if !services.providers.isConfigured(store.settings.activeProvider) {
                Label("Your AI provider is not set up yet. You can finish it in Settings → AI Providers.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private func shortcutRecorder(_ action: HotkeyManager.Action, hotkey: Binding<Hotkey?>) -> some View {
        HotkeyRecorderView(title: action.title, hotkey: hotkey,
                           others: action.otherShortcuts(in: store.settings),
                           registrationError: coordinator.hotkeyErrors[action], defaultHotkey: action.defaultHotkey)
    }

    private func move(_ delta: Int) {
        if let next = Step(rawValue: step.rawValue + delta) { step = next }
        permissionGranted = ScreenRecordingPermission.isGranted
    }

    private func finish() {
        store.settings.onboardingCompleted = true
        coordinator.windows.close(.onboarding)
    }
}

struct ProgressDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}
