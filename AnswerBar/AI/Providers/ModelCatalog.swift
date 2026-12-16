import AnswerBarKit
import Foundation

/// Lists models from each provider's model endpoint and resolves the model for a capture.
@Observable
final class ModelCatalog {
    private(set) var models: [ProviderKind: [ModelInfo]] = [:]
    private(set) var loading: Set<ProviderKind> = []
    private(set) var errors: [ProviderKind: String] = [:]

    @ObservationIgnored private var loadedAt: [ProviderKind: Date] = [:]
    @ObservationIgnored private let factory: () -> ProviderFactory

    init(factory: @escaping () -> ProviderFactory) {
        self.factory = factory
    }

    func load(_ kind: ProviderKind, force: Bool = false) async {
        if !force, let date = loadedAt[kind], date.timeIntervalSinceNow > -3600, models[kind] != nil { return }
        guard !loading.contains(kind) else { return }
        loading.insert(kind)
        defer { loading.remove(kind) }
        do {
            let list = try await factory().provider(for: kind).listModels()
            models[kind] = list
            errors[kind] = nil
            loadedAt[kind] = Date()
        } catch {
            errors[kind] = (error as? ProviderError)?.errorInfo.message ?? error.localizedDescription
        }
    }

    func clear(_ kind: ProviderKind) {
        models[kind] = nil
        errors[kind] = nil
        loadedAt[kind] = nil
    }

    /// Preferred automatic choices per mode, most preferred first.
    nonisolated static func preferred(for kind: ProviderKind, mode: PerformanceMode) -> [String] {
        switch (kind, mode) {
        case (.anthropic, .accuracy): ["claude-opus-5-5"]
        case (.anthropic, .balanced): ["claude-sonnet-5-5"]
        case (.anthropic, .fast): ["claude-haiku-5-5"]
        case (.openAIAPI, .accuracy), (.openAIChatGPT, .accuracy): ["gpt-6.2-astra", "gpt-6.1-astra", "gpt-6.2-sol", "gpt-6.1-sol"]
        case (.openAIAPI, .balanced), (.openAIChatGPT, .balanced): ["gpt-6.2-sol", "gpt-6.1-sol"]
        case (.openAIAPI, .fast), (.openAIChatGPT, .fast): ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.1-sol"]
        // Gemini IDs carry a version; `automaticChoice` picks the newest stable one of the tier.
        case (.gemini, _): []
        case (.openRouter, _): []
        }
    }

    /// The model to use: the user's choice, else a mode-appropriate model the account offers.
    func resolveModel(for kind: ProviderKind, mode: PerformanceMode, settings: AppSettings) async throws -> String {
        if let chosen = settings.model(for: kind) { return chosen }
        if kind == .anthropic, let first = Self.preferred(for: kind, mode: mode).first { return first }
        if kind == .openRouter {
            throw PipelineError.notConfigured("Choose an OpenRouter model in Settings → AI Providers.")
        }
        await load(kind)
        if let choice = Self.automaticChoice(from: (models[kind] ?? []).map(\.id), kind: kind, mode: mode) {
            return choice
        }
        if let message = errors[kind] {
            throw PipelineError.notConfigured("Could not list \(kind.displayName) models: \(message)")
        }
        throw PipelineError.notConfigured("None of AnswerBar's automatic choices is available for this \(kind.displayName) account. Choose a model in Settings → AI Providers.")
    }

    /// The automatic model among the account's model IDs. Exact IDs only: never a partial match or
    /// simply the first listed model, which could be a preview, another tier or a non-chat model.
    nonisolated static func automaticChoice(from ids: [String], kind: ProviderKind, mode: PerformanceMode) -> String? {
        if kind == .gemini {
            return newestStableGemini(tier: mode == .fast ? "flash" : "pro", in: ids)
        }
        let available = Set(ids)
        return preferred(for: kind, mode: mode).first(where: available.contains)
    }

    /// The newest `gemini-<version>-<tier>` ID, for example `gemini-3.5-pro`. Preview, experimental,
    /// lite and dated variants have extra suffixes and are never picked automatically.
    nonisolated static func newestStableGemini(tier: String, in ids: [String]) -> String? {
        let prefix = "gemini-", suffix = "-\(tier)"
        var best: (version: [Int], id: String)?
        for id in ids where id.hasPrefix(prefix) && id.hasSuffix(suffix) && id.count > prefix.count + suffix.count {
            let middle = id.dropFirst(prefix.count).dropLast(suffix.count)
            let parts = middle.split(separator: ".", omittingEmptySubsequences: false)
            let version = parts.compactMap { Int($0) }
            guard !parts.isEmpty, version.count == parts.count else { continue }
            if let current = best, !current.version.lexicographicallyPrecedes(version) { continue }
            best = (version, id)
        }
        return best?.id
    }
}
