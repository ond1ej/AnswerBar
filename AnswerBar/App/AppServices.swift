import AnswerBarKit
import Foundation

/// The app's long-lived services, created once at launch.
@Observable
final class AppServices: CapturePlanning {
    let settingsStore: SettingsStore
    let keychain: KeychainService
    let chatGPT: ChatGPTAuthService
    let studyLibrary: StudyLibrary
    let history: HistoryStore
    @ObservationIgnored private(set) var modelCatalog: ModelCatalog!
    @ObservationIgnored let engine = QuestionAnalysisEngine()

    init(defaults: UserDefaults = .standard, keychain: KeychainService = KeychainService(),
         inMemoryHistory: Bool = false) {
        let settingsStore = SettingsStore(defaults: defaults)
        self.settingsStore = settingsStore
        self.keychain = keychain
        self.chatGPT = ChatGPTAuthService(keychain: keychain, defaults: defaults)
        self.studyLibrary = StudyLibrary()
        self.history = HistoryStore(inMemory: inMemoryHistory,
                                    isEnabled: { settingsStore.settings.historyEnabled },
                                    retentionDays: { settingsStore.settings.historyRetentionDays })
        self.modelCatalog = ModelCatalog(factory: { [unowned self] in self.providers })
        history.purgeExpired()
    }

    var settings: AppSettings { settingsStore.settings }

    var providers: ProviderFactory { ProviderFactory(keychain: keychain, chatGPT: chatGPT) }

    func makePlan() async throws -> CapturePlan {
        let settings = settingsStore.settings
        let factory = providers
        let kind = settings.activeProvider
        guard factory.isConfigured(kind) else {
            throw PipelineError.notConfigured(kind == .openAIChatGPT
                ? "Sign in with ChatGPT in Settings → AI Providers."
                : "Add your \(kind.displayName) API key in Settings → AI Providers.")
        }
        let target = DisplayResolver.resolve(settings.displayChoice)
        let model = try await modelCatalog.resolveModel(for: kind, mode: settings.performanceMode, settings: settings)
        let primary = ModelTarget(provider: factory.provider(for: kind), model: model)

        var verifiers: [ModelTarget] = []
        var adjudicator: ModelTarget?
        var involvedKinds = [kind]
        if settings.multiModelEnabled {
            let chosen = settings.verifiers
                .filter { factory.isConfigured($0.provider) && !($0.provider == kind && $0.model == model) }
                .prefix(3)
            verifiers = chosen.map { ModelTarget(provider: factory.provider(for: $0.provider), model: $0.model) }
            involvedKinds += chosen.map(\.provider)
            if let a = settings.adjudicator, factory.isConfigured(a.provider) {
                adjudicator = ModelTarget(provider: factory.provider(for: a.provider), model: a.model)
                involvedKinds.append(a.provider)
            } else if !verifiers.isEmpty {
                adjudicator = primary
            }
        }
        let webSearch = settings.webSearchAllowed(for: involvedKinds)

        let useStudy = settings.studyLibraryEnabled && !studyLibrary.index.isEmpty
        return CapturePlan(
            target: target,
            mode: settings.performanceMode,
            runOCR: settings.ocrEnabled,
            sendOCRText: settings.ocrEnabled && settings.sendOCRText,
            redactPersonalData: settings.redactPersonalData,
            maskMenuBar: settings.maskMenuBar,
            webVerification: webSearch,
            primary: primary,
            verifiers: verifiers,
            adjudicator: adjudicator,
            studyIndex: useStudy ? studyLibrary.index : nil,
            studyDocuments: studyLibrary.enabledDocumentIDs,
            searchProvider: webSearch && settings.externalSearchFallback ? factory.searchProvider : nil)
    }
}
