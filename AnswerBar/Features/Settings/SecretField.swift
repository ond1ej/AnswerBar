import SwiftUI

/// Enters a secret straight into the Keychain. A saved secret is never shown again.
struct SecretField: View {
    let title: String
    let key: SecretKey
    var helpURL: URL?
    var onChange: () -> Void = {}

    @Environment(AppServices.self) private var services
    @State private var draft = ""
    @State private var isSaved = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SecureField(title, text: $draft, prompt: Text(isSaved ? "Saved in Keychain — enter a new key to replace it" : "Paste your key"))
                    .textContentType(.password)
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isSaved {
                    Button("Remove", role: .destructive, action: remove)
                }
            }
            HStack(spacing: 12) {
                if isSaved {
                    Label("Stored in your macOS Keychain", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let helpURL {
                    Link("Get a key", destination: helpURL).font(.caption)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { isSaved = services.keychain.contains(key) }
    }

    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        guard value.count < 512, !value.contains(where: \.isNewline) else {
            error = "That does not look like an API key."
            return
        }
        do {
            try services.keychain.setString(value, for: key)
            draft = ""
            isSaved = true
            error = nil
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove() {
        do {
            try services.keychain.delete(key)
            isSaved = false
            error = nil
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
