import Foundation
import Testing
@testable import AnswerBarKit

@MainActor
@Suite("Capture session management")
struct SessionManagerTests {
    @Test func navigationCyclesInVisualOrderAndWraps() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        pipeline.resolve(id, questions: [
            makeQuestion("5", labels: ["A", "B", "C", "D", "E"], answers: ["E"]),
            makeQuestion("6", labels: ["A", "B", "C", "D"], answers: ["B", "D"]),
            makeQuestion("7", labels: ["T", "F"], answers: ["T"])
        ])
        await eventually { manager.phase == .ready }
        var seen: [String] = []
        for _ in 0..<4 {
            let q = manager.activeSession!.activeQuestion!
            seen.append("\(q.displayNumber). \(q.displayAnswerLabels.joined(separator: ","))")
            manager.next()
        }
        #expect(seen == ["5. E", "6. B,D", "7. T", "5. E"])
    }

    @Test func newCaptureReplacesPreviousResultsImmediately() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let a = manager.startCapture()
        await eventually { pipeline.isPending(a) }
        pipeline.resolve(a, questions: [makeQuestion("5", labels: ["A", "B"], answers: ["A"]),
                                        makeQuestion("6", labels: ["A", "B"], answers: ["B"])])
        await eventually { manager.phase == .ready }
        manager.next()
        #expect(manager.activeSession?.activeIndex == 1)

        let b = manager.startCapture()
        // Old results are gone the moment the new capture starts.
        #expect(manager.activeSession?.id == b)
        #expect(manager.activeSession?.questions.isEmpty == true)
        #expect(manager.phase.isBusy)
        manager.next() // must do nothing while busy
        #expect(manager.activeSession?.activeIndex == 0)

        await eventually { pipeline.isPending(b) }
        pipeline.resolve(b, questions: [makeQuestion("12", labels: ["A", "B", "C"], answers: ["A", "C"]),
                                        makeQuestion("13", labels: ["A", "B"], answers: ["B"])])
        await eventually { manager.phase == .ready }
        var numbers: [String] = []
        for _ in 0..<3 {
            numbers.append(manager.activeSession!.activeQuestion!.displayNumber)
            manager.next()
        }
        #expect(numbers == ["12", "13", "12"])
    }

    @Test func lateResponseFromSupersededSessionIsIgnored() async {
        let pipeline = ControlledPipeline()
        let history = RecordingHistory()
        let manager = CaptureSessionManager(pipeline: pipeline, history: history)
        let a = manager.startCapture()
        await eventually { pipeline.isPending(a) }
        let b = manager.startCapture()
        await eventually { pipeline.isPending(b) }

        // A answers after B started: must not appear anywhere.
        pipeline.resolve(a, questions: [makeQuestion("5", labels: ["A", "B"], answers: ["A"])])
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(manager.activeSession?.id == b)
        #expect(manager.activeSession?.questions.isEmpty == true)

        pipeline.resolve(b, questions: [makeQuestion("12", labels: ["A", "B"], answers: ["B"])])
        await eventually { manager.phase == .ready }
        #expect(manager.activeSession?.questions.map(\.displayNumber) == ["12"])

        try? await Task.sleep(nanoseconds: 50_000_000)
        let stored = await history.stored
        #expect(stored.map(\.id) == [b])
    }

    @Test func rapidConsecutiveCapturesKeepOnlyTheLast() async {
        let pipeline = ControlledPipeline()
        let history = RecordingHistory()
        let manager = CaptureSessionManager(pipeline: pipeline, history: history)
        var ids: [UUID] = []
        for _ in 0..<5 { ids.append(manager.startCapture()) }
        await eventually { pipeline.isPending(ids.last!) }
        // Superseded captures stop before analysis, so they never use the provider.
        #expect(ids.dropLast().allSatisfy { !pipeline.isPending($0) })
        // Resolve out of order (resolving a capture that never reached analysis does nothing).
        for (i, id) in ids.enumerated().reversed() {
            pipeline.resolve(id, questions: [makeQuestion("\(i + 1)", labels: ["A", "B"], answers: ["A"])])
        }
        await eventually { manager.phase == .ready }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(manager.activeSession?.id == ids.last)
        #expect(manager.activeSession?.questions.map(\.displayNumber) == ["5"])
        let stored = await history.stored
        #expect(stored.map(\.id) == [ids.last!])
    }

    @Test func noQuestionsFoundState() async {
        let pipeline = ControlledPipeline()
        let history = RecordingHistory()
        let manager = CaptureSessionManager(pipeline: pipeline, history: history)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        pipeline.resolve(id, questions: [])
        await eventually { manager.phase == .noQuestionsFound }
        manager.next()
        #expect(manager.phase == .noQuestionsFound)
        let stored = await history.stored
        #expect(stored.isEmpty)
    }

    @Test func permissionFailureMapsToPermissionRequired() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        pipeline.fail(id, with: PipelineError.permissionRequired)
        await eventually { manager.phase == .permissionRequired }
        #expect(manager.phase == .permissionRequired)
    }

    @Test func providerErrorsSurfaceAsErrorState() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        pipeline.fail(id, with: ProviderError.usageLimitReached("Plan limit reached"))
        await eventually { if case .error = manager.phase { true } else { false } }
        guard case .error(let info) = manager.phase else { Issue.record("expected error"); return }
        #expect(info.kind == .usageLimit)
    }

    @Test func cancelMarksCancelled() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        manager.cancel()
        #expect(manager.phase == .cancelled)
        pipeline.resolve(id, questions: [makeQuestion("1", labels: ["A", "B"], answers: ["A"])])
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(manager.phase == .cancelled)
        #expect(manager.activeSession?.questions.isEmpty == true)
    }

    @Test func largeAnswerSetsArePagedNotTruncated() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        manager.answersPerPage = 4
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        let labels = (0..<30).map { LabelMapper.alphabeticLabel(forIndex: $0) }
        let answers = stride(from: 0, to: 30, by: 3).map { labels[$0] } // 10 answers
        pipeline.resolve(id, questions: [makeQuestion("9", labels: labels, answers: answers),
                                         makeQuestion("10", labels: ["A", "B"], answers: ["A"])])
        await eventually { manager.phase == .ready }
        var shown: [String] = []
        for _ in 0..<3 {
            #expect(manager.activeSession?.activeQuestion?.displayNumber == "9")
            shown += manager.visibleAnswerLabels
            manager.next()
        }
        #expect(shown == answers)
        #expect(manager.activeSession?.activeQuestion?.displayNumber == "10")
    }

    @Test func selectJumpsToQuestionAndIgnoresOutOfRange() async {
        let pipeline = ControlledPipeline()
        let manager = CaptureSessionManager(pipeline: pipeline, history: nil)
        let id = manager.startCapture()
        await eventually { pipeline.isPending(id) }
        pipeline.resolve(id, questions: [
            makeQuestion("1", labels: ["A", "B"], answers: ["A"]),
            makeQuestion("2", labels: ["A", "B"], answers: ["B"])
        ])
        await eventually { manager.phase == .ready }
        manager.select(questionAt: 1)
        #expect(manager.activeSession?.activeIndex == 1)
        manager.select(questionAt: 5)
        #expect(manager.activeSession?.activeIndex == 1)
        manager.next()
        #expect(manager.activeSession?.activeIndex == 0)
    }

    @Test func nextWithoutSessionDoesNothing() {
        let manager = CaptureSessionManager(pipeline: ControlledPipeline(), history: nil)
        manager.next()
        #expect(manager.activeSession == nil)
        #expect(manager.phase == .idle)
    }
}
