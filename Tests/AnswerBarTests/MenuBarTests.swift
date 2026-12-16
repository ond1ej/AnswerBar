import AnswerBarKit
import AppKit
import Testing
@testable import AnswerBar

@Suite("Menu bar display")
struct MenuBarDisplayTests {
    @Test func hiddenWithoutSessionOrWhenIdle() {
        #expect(MenuBarDisplay.make(session: nil, answersPerPage: 8) == .hidden)
        #expect(MenuBarDisplay.make(session: CaptureSession(phase: .idle), answersPerPage: 8) == .hidden)
        #expect(MenuBarDisplay.make(session: CaptureSession(phase: .cancelled), answersPerPage: 8) == .hidden)
    }

    @Test func busyAndProblemStatesShowStatus() {
        guard case .status(_, let capturing, _) = MenuBarDisplay.make(session: CaptureSession(phase: .capturing),
                                                                       answersPerPage: 8) else {
            Issue.record("Expected a status display"); return
        }
        #expect(capturing == "Capturing")
        guard case .status(_, let permission, let spoken) = MenuBarDisplay.make(
            session: CaptureSession(phase: .permissionRequired), answersPerPage: 8) else {
            Issue.record("Expected a status display"); return
        }
        #expect(permission == "Permission needed")
        #expect(spoken.contains("Screen Recording"))
        let error = CaptureSession(phase: .error(AppErrorInfo(kind: .usageLimit, message: "Plan limit reached")))
        guard case .status(_, let limit, _) = MenuBarDisplay.make(session: error, answersPerPage: 8) else {
            Issue.record("Expected a status display"); return
        }
        #expect(limit == "Limit reached")
    }

    @Test func singleAnswer() {
        let session = Fixtures.readySession([Fixtures.question(number: "5", answers: ["E"])])
        let display = MenuBarDisplay.make(session: session, answersPerPage: 8)
        guard case .answer(let number, let marks, let page, let pageCount, let spoken) = display else {
            Issue.record("Expected an answer display"); return
        }
        #expect(number == "5.")
        #expect(marks == [.label("E")])
        #expect(page == 0 && pageCount == 1)
        #expect(spoken == "Question 5: answer E")
    }

    @Test func multipleAnswersKeepOriginalOrder() {
        let session = Fixtures.readySession([
            Fixtures.question(number: "5", answers: ["E"]),
            Fixtures.question(number: "6", type: .multipleChoice, answers: ["D", "B"])
        ], activeIndex: 1)
        guard case .answer(let number, let marks, _, _, let spoken) = MenuBarDisplay.make(session: session,
                                                                                           answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(number == "6.")
        #expect(marks == [.label("B"), .label("D")])
        #expect(spoken == "Question 6: answers B, D, 2 of 2")
    }

    @Test func trueFalseIsSpokenInWords() {
        let question = Fixtures.question(number: "3", type: .trueFalse, labels: ["T", "F"], answers: ["T"])
        guard case .answer(_, let marks, _, _, let spoken) = MenuBarDisplay.make(
            session: Fixtures.readySession([question]), answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(marks == [.label("T")])
        #expect(spoken == "Question 3: answer True")
    }

    @Test func unresolvedAndIncompleteAreNeverGuessed() {
        let unresolved = Fixtures.question(number: "7", answers: [])
        guard case .answer(_, let marks, _, _, let spoken) = MenuBarDisplay.make(
            session: Fixtures.readySession([unresolved]), answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(marks == [.unresolved])
        #expect(spoken.contains("unresolved"))

        let incomplete = Fixtures.question(number: "8", answers: ["A"], completion: .incomplete)
        guard case .answer(_, let cut, _, _, let cutSpoken) = MenuBarDisplay.make(
            session: Fixtures.readySession([incomplete]), answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(cut == [.incomplete])
        #expect(cutSpoken.contains("incomplete"))
    }

    @Test func largeAnswerSetsArePagedNeverDropped() {
        let labels = (0..<20).map { String(UnicodeScalar(UInt8(65 + $0))) } // A…T
        let question = Fixtures.question(number: "12", type: .multipleChoice, labels: labels, answers: labels)
        var shown: [AnswerMark] = []
        for page in 0..<3 {
            guard case .answer(_, let marks, let current, let pageCount, let spoken) = MenuBarDisplay.make(
                session: Fixtures.readySession([question], activePage: page), answersPerPage: 8) else {
                Issue.record("Expected an answer display"); return
            }
            #expect(current == page)
            #expect(pageCount == 3)
            #expect(spoken.contains("page \(page + 1) of 3"))
            shown += marks
        }
        #expect(shown == labels.map(AnswerMark.label))

        guard case .answer(_, let last, let clamped, _, _) = MenuBarDisplay.make(
            session: Fixtures.readySession([question], activePage: 99), answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(clamped == 2)
        #expect(last.count == 4)
    }

    @Test(arguments: [("5", "5."), ("3a)", "3a)"), ("Q4.", "Q4."), ("12:", "12:"), (" 9 ", "9."), ("", "")])
    func formattedNumberKeepsPrintedMarkers(raw: String, expected: String) {
        #expect(MenuBarDisplay.formattedNumber(raw) == expected)
    }

    @Test func longNumbersAreShortened() {
        let formatted = MenuBarDisplay.formattedNumber("Question 123456")
        #expect(formatted.count == 10)
        #expect(formatted.hasSuffix("…"))
    }
}

@Suite("Menu bar batch display")
struct MenuBarBatchDisplayTests {
    private func item(_ number: Int, _ status: BatchItem.Status, _ questions: [QuestionResult] = []) -> BatchItem {
        BatchItem(number: number, capturedAt: Date(), status: status, questions: questions)
    }

    private func finished(_ items: [BatchItem], at index: Int) -> CaptureBatch {
        var batch = CaptureBatch(startedAt: Date(), isCollecting: false, items: items)
        batch.position = CaptureBatch.Position(entry: batch.entries[index])
        return batch
    }

    @Test func collectingShowsHowManyScreenshotsWereTaken() {
        let empty = CaptureBatch(startedAt: Date())
        guard case .status(let idleSymbol, let idleText, let idleSpoken) = MenuBarDisplay.make(batch: empty, answersPerPage: 8) else {
            Issue.record("Expected a status display"); return
        }
        #expect(idleText == "Batch")
        #expect(idleSpoken.contains("Batch mode is on"))

        let batch = CaptureBatch(startedAt: Date(), items: [
            item(1, .ready, [Fixtures.question(number: "1", answers: ["C"])]), item(2, .analyzing), item(3, .capturing)
        ])
        guard case .status(let symbol, let text, let spoken) = MenuBarDisplay.make(batch: batch, answersPerPage: 8) else {
            Issue.record("Expected a status display"); return
        }
        #expect(symbol == idleSymbol)
        #expect(text == "Batch 3")
        #expect(spoken.contains("3 screenshots") && spoken.contains("1 analyzed"))
    }

    @Test func aFailedScreenshotWhileCollectingShowsAWarning() {
        let batch = CaptureBatch(startedAt: Date(), items: [
            item(1, .failed(AppErrorInfo(kind: .permissionRequired, message: "Screen Recording is off")))
        ])
        guard case .status(let symbol, let text, _) = MenuBarDisplay.make(batch: batch, answersPerPage: 8) else {
            Issue.record("Expected a status display"); return
        }
        #expect(symbol == "exclamationmark.triangle")
        #expect(text == "Batch 1")
    }

    @Test func finishedBatchShowsTheActiveAnswerAndItsPlace() {
        let batch = finished([
            item(1, .ready, [Fixtures.question(number: "1", answers: ["C"])]),
            item(2, .ready, [Fixtures.question(number: "2", answers: ["B"])]),
            item(3, .analyzing)
        ], at: 1)
        guard case .answer(let number, let marks, _, _, let spoken) = MenuBarDisplay.make(batch: batch, answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(number == "2.")
        #expect(marks == [.label("B")])
        #expect(spoken == "Question 2: answer B, 2 of 3")
    }

    @Test(arguments: [
        (BatchItem.Status.capturing, AnswerMark.pending, "being analyzed"),
        (.waiting, .pending, "being analyzed"),
        (.analyzing, .pending, "being analyzed"),
        (.noQuestions, .noQuestion, "no question found"),
        (.failed(AppErrorInfo(kind: .timeout, message: "The request timed out")), .failed, "The request timed out"),
        (.cancelled, .failed, "cancelled")
    ])
    func placesWithoutAnAnswerSayWhy(status: BatchItem.Status, mark: AnswerMark, reason: String) {
        let batch = finished([item(1, status), item(2, .ready, [Fixtures.question(number: "2", answers: ["A"])])], at: 0)
        guard case .answer(let number, let marks, _, _, let spoken) = MenuBarDisplay.make(batch: batch, answersPerPage: 8) else {
            Issue.record("Expected an answer display"); return
        }
        #expect(number == "#1.", "the neighbour shows a printed number, so the assigned one is marked")
        #expect(marks == [mark])
        #expect(spoken.contains(reason))
        #expect(spoken.hasSuffix("1 of 2"))
    }
}

@Suite("Menu bar renderer")
struct AnswerBarRendererTests {
    @Test(arguments: [AnswerMark.pending, .failed, .noQuestion])
    func statusMarksAreCircleSizedTemplates(mark: AnswerMark) throws {
        #expect(AnswerBarRenderer.markWidth(mark) == AnswerBarRenderer.circleDiameter)
        let image = try #require(AnswerBarRenderer.image(for: .answer(number: "2.", marks: [mark], page: 0,
                                                                      pageCount: 1, accessibility: "")))
        #expect(image.isTemplate)
        #expect(image.size.width > AnswerBarRenderer.circleDiameter)
    }

    @Test func answerImageIsTemplateAndMenuBarHeight() throws {
        let image = try #require(AnswerBarRenderer.image(for: .answer(number: "5.", marks: [.label("E")], page: 0,
                                                                      pageCount: 1, accessibility: "")))
        #expect(image.isTemplate)
        #expect(image.size.height == AnswerBarRenderer.height)
    }

    @Test func widthGrowsWithMarks() throws {
        let one = try #require(AnswerBarRenderer.image(for: .answer(number: "6.", marks: [.label("B")], page: 0,
                                                                    pageCount: 1, accessibility: "")))
        let two = try #require(AnswerBarRenderer.image(for: .answer(number: "6.", marks: [.label("B"), .label("D")],
                                                                    page: 0, pageCount: 1, accessibility: "")))
        #expect(two.size.width > one.size.width)
    }

    @Test func longLabelsBecomeCapsules() {
        #expect(AnswerBarRenderer.markWidth(.label("E")) == AnswerBarRenderer.circleDiameter)
        #expect(AnswerBarRenderer.markWidth(.label("AB")) > AnswerBarRenderer.circleDiameter)
    }

    @Test func hiddenHasNoImage() {
        #expect(AnswerBarRenderer.image(for: .hidden) == nil)
    }

    @Test func imageRendersAtRetinaScale() throws {
        let image = try #require(AnswerBarRenderer.image(for: .answer(number: "5.", marks: [.label("E")], page: 0,
                                                                      pageCount: 1, accessibility: "")))
        var rect = NSRect(origin: .zero, size: image.size)
        let context = NSGraphicsContext(bitmapImageRep: NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(image.size.width * 2), pixelsHigh: Int(image.size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!)
        let cgImage = try #require(image.cgImage(forProposedRect: &rect, context: context, hints: [:]))
        #expect(cgImage.width >= Int(image.size.width))
    }
}
