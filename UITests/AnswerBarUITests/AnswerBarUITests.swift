import XCTest

/// Launch smoke test. UI tests drive the app through Accessibility, which macOS asks the user to
/// allow the first time ("Xcode Helper" / the test runner). They are therefore opt-in:
///
///     TEST_RUNNER_ANSWERBAR_RUN_UI_TESTS=1 xcodebuild test -scheme AnswerBar -only-testing:AnswerBarUITests
final class AnswerBarUITests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANSWERBAR_RUN_UI_TESTS"] == "1",
                          "UI tests are opt-in; set TEST_RUNNER_ANSWERBAR_RUN_UI_TESTS=1")
        continueAfterFailure = false
    }

    func testLaunchesAsMenuBarAppWithoutCrashing() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10) || app.state == .runningBackground)
        // Stay alive for a few seconds: no crash during start-up (hotkeys, menu bar, history store).
        Thread.sleep(forTimeInterval: 3)
        XCTAssertNotEqual(app.state, .notRunning)
        // If onboarding is showing (first launch), it must be titled and reachable by VoiceOver.
        let windows = app.windows
        if windows.count > 0 {
            XCTAssertFalse(windows.firstMatch.title.isEmpty)
        }
        app.terminate()
    }
}
