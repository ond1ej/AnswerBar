import Foundation
import Testing
@testable import AnswerBarKit

/// One unnumbered question (as on most exam pages) whose answer is `answer`.
private func unnumbered(_ answer: String) -> QuestionResult {
    makeQuestion("1", labels: ["A", "B", "C", "D"], answers: [answer], printed: false)
}

/// "number answers" of an entry, e.g. "2 B"; a placeholder shows only its number.
private func shown(_ entry: BatchEntry?) -> String? {
    guard let entry else { return nil }
    guard let question = entry.question else { return entry.displayNumber }
    return "\(entry.displayNumber) \(question.displayAnswerLabels.joined())"
}

@MainActor
@Suite("Batch mode")
struct BatchTests {
    private func make() -> (ControlledPipeline, CaptureSessionManager, RecordingHistory) {
        let pipeline = ControlledPipeline()
        let history = RecordingHistory()
        return (pipeline, CaptureSessionManager(pipeline: pipeline, history: history), history)
    }

    @Test func answersAppearInCaptureOrderOnceTheBatchIsFinished() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        #expect(manager.isCollectingBatch)
        let ids = (0..<3).map { _ in manager.startCapture() }
        #expect(manager.activeBatch?.items.map(\.number) == [1, 2, 3])

        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        pipeline.resolve(ids[1], questions: [unnumbered("B")])
        await eventually { pipeline.isPending(ids[2]) }
        pipeline.resolve(ids[2], questions: [unnumbered("A")])
        pipeline.resolve(ids[0], questions: [unnumbered("C")])
        await eventually { manager.activeBatch?.items.allSatisfy { $0.status == .ready } == true }

        manager.next()   // ignored while still collecting
        #expect(manager.activeBatch?.activeEntry == nil)
        manager.toggleBatch()
        #expect(!manager.isCollectingBatch)

        var seen: [String?] = []
        for _ in 0..<3 {
            seen.append(shown(manager.activeBatch?.activeEntry))
            manager.next()
        }
        #expect(seen == ["1 C", "2 B", "3 A"])
        manager.previous()
        #expect(shown(manager.activeBatch?.activeEntry) == "2 B")
    }

    @Test func atMostTwoAnalysesRunAtOnceAndTheyStartWhileStillCollecting() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        let ids = (0..<4).map { _ in manager.startCapture() }
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(!pipeline.isPending(ids[2]) && !pipeline.isPending(ids[3]))
        #expect(manager.activeBatch?.items.map(\.status) == [.analyzing, .analyzing, .waiting, .waiting])
        #expect(manager.isCollectingBatch)

        pipeline.resolve(ids[0], questions: [unnumbered("A")])
        await eventually { pipeline.isPending(ids[2]) }
        #expect(!pipeline.isPending(ids[3]))
    }

    @Test func analysesStartInCaptureOrderEvenWhenALaterScreenshotIsReadyFirst() async {
        let (pipeline, manager, _) = make()
        pipeline.holdCaptures()
        manager.toggleBatch()
        let ids = (0..<3).map { _ in manager.startCapture() }
        await eventually { ids.allSatisfy { pipeline.isCaptureHeld($0) } }

        pipeline.releaseCapture(ids[2])
        await eventually { manager.activeBatch?.items[2].status == .waiting }
        #expect(manager.activeBatch?.items[2].status == .waiting)   // earlier screenshots go first
        #expect(!pipeline.isPending(ids[2]))

        pipeline.releaseCapture(ids[1])
        pipeline.releaseCapture(ids[0])
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        #expect(pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]))
        #expect(!pipeline.isPending(ids[2]))
    }

    @Test func theShownAnswerStaysPutWhileLaterResultsArrive() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        let ids = (0..<2).map { _ in manager.startCapture() }
        manager.toggleBatch()
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        #expect(manager.activeBatch?.activeEntry?.itemNumber == 1)
        #expect(manager.activeBatch?.activeEntry?.question == nil)   // still being analyzed

        pipeline.resolve(ids[1], questions: [unnumbered("D")])
        await eventually { manager.activeBatch?.items[1].status == .ready }
        #expect(manager.activeBatch?.activeEntry?.itemNumber == 1)

        // Two questions on the first screenshot: both get their own place, in order.
        pipeline.resolve(ids[0], questions: [unnumbered("A"), unnumbered("B")])
        await eventually { manager.activeBatch?.items[0].status == .ready }
        #expect(manager.activeBatch?.entries.map(\.displayNumber) == ["1", "2", "3"])
        #expect(shown(manager.activeBatch?.activeEntry) == "1 A")
        manager.next()
        #expect(shown(manager.activeBatch?.activeEntry) == "2 B")
        manager.next()
        #expect(shown(manager.activeBatch?.activeEntry) == "3 D")
    }

    @Test func navigationStopsAtBothEndsOfTheBatch() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        let ids = (0..<2).map { _ in manager.startCapture() }
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        pipeline.resolve(ids[0], questions: [unnumbered("A")])
        pipeline.resolve(ids[1], questions: [unnumbered("B")])
        manager.toggleBatch()
        await eventually { manager.activeBatch?.items.allSatisfy { $0.status == .ready } == true }
        manager.previous()
        #expect(shown(manager.activeBatch?.activeEntry) == "1 A")
        manager.next(); manager.next(); manager.next()
        #expect(shown(manager.activeBatch?.activeEntry) == "2 B")
    }

    @Test func printedNumbersAreKeptAndAssignedOnesAreMarked() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        let ids = (0..<2).map { _ in manager.startCapture() }
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        pipeline.resolve(ids[0], questions: [makeQuestion("12", labels: ["A", "B"], answers: ["B"])])
        pipeline.resolve(ids[1], questions: [unnumbered("C")])
        manager.toggleBatch()
        await eventually { manager.activeBatch?.items.allSatisfy { $0.status == .ready } == true }
        #expect(manager.activeBatch?.entries.map(\.displayNumber) == ["12", "#2"])
    }

    @Test func failedAndEmptyCapturesKeepTheirPlace() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        let ids = (0..<3).map { _ in manager.startCapture() }
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        pipeline.fail(ids[0], with: ProviderError.timeout)
        pipeline.resolve(ids[1], questions: [])
        await eventually { pipeline.isPending(ids[2]) }
        pipeline.resolve(ids[2], questions: [unnumbered("A")])
        manager.toggleBatch()
        await eventually { manager.activeBatch?.items[2].status == .ready }
        #expect(manager.activeBatch?.items.map(\.status)
                == [.failed(ProviderError.timeout.errorInfo), .noQuestions, .ready])
        #expect(manager.activeBatch?.entries.map(\.displayNumber) == ["1", "2", "3"])
        #expect(manager.activeBatch?.entries.map { $0.question == nil } == [true, true, false])
    }

    @Test func aFailedScreenshotIsShownForThatCapture() async {
        let (pipeline, manager, _) = make()
        pipeline.failCaptures(with: PipelineError.permissionRequired)
        manager.toggleBatch()
        manager.startCapture()
        await eventually { manager.activeBatch?.items.first?.status != .capturing }
        #expect(manager.activeBatch?.items.first?.status == .failed(PipelineError.permissionRequired.errorInfo))
    }

    @Test func eachAnalyzedCaptureGoesToHistoryOnce() async {
        let (pipeline, manager, history) = make()
        manager.toggleBatch()
        let ids = (0..<2).map { _ in manager.startCapture() }
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        pipeline.resolve(ids[0], questions: [unnumbered("A")])
        pipeline.resolve(ids[1], questions: [])
        manager.toggleBatch()
        await eventually { manager.activeBatch?.items.allSatisfy { !$0.status.isBusy } == true }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(await history.stored.map(\.id) == [ids[0]])
    }

    @Test func aNewBatchOrASingleCaptureDiscardsTheOldBatch() async {
        let (pipeline, manager, history) = make()
        manager.toggleBatch()
        let old = manager.startCapture()
        await eventually { pipeline.isPending(old) }
        manager.toggleBatch()   // finish
        let oldBatch = manager.activeBatch?.id
        manager.toggleBatch()   // a new batch
        #expect(manager.activeBatch?.id != oldBatch)
        #expect(manager.activeBatch?.items.isEmpty == true)

        // The old batch's late answer must not appear anywhere.
        pipeline.resolve(old, questions: [unnumbered("A")])
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(manager.activeBatch?.items.isEmpty == true)
        #expect(await history.stored.isEmpty)

        manager.startCapture()   // still collecting: goes into the batch
        #expect(manager.activeBatch?.items.count == 1)
        manager.toggleBatch()
        manager.startCapture()   // not collecting: a single capture replaces the batch
        #expect(manager.activeBatch == nil)
        #expect(manager.activeSession != nil)
    }

    @Test func finishingAnEmptyBatchShowsNothing() {
        let (_, manager, _) = make()
        manager.toggleBatch()
        manager.toggleBatch()
        #expect(manager.activeBatch == nil)
        #expect(!manager.isCollectingBatch)
    }

    @Test func cancelStopsRemainingAnalysesAndKeepsFinishedAnswers() async {
        let (pipeline, manager, _) = make()
        manager.toggleBatch()
        let ids = (0..<3).map { _ in manager.startCapture() }
        await eventually { pipeline.isPending(ids[0]) && pipeline.isPending(ids[1]) }
        pipeline.resolve(ids[0], questions: [unnumbered("A")])
        await eventually { manager.activeBatch?.items[0].status == .ready }
        manager.cancel()
        #expect(!manager.isCollectingBatch)
        #expect(manager.activeBatch?.items.map(\.status) == [.ready, .cancelled, .cancelled])
        pipeline.resolve(ids[1], questions: [unnumbered("B")])   // too late
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(manager.activeBatch?.items[1].status == .cancelled)
        #expect(shown(manager.activeBatch?.activeEntry) == "1 A")
    }
}

@MainActor
@Suite("Previous answer in a single capture")
struct PreviousAnswerTests {
    @Test func previousGoesBackAndWrapsAround() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        pipeline.resolve(id, questions: [makeQuestion("5", labels: ["A", "B"], answers: ["A"]),
                                         makeQuestion("6", labels: ["A", "B"], answers: ["B"]),
                                         makeQuestion("7", labels: ["A", "B"], answers: ["A"])])
        await eventually { manager.phase == .ready }
        manager.previous()
        #expect(manager.activeSession?.activeQuestion?.displayNumber == "7")
        manager.previous()
        #expect(manager.activeSession?.activeQuestion?.displayNumber == "6")
        manager.next()
        #expect(manager.activeSession?.activeQuestion?.displayNumber == "7")
    }
}
