# Testing

## Suites

| Suite | Command | Count |
| --- | --- | --- |
| AnswerBarKit unit tests | `cd Packages/AnswerBarKit && swift test` | 180 |
| App-hosted tests | `xcodebuild test -project AnswerBar.xcodeproj -scheme AnswerBar -destination 'platform=macOS,arch=arm64' -only-testing:AnswerBarTests` | 87 |
| UI launch smoke test (opt-in) | `TEST_RUNNER_ANSWERBAR_RUN_UI_TESTS=1 xcodebuild test … -only-testing:AnswerBarUITests` | 1 |

All tests use Swift Testing except the UI test (XCTest). No test calls a real AI provider or search API; provider clients are tested against recorded request and response shapes with a stub HTTP client.

## What is covered

**AnswerBarKit**
- Label mapping: letters, numbers, unlabeled options (A…Z, AA, AB…), True/False with Pravda/Nepravda and Ano/Ne
- Question numbering: visible numbers kept, session-local numbers only when none are visible, never invented
- Result validation: unknown option IDs, wrong answer counts for single choice and true/false, incomplete questions, unverifiable web claims, bounded correction retries
- Prompt building: untrusted content (screen text, study passages, web results, correction messages) is escaped, capped and cannot close its tag or add attributes
- Log redaction: API keys (OpenAI, Anthropic, OpenRouter, Gemini, Brave), bearer tokens, JWTs, token fields in JSON, forms and headers
- Providers: request bodies and response parsing for OpenAI (API key and ChatGPT plan streaming), Anthropic, Gemini and OpenRouter; error mapping (limits, auth, unsupported capabilities)
- Multi-model verification and adjudication; a primary account problem (plan limit, quota, expired sign-in, not eligible) is thrown instead of being answered by other models
- "Web verified" only for the exact cited page; a same-site match is shown but does not verify
- BM25 search with Czech diacritics and inflection
- Streaming over the real URLSession stack (stub URLProtocol): blank lines between Server-Sent Events kept, CRLF/CR/LF line ends, UTF-8 split across chunks, a ChatGPT-plan response end to end; bounded `Retry-After`
- Session state machine: rapid consecutive captures keep only the last (superseded captures never reach analysis), late responses from superseded sessions are ignored, cancellation, no questions found, history written once; Previous Question goes back and wraps
- Batch mode: answers in capture order once finished, at most two analyses at once and started while still collecting, strictly in capture order even when a later screenshot is ready first, the shown answer stays put while later results arrive, navigation stops at both ends, printed numbers kept and assigned ones marked `#`, failed and empty screenshots keep their place, a failed screenshot is shown for that capture, each analyzed screenshot stored in History once, a new batch or single capture discards the old one (late results ignored), an empty batch shows nothing, cancel keeps finished answers

**App**
- Menu bar display for every phase, paging of large answer sets, accessibility labels, number formatting
- Batch display: screenshot counter while collecting (warning symbol after a failure), the active answer with its place ("2 of 3"), placeholders for pending, failed, cancelled and empty screenshots with the reason spoken
- Renderer: template image, menu bar height, width grows with answers, batch placeholders are circle-sized templates
- Hotkeys: display, recording, reserved and system shortcuts, duplicates; the six defaults are valid and distinct; arrow and punctuation keys show in menus; batch answer shortcuts are registered only while a finished batch is shown, persist and can be recorded
- Settings decoding: defaults, disabled shortcuts, unknown and invalid values; the old Next default moves to ⌃⌥→ once while a chosen shortcut is kept; safe privacy and cost defaults; web search on API-key providers needs its own opt-in
- Automatic model choice: exact model IDs only, newest stable Gemini of the tier
- PKCE (RFC 7636 test vector), form encoding, ID token verification with generated RS256 and ES256 keys (forged, expired, not yet valid, wrong audience, missing or foreign `azp`, missing or wrong nonce, wrong issuer, `alg: none`)
- OAuth loopback listener on 127.0.0.1: a wrong or missing `state` gets 400 and does not end the sign-in; only this attempt's state does
- Keychain round trip in an isolated test service; the ChatGPT session is never handed out as an API key
- Personal data redaction, overlapping matches merged, and question content left alone
- History: stored once, disabled, retention, search, delete, clear, payload contains only session fields
- Study library: import, search, enable/disable, persistence, delete, unsupported files
- Capture target: window numbers outside the 32-bit window ID range are skipped (seen on macOS 26.7), menu bar mask never zero
- Remote diagnostics: an analysis failure logs the provider message, never a refusal's text
- Image preprocessing: downscaling, no metadata segments (byte-level check), OCR reading order, redaction, menu bar mask

## Not covered automatically

- **Live provider calls.** They cost money or use your ChatGPT plan allowance, so they are run by hand with your own key: Settings → AI Providers → Test Connection sends a small generated image and checks that the model reads it.
- **Sign in with ChatGPT end to end.** Needs a real ChatGPT account and consent in the browser.
- **Screen Recording prompt.** Needs a person to approve it in System Settings.
- **UI tests** are opt-in because macOS asks to allow UI automation the first time.

## Manual test plan

1. Launch, finish onboarding, grant Screen Recording.
2. Open the menu → Practice Test. The window shows four questions with known answers.
3. Press ⌃⌥⌘A. Expect `1. (B)`; press ⌃⌥→ for `2. (A)(C)(E)`, `3. (T)`, `4. (2)`, then back to `1. (B)`. ⌃⌥← goes the other way.
4. Press ⌃⌥⌘A twice quickly. Only the second capture's results appear.
5. Scroll the practice window so question 4 is cut off and capture. Question 4 shows `(…)`.
6. Check History: one entry per completed capture.
7. Turn on VoiceOver and focus the answer item; it reads "Question 1: answer B, 1 of 4".
8. Batch: press ⌃T (menu bar `Batch`), scroll the practice window so only question 1 shows and press ⌃⌥⌘A, repeat for questions 2 to 4 (`Batch 4`), then press ⌃T. Expect `1. (B)` at once or an hourglass that turns into it; ⌃⌥→ steps through `2. (A)(C)(E)`, `3. (T)`, `4. (2)` and stops at the last; ⌃⌥← stops at the first. History gains one entry per screenshot.
