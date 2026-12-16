import AnswerBarKit
import SwiftUI

/// Choose the active provider and configure credentials and models for each provider.
struct ProviderSettingsView: View {
    @Environment(AppServices.self) private var services
    @Environment(SettingsStore.self) private var store
    @State private var configuring: ProviderKind = .openAIChatGPT

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Picker("Use for analysis", selection: $store.settings.activeProvider) {
                    ForEach(ProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                if !services.providers.isConfigured(store.settings.activeProvider) {
                    Label("\(store.settings.activeProvider.displayName) is not set up yet.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Picker("Configure", selection: $configuring) {
                    ForEach(ProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                ProviderDetailView(kind: configuring)
                    .id(configuring)
            }
        }
        .formStyle(.grouped)
        .onAppear { configuring = store.settings.activeProvider }
    }
}

/// Credentials, model choice, connection test and notes for one provider.
struct ProviderDetailView: View {
    let kind: ProviderKind

    @Environment(AppServices.self) private var services
    @Environment(SettingsStore.self) private var store
    @State private var testResult: String?
    @State private var testSucceeded = false
    @State private var isTesting = false

    var body: some View {
        Group {
            if kind == .openAIChatGPT {
                ChatGPTAccountView()
            } else {
                SecretField(title: "\(kind.displayName) API key", key: .providerAPIKey(kind), helpURL: kind.credentialHelpURL) {
                    services.modelCatalog.clear(kind)
                }
                if kind == .openAIAPI {
                    Text("API usage is billed by OpenAI per request. This is separate from a ChatGPT subscription.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            modelPicker

            HStack {
                Button(isTesting ? "Testing…" : "Test Connection") { Task { await runTest() } }
                    .disabled(isTesting || !services.providers.isConfigured(kind))
                Text("Sends one small request with a test image.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let testResult {
                Label(testResult, systemImage: testSucceeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(testSucceeded ? .green : .red)
                    .textSelection(.enabled)
            }

            let capabilities = services.providers.provider(for: kind).capabilities
            VStack(alignment: .leading, spacing: 4) {
                Text("Capabilities").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(capabilityLine(capabilities)).font(.caption).foregroundStyle(.secondary)
                ForEach(capabilities.notes, id: \.self) { note in
                    Text("• \(note)").font(.caption).foregroundStyle(.secondary)
                }
                if kind == .anthropic {
                    Text("• Claude requests enable Anthropic's server-side refusal fallback: if the chosen model declines a request, another Claude model may answer it. The model that actually answered is shown with each result.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var modelPicker: some View {
        let catalog = services.modelCatalog!
        let models = catalog.models[kind] ?? []
        let selection = Binding<String>(
            get: { store.settings.model(for: kind) ?? "" },
            set: { store.settings.setModel($0, for: kind) })
        HStack {
            Picker("Model", selection: selection) {
                Text("Automatic (recommended)").tag("")
                ForEach(models) { model in
                    Text(model.displayName == model.id ? model.id : "\(model.displayName) (\(model.id))").tag(model.id)
                }
                if let current = store.settings.model(for: kind), !models.contains(where: { $0.id == current }) {
                    Text(current).tag(current)
                }
            }
            Button(catalog.loading.contains(kind) ? "Loading…" : "Load Models") {
                Task { await catalog.load(kind, force: true) }
            }
            .disabled(catalog.loading.contains(kind) || !services.providers.isConfigured(kind))
        }
        if let error = catalog.errors[kind] {
            Text(error).font(.caption).foregroundStyle(.red)
        }
        Text(automaticDescription).font(.caption).foregroundStyle(.secondary)
    }

    private var automaticDescription: String {
        let preferred = ModelCatalog.preferred(for: kind, mode: store.settings.performanceMode)
        if kind == .openRouter { return "OpenRouter needs an explicit model. Choose a vision model that supports structured output." }
        if kind == .gemini {
            return "Automatic picks the newest stable Gemini \(store.settings.performanceMode == .fast ? "Flash" : "Pro") model your account offers (no preview models)."
        }
        if preferred.isEmpty { return "Choose a model." }
        return "Automatic picks a model for the \(store.settings.performanceMode.displayName) mode (e.g. \(preferred[0]))."
    }

    private func capabilityLine(_ c: ProviderCapabilities) -> String {
        var parts: [String] = []
        parts.append(c.visionInput ? "Vision" : "No vision")
        parts.append(c.nativeStructuredOutput ? "Structured output" : "Validated JSON")
        parts.append(c.nativeWebSearch ? "Web search" : "No native web search")
        parts.append(c.authMethod.displayName)
        return parts.joined(separator: " · ")
    }

    private func runTest() async {
        isTesting = true
        defer { isTesting = false }
        let provider = services.providers.provider(for: kind)
        do {
            let model = try await services.modelCatalog.resolveModel(for: kind, mode: .fast, settings: store.settings)
            let probe = ConnectionProbe.makeImage()
            let report = try await provider.testConnection(model: model, probeImage: probe.image,
                                                           expectedProbeText: probe.code)
            testSucceeded = report.succeeded && report.visionVerified
            testResult = report.message
        } catch let error as ProviderError {
            testSucceeded = false
            let info = error.errorInfo
            testResult = info.message + (info.recovery.map { " \($0)" } ?? "")
        } catch let error as PipelineError {
            testSucceeded = false
            testResult = error.errorInfo.message
        } catch {
            testSucceeded = false
            testResult = error.localizedDescription
        }
    }
}
