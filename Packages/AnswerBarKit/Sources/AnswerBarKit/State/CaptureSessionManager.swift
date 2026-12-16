import Foundation
import Observation

/// Failures the pipeline reports in domain terms.
public enum PipelineError: Error, Sendable, Equatable {
    case permissionRequired
    case displayUnavailable(String)
    case captureFailed(String)
    case notConfigured(String)

    public var errorInfo: AppErrorInfo {
        switch self {
        case .permissionRequired:
            return AppErrorInfo(kind: .permissionRequired, message: "AnswerBar needs Screen Recording permission.",
                                recovery: "Open System Settings → Privacy & Security → Screen & System Audio Recording and allow AnswerBar.")
        case .displayUnavailable(let m):
            return AppErrorInfo(kind: .displayUnavailable, message: m, recovery: "Choose another display in Settings → General.")
        case .captureFailed(let m):
            return AppErrorInfo(kind: .captureFailed, message: m, recovery: "Try again.")
        case .notConfigured(let m):
            return AppErrorInfo(kind: .providerNotConfigured, message: m, recovery: "Open Settings → AI Providers.")
        }
    }
}

public struct PipelineResult: Sendable {
    public var displayName: String?
    public var displayID: UInt32?
    public var output: AnalysisOutput

    public init(displayName: String?, displayID: UInt32?, output: AnalysisOutput) {
        self.displayName = displayName
        self.displayID = displayID
        self.output = output
    }
}

/// A screenshot that has been taken and prepared, waiting for analysis.
public protocol CapturedScreen: Sendable {
    var displayName: String? { get }
    var displayID: UInt32? { get }
    /// Analyzes the screenshot (the slow part: AI and verification).
    func analyze() async throws -> PipelineResult
}

/// Captures the screen, then analyzes it as a separate step, so batch mode can take the next
/// screenshot while earlier ones are still being analyzed. Implemented by the platform layer.
public protocol CapturePipeline: Sendable {
    /// Takes and prepares the screenshot. Quick: the question must still be on screen.
    func capture(sessionID: UUID) async throws -> any CapturedScreen
}

/// Receives finished sessions for History.
public protocol HistorySink: Sendable {
    func store(_ session: CompletedSession) async throws
}

/// Owns the active capture session, or the active batch.
///
/// Invariants:
/// * Starting a capture immediately replaces the active session (old results disappear at once),
///   cancels the superseded task and resets the active index.
/// * Results from a superseded session are ignored, even if they arrive later.
/// * Results are applied atomically in one assignment.
/// * A completed session is handed to History exactly once; superseded sessions never are.
/// * "Next question" only navigates the active session.
///
/// Batch mode: while a batch is collecting, the capture shortcut adds a screenshot to it instead
/// of replacing anything. Screenshots are analyzed in the background, at most
/// `maxConcurrentAnalyses` at a time and in capture order. Finishing the batch shows the first
/// answer; results that arrive later fill in their own place without moving the shown answer.
/// A new batch or a single capture discards the old batch, whose late results are ignored.
@MainActor
@Observable
public final class CaptureSessionManager {
    public private(set) var activeSession: CaptureSession?
    /// The batch that is collecting screenshots or showing their answers.
    public private(set) var activeBatch: CaptureBatch?
    /// Number of answer circles that fit in one menu-bar page; larger sets are paged, never truncated.
    public var answersPerPage: Int = 8
    /// Batch analyses that run at the same time.
    public var maxConcurrentAnalyses = 2
    /// The last history persistence problem, if any (shown in the menu, never blocks results).
    public private(set) var lastHistoryError: String?

    @ObservationIgnored private let pipeline: any CapturePipeline
    @ObservationIgnored private let history: (any HistorySink)?
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored private var batchTasks: [UUID: Task<Void, Never>] = [:]
    /// Screenshots waiting for an analysis slot, by batch item.
    @ObservationIgnored private var capturedScreens: [UUID: any CapturedScreen] = [:]
    @ObservationIgnored private var persistedSessionIDs: Set<UUID> = []
    @ObservationIgnored private let clock: @Sendable () -> Date

    public init(pipeline: any CapturePipeline, history: (any HistorySink)?, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.pipeline = pipeline
        self.history = history
        self.clock = clock
    }

    public var phase: CapturePhase { activeSession?.phase ?? .idle }

    /// Starts a new independent capture session, superseding any running or finished one.
    /// While a batch is collecting, adds a screenshot to the batch instead.
    @discardableResult
    public func startCapture() -> UUID {
        if isCollectingBatch { return addToBatch() }
        discardBatch()
        currentTask?.cancel()
        let session = CaptureSession(createdAt: clock(), phase: .capturing)
        activeSession = session
        let id = session.id
        currentTask = Task { [weak self] in
            await self?.run(id)
        }
        return id
    }

    /// Cancels the running capture, if any. In a batch: stops collecting and cancels the analyses
    /// that have not finished; finished answers stay.
    public func cancel() {
        if activeBatch != nil {
            cancelBatch()
            return
        }
        guard let session = activeSession, session.phase.isBusy else { return }
        currentTask?.cancel()
        currentTask = nil
        update(session.id) { $0.phase = .cancelled }
    }

    /// Clears the active result set or batch (e.g. the user dismisses it).
    public func clear() {
        currentTask?.cancel()
        currentTask = nil
        activeSession = nil
        discardBatch()
    }

    /// Advances to the next answer page of the current question, then to the next question,
    /// wrapping after the last one. Does nothing without an active, ready result set.
    /// In a finished batch: moves to the next answer and stops at the last one.
    public func next() {
        if activeBatch != nil {
            moveInBatch(forward: true)
            return
        }
        guard var session = activeSession, session.phase == .ready, !session.questions.isEmpty else { return }
        let pages = pageCount(for: session.questions[session.activeIndex])
        if session.activePage + 1 < pages {
            session.activePage += 1
        } else {
            session.activeIndex = (session.activeIndex + 1) % session.questions.count
            session.activePage = 0
        }
        activeSession = session
    }

    /// Goes back one answer page, then to the previous question, wrapping before the first one.
    /// In a finished batch: moves to the previous answer and stops at the first one.
    public func previous() {
        if activeBatch != nil {
            moveInBatch(forward: false)
            return
        }
        guard var session = activeSession, session.phase == .ready, !session.questions.isEmpty else { return }
        if session.activePage > 0 {
            session.activePage -= 1
        } else {
            session.activeIndex = (session.activeIndex - 1 + session.questions.count) % session.questions.count
            session.activePage = 0
        }
        activeSession = session
    }

    /// Makes the question at `index` active (first answer page). Ignored when out of range or not ready.
    public func select(questionAt index: Int) {
        guard var session = activeSession, session.phase == .ready, session.questions.indices.contains(index) else { return }
        session.activeIndex = index
        session.activePage = 0
        activeSession = session
    }

    public func pageCount(for question: QuestionResult) -> Int {
        let count = question.displayAnswerLabels.count
        let size = max(1, answersPerPage)
        return max(1, (count + size - 1) / size)
    }

    /// The answer labels on the currently shown page.
    public var visibleAnswerLabels: [String] {
        guard let session = activeSession, let question = session.activeQuestion else { return [] }
        let labels = question.displayAnswerLabels
        let size = max(1, answersPerPage)
        let start = min(labels.count, session.activePage * size)
        return Array(labels[start..<min(labels.count, start + size)])
    }

    // MARK: Pipeline

    private func run(_ id: UUID) async {
        do {
            let prepared = try await pipeline.capture(sessionID: id)
            try Task.checkCancellation()
            update(id) { session in
                session.phase = .analyzing
                session.displayName = prepared.displayName
                session.displayID = prepared.displayID
            }
            let result = try await prepared.analyze()
            try Task.checkCancellation()
            complete(id, with: result)
        } catch is CancellationError {
            update(id) { if $0.phase.isBusy { $0.phase = .cancelled } }
        } catch let error as PipelineError {
            update(id) { $0.phase = error == .permissionRequired ? .permissionRequired : .error(error.errorInfo) }
        } catch let error as ProviderError {
            if error == .cancelled {
                update(id) { $0.phase = .cancelled }
            } else {
                update(id) { $0.phase = .error(error.errorInfo) }
            }
        } catch {
            update(id) { $0.phase = .error(AppErrorInfo(kind: .unknown, message: Redactor.redact(String(describing: error)))) }
        }
    }

    /// Applies a finished result atomically, only if `id` is still the active session.
    private func complete(_ id: UUID, with result: PipelineResult) {
        guard var session = activeSession, session.id == id else { return }
        session.displayName = result.displayName ?? session.displayName
        session.displayID = result.displayID ?? session.displayID
        session.provider = result.output.provider
        session.questions = result.output.questions
        session.unsupportedQuestionCount = result.output.unsupportedCount
        session.verification = result.output.verification
        session.activeIndex = 0
        session.activePage = 0
        session.phase = result.output.questions.isEmpty ? .noQuestionsFound : .ready
        activeSession = session
        currentTask = nil
        persist(session)
    }

    private func persist(_ session: CaptureSession) {
        store(CompletedSession(id: session.id, createdAt: session.createdAt, completedAt: clock(),
                               displayName: session.displayName, provider: session.provider,
                               questions: session.questions, verification: session.verification,
                               unsupportedQuestionCount: session.unsupportedQuestionCount))
    }

    /// Hands a finished result to History once. Results without questions are not stored.
    private func store(_ completed: CompletedSession) {
        guard let history, !completed.questions.isEmpty, !persistedSessionIDs.contains(completed.id) else { return }
        persistedSessionIDs.insert(completed.id)
        Task { [weak self] in
            do {
                try await history.store(completed)
            } catch {
                self?.lastHistoryError = "Could not save to History: \(error.localizedDescription)"
            }
        }
    }

    private func update(_ id: UUID, _ mutate: (inout CaptureSession) -> Void) {
        guard var session = activeSession, session.id == id else { return }
        mutate(&session)
        activeSession = session
    }

    // MARK: Batch mode

    public var isCollectingBatch: Bool { activeBatch?.isCollecting == true }

    /// Starts batch mode or, while a batch is collecting, finishes it and shows its first answer.
    public func toggleBatch() {
        if isCollectingBatch { finishBatch() } else { startBatch() }
    }

    /// Shows the batch answer at `index` of `activeBatch.entries`. Ignored while collecting.
    public func selectBatchEntry(at index: Int) {
        guard var batch = activeBatch, !batch.isCollecting else { return }
        let entries = batch.entries
        guard entries.indices.contains(index) else { return }
        batch.position = CaptureBatch.Position(entry: entries[index])
        activeBatch = batch
    }

    private func startBatch() {
        clear()
        activeBatch = CaptureBatch(startedAt: clock())
    }

    private func finishBatch() {
        guard var batch = activeBatch else { return }
        guard let first = batch.entries.first else {
            activeBatch = nil
            return
        }
        batch.isCollecting = false
        batch.position = CaptureBatch.Position(entry: first)
        activeBatch = batch
    }

    private func discardBatch() {
        for task in batchTasks.values { task.cancel() }
        batchTasks = [:]
        capturedScreens = [:]
        activeBatch = nil
    }

    private func cancelBatch() {
        guard var batch = activeBatch else { return }
        for item in batch.items where item.status.isBusy {
            batchTasks.removeValue(forKey: item.id)?.cancel()
        }
        capturedScreens = [:]
        for index in batch.items.indices where batch.items[index].status.isBusy {
            batch.items[index].status = .cancelled
        }
        batch.isCollecting = false
        if batch.position == nil, let first = batch.entries.first {
            batch.position = CaptureBatch.Position(entry: first)
        }
        activeBatch = batch.items.isEmpty ? nil : batch
    }

    private func addToBatch() -> UUID {
        guard var batch = activeBatch else { return UUID() }
        let item = BatchItem(number: batch.items.count + 1, capturedAt: clock())
        batch.items.append(item)
        activeBatch = batch
        let batchID = batch.id
        let itemID = item.id
        let pipeline = self.pipeline
        batchTasks[itemID] = Task { [weak self] in
            let outcome: Result<any CapturedScreen, Error>
            do {
                outcome = .success(try await pipeline.capture(sessionID: itemID))
            } catch {
                outcome = .failure(error)
            }
            self?.finishCapture(itemID, in: batchID, outcome: outcome)
        }
        return itemID
    }

    private func finishCapture(_ itemID: UUID, in batchID: UUID, outcome: Result<any CapturedScreen, Error>) {
        guard let item = item(itemID, in: batchID), item.status == .capturing else { return }
        batchTasks[itemID] = nil
        switch outcome {
        case .success(let screen):
            capturedScreens[itemID] = screen
            updateItem(itemID, in: batchID) { item in
                item.status = .waiting
                item.displayName = screen.displayName
            }
        case .failure(let error):
            updateItem(itemID, in: batchID) { $0.status = Self.batchStatus(for: error) }
        }
        startWaitingAnalyses()
    }

    /// Starts waiting analyses in capture order while fewer than `maxConcurrentAnalyses` run.
    /// A screenshot still being taken holds back the later ones, so answers arrive in order.
    private func startWaitingAnalyses() {
        guard let batch = activeBatch else { return }
        var running = batch.items.filter { $0.status == .analyzing }.count
        for item in batch.items {
            guard running < max(1, maxConcurrentAnalyses), item.status != .capturing else { break }
            guard item.status == .waiting, let screen = capturedScreens.removeValue(forKey: item.id) else { continue }
            running += 1
            let batchID = batch.id
            let itemID = item.id
            updateItem(itemID, in: batchID) { $0.status = .analyzing }
            batchTasks[itemID] = Task { [weak self] in
                let outcome: Result<PipelineResult, Error>
                do {
                    outcome = .success(try await screen.analyze())
                } catch {
                    outcome = .failure(error)
                }
                self?.finishAnalysis(itemID, in: batchID, outcome: outcome)
            }
        }
    }

    private func finishAnalysis(_ itemID: UUID, in batchID: UUID, outcome: Result<PipelineResult, Error>) {
        guard let item = item(itemID, in: batchID), item.status == .analyzing else { return }
        batchTasks[itemID] = nil
        switch outcome {
        case .success(let result):
            updateItem(itemID, in: batchID) { item in
                item.displayName = result.displayName ?? item.displayName
                item.provider = result.output.provider
                item.questions = result.output.questions
                item.unsupportedQuestionCount = result.output.unsupportedCount
                item.verification = result.output.verification
                item.status = result.output.questions.isEmpty ? .noQuestions : .ready
            }
            if let done = self.item(itemID, in: batchID) {
                store(CompletedSession(id: done.id, createdAt: done.capturedAt, completedAt: clock(),
                                       displayName: done.displayName, provider: done.provider,
                                       questions: done.questions, verification: done.verification,
                                       unsupportedQuestionCount: done.unsupportedQuestionCount))
            }
        case .failure(let error):
            updateItem(itemID, in: batchID) { $0.status = Self.batchStatus(for: error) }
        }
        startWaitingAnalyses()
    }

    private func moveInBatch(forward: Bool) {
        guard var batch = activeBatch, !batch.isCollecting, var position = batch.position,
              let index = batch.activeEntryIndex else { return }
        let entries = batch.entries
        if forward {
            if let question = entries[index].question, position.page + 1 < pageCount(for: question) {
                position.page += 1
            } else if index + 1 < entries.count {
                position = CaptureBatch.Position(entry: entries[index + 1])
            }
        } else if position.page > 0 {
            position.page -= 1
        } else if index > 0 {
            position = CaptureBatch.Position(entry: entries[index - 1])
        }
        batch.position = position
        activeBatch = batch
    }

    private func item(_ itemID: UUID, in batchID: UUID) -> BatchItem? {
        guard let batch = activeBatch, batch.id == batchID else { return nil }
        return batch.items.first { $0.id == itemID }
    }

    private func updateItem(_ itemID: UUID, in batchID: UUID, _ mutate: (inout BatchItem) -> Void) {
        guard var batch = activeBatch, batch.id == batchID,
              let index = batch.items.firstIndex(where: { $0.id == itemID }) else { return }
        mutate(&batch.items[index])
        activeBatch = batch
    }

    private static func batchStatus(for error: Error) -> BatchItem.Status {
        switch error {
        case is CancellationError:
            return .cancelled
        case let error as PipelineError:
            return .failed(error.errorInfo)
        case let error as ProviderError:
            return error == .cancelled ? .cancelled : .failed(error.errorInfo)
        default:
            return .failed(AppErrorInfo(kind: .unknown, message: Redactor.redact(String(describing: error))))
        }
    }
}
