import AnswerBarKit
import Foundation

/// Which display a capture uses.
nonisolated enum DisplayChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case activeApplication
    case pointer
    case mainDisplay

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .activeApplication: "Display with the active app"
        case .pointer: "Display with the pointer"
        case .mainDisplay: "Main display"
        }
    }
}

/// A provider plus a model id, used for multi-model verification.
nonisolated struct ModelSelection: Codable, Hashable, Sendable, Identifiable {
    var provider: ProviderKind
    var model: String

    var id: String { "\(provider.rawValue)|\(model)" }
    var label: String { "\(provider.displayName): \(model)" }
}

/// All non-secret user settings. Secrets are never part of this type.
nonisolated struct AppSettings: Codable, Equatable, Sendable {
    var onboardingCompleted = false

    // General
    var displayChoice: DisplayChoice = .activeApplication

    // Keyboard shortcuts
    var captureHotkey: Hotkey? = .defaultCapture
    var nextHotkey: Hotkey? = .defaultNext
    var previousHotkey: Hotkey? = .defaultPrevious
    var batchHotkey: Hotkey? = .defaultBatch
    var batchNextHotkey: Hotkey? = .defaultBatchNext
    var batchPreviousHotkey: Hotkey? = .defaultBatchPrevious

    // AI providers
    var activeProvider: ProviderKind = .openAIChatGPT
    /// Selected model per provider (`ProviderKind.rawValue` → model id). Missing means automatic.
    var selectedModels: [String: String] = [:]

    // AI behavior
    var performanceMode: PerformanceMode = .accuracy
    var answersPerPage = 8

    // Verification
    var webVerification = true
    /// Web search on API-key providers is billed per search, so it needs its own opt-in.
    var webSearchOnPayPerUse = false
    var externalSearchFallback = false
    var multiModelEnabled = false
    var verifiers: [ModelSelection] = []
    var adjudicator: ModelSelection?

    // Study library
    var studyLibraryEnabled = true

    // History
    var historyEnabled = true
    /// Days to keep history; 0 keeps it until deleted.
    var historyRetentionDays = 30

    // Privacy
    var ocrEnabled = true
    var sendOCRText = true
    var redactPersonalData = true
    var maskMenuBar = true

    init() {}

    /// Whether a request that involves these providers may use web search. A pay-per-use
    /// provider anywhere in the request needs the explicit `webSearchOnPayPerUse` opt-in.
    func webSearchAllowed(for kinds: [ProviderKind]) -> Bool {
        webVerification && (webSearchOnPayPerUse || !kinds.contains(where: \.isPayPerUse))
    }

    func model(for kind: ProviderKind) -> String? {
        selectedModels[kind.rawValue].flatMap { $0.isEmpty ? nil : $0 }
    }

    mutating func setModel(_ model: String?, for kind: ProviderKind) {
        selectedModels[kind.rawValue] = (model?.isEmpty ?? true) ? nil : model
    }

    // Tolerant decoding: unknown or missing keys fall back to defaults, so new settings
    // never wipe a user's existing configuration. Optional hotkeys use an explicit
    // "disabled" flag so a cleared shortcut stays cleared.
    private enum CodingKeys: String, CodingKey {
        case onboardingCompleted, displayChoice, captureHotkey, nextHotkey, captureHotkeyDisabled,
             nextHotkeyDisabled, previousHotkey, previousHotkeyDisabled, batchHotkey, batchHotkeyDisabled,
             batchNextHotkey, batchNextHotkeyDisabled, batchPreviousHotkey, batchPreviousHotkeyDisabled, activeProvider, selectedModels, performanceMode, answersPerPage, webVerification,
             webSearchOnPayPerUse, externalSearchFallback, multiModelEnabled, verifiers, adjudicator, studyLibraryEnabled,
             historyEnabled, historyRetentionDays, ocrEnabled, sendOCRText, redactPersonalData, maskMenuBar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        onboardingCompleted = value(.onboardingCompleted, d.onboardingCompleted)
        displayChoice = value(.displayChoice, d.displayChoice)
        captureHotkey = value(.captureHotkeyDisabled, false) ? nil : value(.captureHotkey, d.captureHotkey!)
        nextHotkey = value(.nextHotkeyDisabled, false) ? nil : value(.nextHotkey, d.nextHotkey!)
        previousHotkey = value(.previousHotkeyDisabled, false) ? nil : value(.previousHotkey, d.previousHotkey!)
        batchHotkey = value(.batchHotkeyDisabled, false) ? nil : value(.batchHotkey, d.batchHotkey!)
        batchNextHotkey = value(.batchNextHotkeyDisabled, false) ? nil : value(.batchNextHotkey, d.batchNextHotkey!)
        batchPreviousHotkey = value(.batchPreviousHotkeyDisabled, false) ? nil
            : value(.batchPreviousHotkey, d.batchPreviousHotkey!)
        // Settings saved before Previous Question existed still hold the old Next default: move it
        // to the arrow pair. A shortcut the user picked (or picked again later) is never touched.
        let predatesPrevious = !c.contains(.previousHotkey) && !c.contains(.previousHotkeyDisabled)
        if predatesPrevious, nextHotkey == .legacyDefaultNext {
            nextHotkey = .defaultNext
        }
        activeProvider = value(.activeProvider, d.activeProvider)
        selectedModels = value(.selectedModels, d.selectedModels)
        performanceMode = value(.performanceMode, d.performanceMode)
        answersPerPage = min(max(value(.answersPerPage, d.answersPerPage), 3), 12)
        webVerification = value(.webVerification, d.webVerification)
        webSearchOnPayPerUse = value(.webSearchOnPayPerUse, d.webSearchOnPayPerUse)
        externalSearchFallback = value(.externalSearchFallback, d.externalSearchFallback)
        multiModelEnabled = value(.multiModelEnabled, d.multiModelEnabled)
        verifiers = value(.verifiers, d.verifiers)
        adjudicator = (try? c.decodeIfPresent(ModelSelection.self, forKey: .adjudicator)) ?? nil
        studyLibraryEnabled = value(.studyLibraryEnabled, d.studyLibraryEnabled)
        historyEnabled = value(.historyEnabled, d.historyEnabled)
        historyRetentionDays = max(value(.historyRetentionDays, d.historyRetentionDays), 0)
        ocrEnabled = value(.ocrEnabled, d.ocrEnabled)
        sendOCRText = value(.sendOCRText, d.sendOCRText)
        redactPersonalData = value(.redactPersonalData, d.redactPersonalData)
        maskMenuBar = value(.maskMenuBar, d.maskMenuBar)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(onboardingCompleted, forKey: .onboardingCompleted)
        try c.encode(displayChoice, forKey: .displayChoice)
        try c.encodeIfPresent(captureHotkey, forKey: .captureHotkey)
        try c.encode(captureHotkey == nil, forKey: .captureHotkeyDisabled)
        try c.encodeIfPresent(nextHotkey, forKey: .nextHotkey)
        try c.encode(nextHotkey == nil, forKey: .nextHotkeyDisabled)
        try c.encodeIfPresent(previousHotkey, forKey: .previousHotkey)
        try c.encode(previousHotkey == nil, forKey: .previousHotkeyDisabled)
        try c.encodeIfPresent(batchHotkey, forKey: .batchHotkey)
        try c.encode(batchHotkey == nil, forKey: .batchHotkeyDisabled)
        try c.encodeIfPresent(batchNextHotkey, forKey: .batchNextHotkey)
        try c.encode(batchNextHotkey == nil, forKey: .batchNextHotkeyDisabled)
        try c.encodeIfPresent(batchPreviousHotkey, forKey: .batchPreviousHotkey)
        try c.encode(batchPreviousHotkey == nil, forKey: .batchPreviousHotkeyDisabled)
        try c.encode(activeProvider, forKey: .activeProvider)
        try c.encode(selectedModels, forKey: .selectedModels)
        try c.encode(performanceMode, forKey: .performanceMode)
        try c.encode(answersPerPage, forKey: .answersPerPage)
        try c.encode(webVerification, forKey: .webVerification)
        try c.encode(webSearchOnPayPerUse, forKey: .webSearchOnPayPerUse)
        try c.encode(externalSearchFallback, forKey: .externalSearchFallback)
        try c.encode(multiModelEnabled, forKey: .multiModelEnabled)
        try c.encode(verifiers, forKey: .verifiers)
        try c.encodeIfPresent(adjudicator, forKey: .adjudicator)
        try c.encode(studyLibraryEnabled, forKey: .studyLibraryEnabled)
        try c.encode(historyEnabled, forKey: .historyEnabled)
        try c.encode(historyRetentionDays, forKey: .historyRetentionDays)
        try c.encode(ocrEnabled, forKey: .ocrEnabled)
        try c.encode(sendOCRText, forKey: .sendOCRText)
        try c.encode(redactPersonalData, forKey: .redactPersonalData)
        try c.encode(maskMenuBar, forKey: .maskMenuBar)
    }
}
