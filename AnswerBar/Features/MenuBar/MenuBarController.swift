import AnswerBarKit
import AppKit

/// Two status items: a non-interactive answer indicator, and a separate control item with the app menu.
final class MenuBarController: NSObject, NSMenuDelegate {
    /// Autosave names: macOS keeps each item's place and visibility in the app's defaults under them.
    static let controlItemName = "AnswerBarMenu"
    static let answerItemName = "AnswerBarAnswer"

    private let controlItem: NSStatusItem
    private let answer: AnswerIndicator
    private unowned let coordinator: AppCoordinator

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        let items = Self.makeStatusItems()
        controlItem = items.control
        answer = AnswerIndicator(item: items.answer)
        super.init()

        if let button = controlItem.button {
            let image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "AnswerBar")
            image?.isTemplate = true
            button.image = image
            button.setAccessibilityLabel("AnswerBar")
            button.toolTip = "AnswerBar"
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        controlItem.menu = menu
        observe()
    }

    /// Creates the two status items, each with a saved place (see `StatusItemPlacement`): the answer at
    /// the right end of the app icons, and the menu icon just left of it unless the user has dragged it
    /// elsewhere. On a full menu bar macOS then hides other apps' icons before AnswerBar's.
    static func makeStatusItems(
        defaults: UserDefaults = .standard,
        make: @MainActor (_ autosaveName: String, _ length: CGFloat) -> NSStatusItem = systemStatusItem
    ) -> (answer: NSStatusItem, control: NSStatusItem) {
        StatusItemPlacement.setUnlessSaved(StatusItemPlacement.nextToRightmost, for: controlItemName, in: defaults)
        let control = make(controlItemName, NSStatusItem.squareLength)
        StatusItemPlacement.set(StatusItemPlacement.rightmost, for: answerItemName, in: defaults)
        let answer = make(answerItemName, NSStatusItem.variableLength)
        return (answer, control)
    }

    private static func systemStatusItem(autosaveName: String, length: CGFloat) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: length)
        item.autosaveName = autosaveName
        return item
    }

    // MARK: Answer indicator

    private func observe() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func render() {
        let manager = coordinator.manager
        let perPage = coordinator.services.settings.answersPerPage
        let display = manager.activeBatch.map { MenuBarDisplay.make(batch: $0, answersPerPage: perPage) }
            ?? MenuBarDisplay.make(session: manager.activeSession, answersPerPage: perPage)
        answer.show(display)
    }

    // MARK: Control menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let batch = coordinator.manager.activeBatch {
            addBatchItems(batch, to: menu)
        } else {
            addSessionItems(coordinator.manager.activeSession, to: menu)
        }
        if let error = coordinator.manager.lastHistoryError {
            menu.addItem(disabledItem("History: \(error)"))
        }
        menu.addItem(.separator())
        addCommands(to: menu)

        menu.addItem(.separator())
        menu.addItem(action("Practice Test…", #selector(showPractice)))
        menu.addItem(action("Study Library…", #selector(showStudyLibrary)))
        menu.addItem(action("History…", #selector(showHistory)))
        let settingsItem = action("Settings…", #selector(showSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quit = action("Quit AnswerBar", #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func addCommands(to menu: NSMenu) {
        let manager = coordinator.manager
        let settings = coordinator.services.settings
        let session = manager.activeSession
        let batch = manager.activeBatch
        let collecting = manager.isCollectingBatch

        let capture = action(collecting ? "Add Screenshot to Batch" : "Capture and Analyze", #selector(capture))
        apply(settings.captureHotkey, to: capture)
        capture.isEnabled = collecting || !(session?.phase.isBusy ?? false)
        menu.addItem(capture)
        let toggle = action(collecting ? "Finish Batch" : "Start Batch", #selector(toggleBatch))
        apply(settings.batchHotkey, to: toggle)
        menu.addItem(toggle)

        let canMove: Bool
        if let batch {
            canMove = !batch.isCollecting && !batch.entries.isEmpty
        } else {
            canMove = session?.phase == .ready && !(session?.questions.isEmpty ?? true)
        }
        // In a batch, show the batch keys when the user set them, otherwise Next/Previous Question.
        let inBatch = batch != nil
        let next = action(inBatch ? "Next Answer" : "Next Question", #selector(nextQuestion))
        apply(inBatch ? settings.batchNextHotkey ?? settings.nextHotkey : settings.nextHotkey, to: next)
        next.isEnabled = canMove
        menu.addItem(next)
        let previous = action(inBatch ? "Previous Answer" : "Previous Question", #selector(previousQuestion))
        apply(inBatch ? settings.batchPreviousHotkey ?? settings.previousHotkey : settings.previousHotkey, to: previous)
        previous.isEnabled = canMove
        menu.addItem(previous)

        let busy = batch.map { $0.items.contains { $0.status.isBusy } } ?? (session?.phase.isBusy == true)
        if busy || collecting {
            menu.addItem(action(batch == nil ? "Cancel Analysis" : "Cancel Batch", #selector(cancelAnalysis)))
        } else if batch != nil || session != nil {
            menu.addItem(action("Clear Answers", #selector(clearAnswers)))
        }
        if session?.phase == .ready || !(batch?.items.isEmpty ?? true) {
            menu.addItem(action("Show Details…", #selector(showDetails)))
        }
    }

    // MARK: Batch

    private func addBatchItems(_ batch: CaptureBatch, to menu: NSMenu) {
        let settings = coordinator.services.settings
        let count = batch.capturedCount
        let screenshots = "\(count) screenshot\(count == 1 ? "" : "s")"
        if batch.isCollecting {
            menu.addItem(disabledItem("Batch mode — \(screenshots), \(batch.analyzedCount) analyzed"))
            let capture = settings.captureHotkey?.displayString ?? "Capture and Analyze"
            let finish = settings.batchHotkey?.displayString ?? "Finish Batch"
            menu.addItem(disabledItem("Press \(capture) for each question, then \(finish) to finish."))
        } else {
            if batch.analyzedCount < count {
                menu.addItem(disabledItem("Batch — \(batch.analyzedCount) of \(screenshots) analyzed"))
            } else {
                menu.addItem(disabledItem("Batch — \(screenshots)"))
            }
            if let next = (settings.batchNextHotkey ?? settings.nextHotkey)?.displayString,
               let previous = (settings.batchPreviousHotkey ?? settings.previousHotkey)?.displayString {
                menu.addItem(disabledItem("Move with \(next) and \(previous)."))
            }
        }

        let entries = batch.entries
        let active = batch.activeEntryIndex
        for (index, entry) in entries.enumerated() {
            let item = NSMenuItem(title: entryTitle(entry), action: #selector(selectBatchEntry(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = !batch.isCollecting
            item.state = index == active ? .on : .off
            item.toolTip = entry.question?.text ?? failureMessage(entry.status)
            menu.addItem(item)
        }

        let failures = batch.items.compactMap { item -> AppErrorInfo? in
            if case .failed(let info) = item.status { info } else { nil }
        }
        if failures.contains(where: { $0.kind == .permissionRequired }) {
            menu.addItem(action("Open Screen Recording Settings…", #selector(openScreenRecordingSettings)))
        }
        if failures.contains(where: { [.providerNotConfigured, .invalidCredentials, .authExpired, .notEligible].contains($0.kind) }) {
            menu.addItem(action("Open AI Provider Settings…", #selector(openProviderSettings)))
        }
    }

    private func entryTitle(_ entry: BatchEntry) -> String {
        if let question = entry.question {
            return questionTitle(question, number: entry.displayNumber)
        }
        let number = MenuBarDisplay.formattedNumber(entry.displayNumber)
        switch entry.status {
        case .capturing: return "\(number) capturing…"
        case .waiting: return "\(number) waiting…"
        case .analyzing: return "\(number) analyzing…"
        case .noQuestions, .ready: return "\(number) no question found"
        case .failed: return "\(number) failed"
        case .cancelled: return "\(number) cancelled"
        }
    }

    private func failureMessage(_ status: BatchItem.Status) -> String? {
        if case .failed(let info) = status { info.message } else { nil }
    }

    // MARK: Single capture

    private func addSessionItems(_ session: CaptureSession?, to menu: NSMenu) {
        menu.addItem(disabledItem(statusLine(for: session)))
        if let session {
            switch session.phase {
            case .ready:
                for (index, question) in session.questions.enumerated() {
                    let item = NSMenuItem(title: questionTitle(question), action: #selector(selectQuestion(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = index
                    item.state = index == session.activeIndex ? .on : .off
                    item.toolTip = question.text
                    menu.addItem(item)
                }
                if session.unsupportedQuestionCount > 0 {
                    let n = session.unsupportedQuestionCount
                    menu.addItem(disabledItem("\(n) unsupported question\(n == 1 ? "" : "s") (open-ended) skipped"))
                }
                if let note = verificationNote(session.verification) {
                    menu.addItem(disabledItem(note))
                }
            case .error(let info):
                menu.addItem(disabledItem(info.message))
                if let recovery = info.recovery { menu.addItem(disabledItem(recovery)) }
                if [.providerNotConfigured, .invalidCredentials, .authExpired, .notEligible].contains(info.kind) {
                    menu.addItem(action("Open AI Provider Settings…", #selector(openProviderSettings)))
                }
            case .permissionRequired:
                menu.addItem(disabledItem("Allow AnswerBar in Screen & System Audio Recording."))
                menu.addItem(action("Open Screen Recording Settings…", #selector(openScreenRecordingSettings)))
            case .noQuestionsFound:
                menu.addItem(disabledItem("No single-choice, multiple-choice or true/false question was fully visible."))
            default:
                break
            }
        }
    }

    private func statusLine(for session: CaptureSession?) -> String {
        guard let session else { return "AnswerBar — Ready to capture" }
        switch session.phase {
        case .ready:
            let n = session.questions.count
            let model = session.provider.map { " · \($0.model)" } ?? ""
            return "\(n) question\(n == 1 ? "" : "s")\(model)"
        case .analyzing:
            return "Analyzing\(session.displayName.map { " (\($0))" } ?? "")…"
        default:
            return session.phase.label
        }
    }

    private func questionTitle(_ question: QuestionResult, number shownNumber: String? = nil) -> String {
        let number = MenuBarDisplay.formattedNumber(shownNumber ?? question.displayNumber)
        let answer: String
        if question.completion == .incomplete {
            answer = "incomplete"
        } else if question.isResolved, !question.displayAnswerLabels.isEmpty {
            answer = question.displayAnswerLabels.map { "(\($0))" }.joined()
        } else {
            answer = "unresolved"
        }
        return "\(number) \(answer)  —  \(question.verification.displayName)"
    }

    private func verificationNote(_ summary: VerificationSummary?) -> String? {
        guard let summary else { return nil }
        if summary.webSearchRequested && !summary.webSearchPerformed {
            return "Web verification not performed" + (summary.webSearchUnavailableReason.map { ": \($0)" } ?? "")
        }
        if summary.multiModelEnabled && summary.disagreements > 0 {
            return "Models disagreed on \(summary.disagreements) question(s)"
        }
        return nil
    }

    private func apply(_ hotkey: Hotkey?, to item: NSMenuItem) {
        guard let hotkey, !hotkey.menuKeyEquivalent.isEmpty else { return }
        item.keyEquivalent = hotkey.menuKeyEquivalent
        item.keyEquivalentModifierMask = hotkey.cocoaModifiers
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title.count > 90 ? String(title.prefix(89)) + "…" : title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.toolTip = title
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func selectQuestion(_ sender: NSMenuItem) { coordinator.manager.select(questionAt: sender.tag) }
    @objc private func selectBatchEntry(_ sender: NSMenuItem) { coordinator.manager.selectBatchEntry(at: sender.tag) }
    @objc private func capture() { coordinator.capture() }
    @objc private func toggleBatch() { coordinator.toggleBatch() }
    @objc private func nextQuestion() { coordinator.manager.next() }
    @objc private func previousQuestion() { coordinator.manager.previous() }
    @objc private func cancelAnalysis() { coordinator.manager.cancel() }
    @objc private func clearAnswers() { coordinator.manager.clear() }
    @objc private func showDetails() { coordinator.windows.show(.currentResults) }
    @objc private func showPractice() { coordinator.windows.show(.practice) }
    @objc private func showStudyLibrary() { coordinator.windows.show(.studyLibrary) }
    @objc private func showHistory() { coordinator.windows.show(.history) }
    @objc private func showSettings() { coordinator.showSettings() }
    @objc private func openProviderSettings() { coordinator.showSettings(.providers) }
    @objc private func openScreenRecordingSettings() { NSWorkspace.shared.open(ScreenRecordingPermission.settingsURL) }
    @objc private func quit() { NSApp.terminate(nil) }
}
