import AnswerBarKit
import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import AnswerBar

@Suite("Hotkeys")
struct HotkeyTests {
    private func hotkey(_ keyCode: Int, _ modifiers: Int) -> Hotkey {
        Hotkey(keyCode: UInt32(keyCode), carbonModifiers: UInt32(modifiers), keyLabel: "")
    }

    @Test func defaultsDisplayAsMacSymbols() {
        #expect(Hotkey.defaultCapture.displayString == "⌃⌥⌘A")
        #expect(Hotkey.defaultNext.displayString == "⌃⌥→")
        #expect(Hotkey.defaultPrevious.displayString == "⌃⌥←")
        #expect(Hotkey.defaultBatch.displayString == "⌃T")
        #expect(Hotkey.defaultBatchNext.displayString == "⌃.")
        #expect(Hotkey.defaultBatchPrevious.displayString == "⌃,")
        #expect(Hotkey.defaultCapture.accessibilityDescription.contains("Control"))
    }

    @Test func defaultShortcutsAreValidAndDistinct() {
        let defaults: [String: Hotkey] = ["capture": .defaultCapture, "next": .defaultNext,
                                          "previous": .defaultPrevious, "batch": .defaultBatch,
                                          "batchNext": .defaultBatchNext, "batchPrevious": .defaultBatchPrevious]
        for (name, hotkey) in defaults {
            let others = defaults.filter { $0.key != name }
            #expect(HotkeyValidator.problem(with: hotkey, others: others, systemHotkeys: []) == nil, "\(name)")
        }
    }

    @Test func arrowShortcutsShowInMenus() {
        #expect(Hotkey.defaultNext.menuKeyEquivalent == String(UnicodeScalar(NSRightArrowFunctionKey)!))
        #expect(Hotkey.defaultPrevious.menuKeyEquivalent == String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        #expect(Hotkey.defaultBatch.menuKeyEquivalent == "t")
        #expect(Hotkey.defaultBatchNext.menuKeyEquivalent == ".")
        #expect(Hotkey.defaultBatchPrevious.menuKeyEquivalent == ",")
    }

    @Test func batchAnswerShortcutsAreRegisteredOnlyWhileABatchIsShown() {
        var settings = AppSettings()
        let outside = HotkeyManager.Action.registrations(for: settings, batchShown: false)
        #expect(outside[.batchNext] == .some(nil), "outside a batch the keys stay with other apps")
        #expect(outside[.batchPrevious] == .some(nil))
        #expect(outside[.next] == .some(.defaultNext))
        #expect(outside[.capture] == .some(.defaultCapture))

        let shown = HotkeyManager.Action.registrations(for: settings, batchShown: true)
        #expect(shown[.batchNext] == .some(.defaultBatchNext))
        #expect(shown[.batchPrevious] == .some(.defaultBatchPrevious))
        #expect(shown.count == HotkeyManager.Action.allCases.count)

        settings.batchNextHotkey = nil
        #expect(HotkeyManager.Action.registrations(for: settings, batchShown: true)[.batchNext] == .some(nil))
    }

    @Test func equalityIgnoresTheLabel() {
        var relabeled = Hotkey.defaultCapture
        relabeled.keyLabel = "a"
        #expect(relabeled == Hotkey.defaultCapture)
        #expect(Set([relabeled, Hotkey.defaultCapture]).count == 1)
    }

    @Test func recordsFromKeyEvents() throws {
        let recorded = try #require(Hotkey.from(keyCode: UInt16(kVK_ANSI_A), modifiers: [.control, .option, .command],
                                                characters: "a"))
        #expect(recorded == Hotkey.defaultCapture)
        #expect(recorded.keyLabel == "A")
    }

    @Test func requiresAModifierExceptForFunctionKeys() {
        #expect(HotkeyValidator.problem(with: hotkey(kVK_ANSI_A, 0), others: [:], systemHotkeys: []) == .needsModifier)
        #expect(HotkeyValidator.problem(with: hotkey(kVK_ANSI_A, shiftKey), others: [:], systemHotkeys: [])
            == .needsModifier)
        #expect(HotkeyValidator.problem(with: hotkey(kVK_F6, 0), others: [:], systemHotkeys: []) == nil)
    }

    @Test(arguments: [(kVK_Space, cmdKey), (kVK_ANSI_Q, controlKey | cmdKey), (kVK_Tab, cmdKey),
                      (kVK_ANSI_4, shiftKey | cmdKey), (kVK_Escape, optionKey | cmdKey)])
    func rejectsReservedCombos(keyCode: Int, modifiers: Int) {
        guard case .reserved = HotkeyValidator.problem(with: hotkey(keyCode, modifiers), others: [:],
                                                       systemHotkeys: []) else {
            Issue.record("Expected a reserved-combination problem"); return
        }
    }

    @Test func rejectsCommandOnlyShortcutsThatCollideWithAppCommands() {
        guard case .reserved = HotkeyValidator.problem(with: hotkey(kVK_ANSI_C, cmdKey), others: [:],
                                                       systemHotkeys: []) else {
            Issue.record("⌘C must be rejected"); return
        }
        guard case .reserved = HotkeyValidator.problem(with: hotkey(kVK_ANSI_K, cmdKey | shiftKey), others: [:],
                                                       systemHotkeys: []) else {
            Issue.record("⇧⌘K must be rejected"); return
        }
    }

    @Test func detectsSystemShortcutsAndDuplicates() {
        let combo = Hotkey.defaultCapture
        #expect(HotkeyValidator.problem(with: combo, others: [:], systemHotkeys: [combo]) == .systemShortcut)
        #expect(HotkeyValidator.problem(with: combo, others: ["Next Question": combo], systemHotkeys: [])
            == .duplicate("Next Question"))
        #expect(HotkeyValidator.problem(with: combo, others: ["Next Question": .defaultNext], systemHotkeys: []) == nil)
    }
}

@Suite("Settings persistence")
struct AppSettingsTests {
    @Test func roundTripsDefaults() throws {
        let data = try JSONEncoder().encode(AppSettings())
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.captureHotkey == .defaultCapture)
        #expect(decoded.nextHotkey == .defaultNext)
        #expect(decoded.previousHotkey == .defaultPrevious)
        #expect(decoded.batchHotkey == .defaultBatch)
        #expect(decoded.batchNextHotkey == .defaultBatchNext)
        #expect(decoded.batchPreviousHotkey == .defaultBatchPrevious)
        #expect(decoded.performanceMode == .accuracy)
        #expect(decoded.activeProvider == AppSettings().activeProvider)
    }

    @Test func disabledShortcutsStayDisabled() throws {
        var settings = AppSettings()
        settings.captureHotkey = nil
        settings.previousHotkey = nil
        settings.batchHotkey = nil
        settings.batchPreviousHotkey = nil
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.captureHotkey == nil)
        #expect(decoded.previousHotkey == nil)
        #expect(decoded.batchHotkey == nil)
        #expect(decoded.batchPreviousHotkey == nil)
        #expect(decoded.nextHotkey == .defaultNext)
        #expect(decoded.batchNextHotkey == .defaultBatchNext)
    }

    @Test func batchAnswerShortcutsCanBeRecordedLikeAnyOther() throws {
        var settings = AppSettings()
        let controlJ = Hotkey(keyCode: UInt32(kVK_ANSI_J), carbonModifiers: UInt32(controlKey), keyLabel: "J")
        let controlK = Hotkey(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(controlKey), keyLabel: "K")
        settings.batchNextHotkey = controlK
        settings.batchPreviousHotkey = controlJ
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.batchNextHotkey == controlK)
        #expect(decoded.batchPreviousHotkey == controlJ)
        #expect(HotkeyManager.Action.batchNext.otherShortcuts(in: decoded)["Previous Answer in Batch"] == controlJ)
    }

    private func json(_ hotkey: Hotkey) throws -> String {
        String(decoding: try JSONEncoder().encode(hotkey), as: UTF8.self)
    }

    @Test func theOldDefaultNextShortcutMovesToTheArrowPair() throws {
        let old = #"{"nextHotkey": \#(try json(.legacyDefaultNext)), "nextHotkeyDisabled": false}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(decoded.nextHotkey == .defaultNext)
        #expect(decoded.previousHotkey == .defaultPrevious)
        #expect(decoded.batchHotkey == .defaultBatch)
    }

    @Test func aChosenNextShortcutIsKept() throws {
        let controlM = Hotkey(keyCode: UInt32(kVK_ANSI_M), carbonModifiers: UInt32(controlKey), keyLabel: "M")
        let custom = #"{"nextHotkey": \#(try json(controlM))}"#
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data(custom.utf8)).nextHotkey == controlM)

        // Picked again after the arrow defaults existed: a deliberate choice, so it stays.
        var settings = AppSettings()
        settings.nextHotkey = .legacyDefaultNext
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.nextHotkey == .legacyDefaultNext)
    }

    @Test func toleratesMissingUnknownAndInvalidValues() throws {
        let json = #"{"answersPerPage": 50, "performanceMode": "warp", "somethingNew": true}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(decoded.answersPerPage == 12)
        #expect(decoded.performanceMode == .accuracy)
        #expect(decoded.captureHotkey == .defaultCapture)
        #expect(decoded.historyEnabled)

        let empty = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(empty.answersPerPage == AppSettings().answersPerPage)
    }

    @Test func encodedSettingsContainNoSecrets() throws {
        let text = String(decoding: try JSONEncoder().encode(AppSettings()), as: UTF8.self).lowercased()
        for word in ["apikey", "token", "secret", "password"] {
            #expect(!text.contains(word))
        }
    }

    @Test func privacyAndCostDefaultsAreTheSafeOnes() {
        let settings = AppSettings()
        #expect(settings.redactPersonalData)
        #expect(settings.maskMenuBar)
        #expect(!settings.webSearchOnPayPerUse)
        #expect(!settings.externalSearchFallback)
        #expect(!settings.multiModelEnabled)
    }

    @Test func webSearchNeedsItsOwnOptInForPayPerUseProviders() {
        var settings = AppSettings()
        #expect(settings.webSearchAllowed(for: [.openAIChatGPT]))
        #expect(!settings.webSearchAllowed(for: [.anthropic]))
        #expect(!settings.webSearchAllowed(for: [.openAIChatGPT, .gemini]), "one billed verifier is enough to need the opt-in")
        settings.webSearchOnPayPerUse = true
        #expect(settings.webSearchAllowed(for: [.anthropic, .openRouter]))
        settings.webVerification = false
        #expect(!settings.webSearchAllowed(for: [.openAIChatGPT]))
    }

    @Test func settingsSavedBeforeTheOptInExistedDecodeToTheSafeValue() throws {
        let old = #"{"webVerification":true,"redactPersonalData":false}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(!decoded.webSearchOnPayPerUse)
        #expect(!decoded.redactPersonalData, "an explicit earlier choice is kept")
    }
}

@Suite("Automatic model choice")
struct ModelChoiceTests {
    @Test func onlyExactIDsArePicked() {
        #expect(ModelCatalog.automaticChoice(from: ["gpt-6.2-sol-mini", "gpt-6.1-sol"], kind: .openAIAPI, mode: .balanced) == "gpt-6.1-sol")
        #expect(ModelCatalog.automaticChoice(from: ["gpt-6.2-sol-preview", "text-embedding-4"], kind: .openAIAPI, mode: .balanced) == nil,
                "no partial match and no arbitrary first model")
        #expect(ModelCatalog.automaticChoice(from: [], kind: .openAIChatGPT, mode: .accuracy) == nil)
    }

    @Test func geminiPicksTheNewestStableModelOfTheTier() {
        let ids = ["gemini-2.5-pro", "gemini-3.5-pro-preview-06-05", "gemini-3-pro", "gemini-3.5-flash",
                   "gemini-3.5-flash-lite", "gemini-10-pro-exp", "text-embedding-005"]
        #expect(ModelCatalog.automaticChoice(from: ids, kind: .gemini, mode: .accuracy) == "gemini-3-pro")
        #expect(ModelCatalog.automaticChoice(from: ids, kind: .gemini, mode: .fast) == "gemini-3.5-flash")
        #expect(ModelCatalog.newestStableGemini(tier: "pro", in: ["gemini-2.5-pro", "gemini-2.10-pro"]) == "gemini-2.10-pro")
        #expect(ModelCatalog.newestStableGemini(tier: "pro", in: ["gemini--pro", "gemini-x-pro", "gemini-pro"]) == nil)
    }
}
