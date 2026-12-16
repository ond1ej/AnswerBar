import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(SettingsStore.self) private var store
    @State private var launchAtLogin = false
    @State private var permissionGranted = ScreenRecordingPermission.isGranted

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Open AnswerBar at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        coordinator.launchAtLogin = newValue
                        launchAtLogin = coordinator.launchAtLogin
                    }
            }

            Section("Capture") {
                Picker("Capture", selection: $store.settings.displayChoice) {
                    ForEach(DisplayChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                Text("AnswerBar captures one full display, only when you press the shortcut. The screenshot is processed in memory and never saved to disk.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Screen Recording permission") {
                LabeledContent("Status") {
                    Label(permissionGranted ? "Allowed" : "Not allowed",
                          systemImage: permissionGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(permissionGranted ? .green : .orange)
                }
                HStack {
                    Button("Request Access") {
                        ScreenRecordingPermission.request()
                        permissionGranted = ScreenRecordingPermission.isGranted
                    }
                    Button("Open System Settings…") {
                        NSWorkspace.shared.open(ScreenRecordingPermission.settingsURL)
                    }
                    Button("Check Again") { permissionGranted = ScreenRecordingPermission.isGranted }
                }
                if !permissionGranted {
                    Text("After allowing AnswerBar in System Settings, macOS may ask you to quit and reopen it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Getting started") {
                HStack {
                    Button("Show Welcome Guide…") { coordinator.windows.show(.onboarding) }
                    Button("Open Practice Test…") { coordinator.windows.show(.practice) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = coordinator.launchAtLogin
            permissionGranted = ScreenRecordingPermission.isGranted
        }
    }
}
