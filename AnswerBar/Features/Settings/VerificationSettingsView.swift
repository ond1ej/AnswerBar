import AnswerBarKit
import SwiftUI

struct VerificationSettingsView: View {
    @Environment(AppServices.self) private var services
    @Environment(SettingsStore.self) private var store
    @State private var newProvider: ProviderKind = .anthropic
    @State private var newModel = ""

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Verify factual answers with web search", isOn: $store.settings.webVerification)
                Toggle("Also use web search with API-key providers", isOn: $store.settings.webSearchOnPayPerUse)
                    .disabled(!store.settings.webVerification)
            } footer: {
                Text("Uses the provider's own web search when available (OpenAI, Claude, Gemini, OpenRouter's web plugin). Answers are marked “Web verified” only when the provider returned matching sources. API-key providers bill each search on top of the tokens, so AnswerBar searches with them only when the second switch is on.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Use Brave Search when the provider did not search", isOn: $store.settings.externalSearchFallback)
                    .disabled(!store.settings.webVerification)
                SecretField(title: "Brave Search API key", key: .braveSearchAPIKey,
                            helpURL: URL(string: "https://api-dashboard.search.brave.com/"))
            } header: {
                Text("Standalone search (optional)")
            } footer: {
                Text("Only short question text is sent to Brave Search, never the screenshot. This runs a second analysis with the retrieved results.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Ask additional models and compare answers", isOn: $store.settings.multiModelEnabled)
                ForEach(store.settings.verifiers) { verifier in
                    HStack {
                        Text(verifier.label)
                        if !services.providers.isConfigured(verifier.provider) {
                            Text("not set up").font(.caption).foregroundStyle(.orange)
                        }
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") {
                            store.settings.verifiers.removeAll { $0 == verifier }
                            if store.settings.adjudicator == verifier { store.settings.adjudicator = nil }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Picker("Provider", selection: $newProvider) {
                        ForEach(ProviderKind.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    TextField("Model ID", text: $newModel)
                    Button("Add") {
                        let model = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !model.isEmpty else { return }
                        let selection = ModelSelection(provider: newProvider, model: model)
                        if !store.settings.verifiers.contains(selection) && store.settings.verifiers.count < 3 {
                            store.settings.verifiers.append(selection)
                        }
                        newModel = ""
                    }
                    .disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty || store.settings.verifiers.count >= 3)
                }
                Picker("Resolve disagreements with", selection: $store.settings.adjudicator) {
                    Text("Primary model").tag(ModelSelection?.none)
                    ForEach(store.settings.verifiers) { Text($0.label).tag(ModelSelection?.some($0)) }
                }
            } header: {
                Text("Multi-model verification")
            } footer: {
                Text("Up to three extra models analyze the same capture in parallel. Agreeing answers are marked “Models agree”; disagreements go to the adjudicating model, and unsettled questions stay unresolved. Each extra model is a separate paid request or uses plan allowance.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
