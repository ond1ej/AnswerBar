import AppKit
import SwiftUI

/// Records a global shortcut. While recording, AnswerBar's own shortcuts are released and only
/// key-down events sent to this window are read (a local monitor, never a global key logger).
struct HotkeyRecorderView: View {
    let title: String
    @Binding var hotkey: Hotkey?
    let others: [String: Hotkey]
    var registrationError: String?
    let defaultHotkey: Hotkey

    @Environment(AppCoordinator.self) private var coordinator
    @State private var isRecording = false
    @State private var problem: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button(action: toggleRecording) {
                    Text(buttonTitle)
                        .monospaced()
                        .frame(minWidth: 130)
                }
                .accessibilityLabel(isRecording ? "Recording shortcut for \(title). Press keys, or Escape to cancel."
                                    : "\(title) shortcut: \(hotkey?.accessibilityDescription ?? "none"). Click to change.")
                Button("Clear", systemImage: "xmark.circle.fill") {
                    stopRecording()
                    hotkey = nil
                    problem = nil
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(hotkey == nil)
                .help("Remove this shortcut")
                Button("Reset", systemImage: "arrow.counterclockwise") {
                    stopRecording()
                    if HotkeyValidator.problem(with: defaultHotkey, others: others) == nil {
                        hotkey = defaultHotkey
                        problem = nil
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Restore the default shortcut (\(defaultHotkey.displayString))")
            }
            if let message = problem ?? registrationError {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private var buttonTitle: String {
        if isRecording { return "Press shortcut…" }
        return hotkey?.displayString ?? "Record Shortcut"
    }

    private func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        problem = nil
        isRecording = true
        coordinator.beginRecordingShortcut()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        coordinator.endRecordingShortcut()
    }

    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.isEmpty && event.keyCode == 53 { // Escape cancels
            stopRecording()
            return
        }
        guard let candidate = Hotkey.from(keyCode: event.keyCode, modifiers: modifiers,
                                          characters: event.charactersIgnoringModifiers) else {
            problem = "This key cannot be used."
            return
        }
        if let issue = HotkeyValidator.problem(with: candidate, others: others) {
            problem = "\(candidate.displayString): \(issue.message)"
            return
        }
        problem = nil
        stopRecording()
        hotkey = candidate
    }
}
