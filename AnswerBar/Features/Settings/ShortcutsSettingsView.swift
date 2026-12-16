import SwiftUI

struct ShortcutsSettingsView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                recorder(.capture, hotkey: $store.settings.captureHotkey)
                recorder(.next, hotkey: $store.settings.nextHotkey)
                recorder(.previous, hotkey: $store.settings.previousHotkey)
            } footer: {
                Text("Shortcuts work in every app. Each new capture replaces the previous results. Next and Previous Question move through the answers; within a single capture they wrap around.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section {
                recorder(.batch, hotkey: $store.settings.batchHotkey)
                recorder(.batchNext, hotkey: $store.settings.batchNextHotkey)
                recorder(.batchPrevious, hotkey: $store.settings.batchPreviousHotkey)
            } header: {
                Text("Batch mode")
            } footer: {
                Text("Press the batch shortcut, take one screenshot per question with Capture and Analyze, then press the batch shortcut again. Screenshots are analyzed in the background, two at a time, while you keep going. When you finish, the menu bar shows the first answer; later answers fill in as they arrive, in the order you captured them.\n\nNext and Previous Answer in Batch work only while a finished batch is shown in the menu bar; the rest of the time their keys stay with your other apps, such as the browser. Next and Previous Question work in a batch too.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("How shortcuts work") {
                Text("AnswerBar registers only these key combinations with macOS. It does not monitor other keystrokes and needs no Accessibility or Input Monitoring permission.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("⌃← and ⌃→ switch Spaces in Mission Control. To use them here, first turn off “Move left a space” and “Move right a space” in System Settings → Keyboard → Keyboard Shortcuts → Mission Control.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func recorder(_ action: HotkeyManager.Action, hotkey: Binding<Hotkey?>) -> some View {
        HotkeyRecorderView(title: action.title,
                           hotkey: hotkey,
                           others: action.otherShortcuts(in: store.settings),
                           registrationError: coordinator.hotkeyErrors[action],
                           defaultHotkey: action.defaultHotkey)
    }
}
