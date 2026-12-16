import SwiftUI

struct StudyLibrarySettingsView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(SettingsStore.self) private var store
    @Environment(StudyLibrary.self) private var library

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Use my study materials during analysis", isOn: $store.settings.studyLibraryEnabled)
                LabeledContent("Documents", value: "\(library.readyCount) ready of \(library.documents.count)")
                Button("Open Study Library…") { coordinator.windows.show(.studyLibrary) }
            } footer: {
                Text("Text is extracted and indexed on this Mac. For each capture, only the few passages most relevant to the visible questions are sent with the request — never whole documents. Supported: PDF (including scanned PDFs via OCR), TXT, Markdown, DOCX, RTF and images.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct HistorySettingsView: View {
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(SettingsStore.self) private var store
    @Environment(HistoryStore.self) private var history
    @State private var confirmClear = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Save completed captures to History", isOn: $store.settings.historyEnabled)
                Picker("Keep history for", selection: $store.settings.historyRetentionDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("1 year").tag(365)
                    Text("Until I delete it").tag(HistoryStore.keepForever)
                }
                .onChange(of: store.settings.historyRetentionDays) { history.purgeExpired() }
                LabeledContent("Saved sessions", value: "\(history.entries.count)")
                HStack {
                    Button("Open History…") { coordinator.windows.show(.history) }
                    Button("Clear History…", role: .destructive) { confirmClear = true }
                        .disabled(history.entries.isEmpty)
                }
                if let error = history.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            } footer: {
                Text("History stores questions, answers, explanations and sources on this Mac. Screenshots are never stored.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete all History?", isPresented: $confirmClear) {
            Button("Delete All", role: .destructive) { history.clearAll() }
        } message: {
            Text("This permanently deletes \(history.entries.count) saved session(s). It cannot be undone.")
        }
    }
}

struct PrivacySettingsView: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Recognize text on this Mac (OCR)", isOn: $store.settings.ocrEnabled)
                Toggle("Send recognized text with the screenshot", isOn: $store.settings.sendOCRText)
                    .disabled(!store.settings.ocrEnabled)
                Toggle("Hide the menu bar in captures", isOn: $store.settings.maskMenuBar)
                Toggle("Mask personal data before sending", isOn: $store.settings.redactPersonalData)
            } footer: {
                Text("Masking is on by default. It covers e-mail addresses, phone numbers, payment card numbers, IBANs and birth numbers found by on-device text recognition, blacking them out in the screenshot and in the recognized text. It is best effort and cannot catch everything.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section("What leaves your Mac") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• One downscaled JPEG of the captured display, without metadata, sent only to the AI provider you chose.")
                    Text("• Optionally: recognized text, a few relevant study passages, and short search queries to your web search provider.")
                    Text("• Nothing is captured without your shortcut. Screenshots are never written to disk or kept in History.")
                    Text("• API keys and sign-in tokens are stored only in your macOS Keychain.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AnswerBar").font(.title2.bold())
                        Text(version).foregroundStyle(.secondary)
                        Text("Copyright © 2026 AnswerBar contributors.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("About") {
                Text("AnswerBar is a study tool: it reads practice questions on your screen when you ask it to and shows suggested answers, explanations and sources in the menu bar.")
                Text("Use it for practice and self-study. Follow the rules of your school, course or exam; do not use it where outside help is not allowed.")
                    .foregroundStyle(.secondary)
                Text("AI answers can be wrong. Check the explanation and sources, especially for answers marked “Model inference”.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
