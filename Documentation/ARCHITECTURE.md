# Architecture

AnswerBar has two layers:

- **AnswerBarKit** (`Packages/AnswerBarKit`): a Swift package with no UI and no Apple-platform dependencies beyond Foundation. It holds the domain model, label mapping, question numbering, prompts, result validation, the AI provider clients, verification, local search and the capture session state machine. It is tested with `swift test`.
- **The app** (`AnswerBar/`): AppKit + SwiftUI. Screen capture, OCR, the menu bar, global shortcuts, Keychain, SwiftData history, the study library, Sign in with ChatGPT and all windows.

## Capture pipeline

```
hotkey ─► CaptureSessionManager.startCapture()
            │  new session, previous one cancelled at once
            ▼
LiveCapturePipeline.capture   (@concurrent, quick: the question only has to stay on screen this long)
  1. AppServices.makePlan()          settings snapshot, provider, model, display
  2. ScreenCaptureService.capture()  SCScreenshotManager, one display, AnswerBar windows excluded
  3. ImagePreprocessor.prepare()     Vision OCR, optional redaction, menu bar mask,
                                     downscale, JPEG, metadata segments stripped
            ▼  LiveCapturedScreen (plan + small prepared JPEG + OCR text)
LiveCapturedScreen.analyze    (@concurrent, the slow part; checks cancellation between steps)
  4. SearchIndex.passages()          study material passages relevant to the OCR text
  5. QuestionAnalysisEngine.analyze  prompt → provider → strict validation → bounded correction retries
     or MultiModelVerificationEngine (several models + adjudicator)
  6. optional search pass            Brave Search with short question text, then re-analysis
            ▼
CaptureSessionManager applies the result only if the session (or batch) is still current
            ▼
MenuBarController renders the active question; HistoryStore stores the session once
```

### Batch mode

```
⌃T ─► toggleBatch()              new CaptureBatch, isCollecting = true
capture shortcut ─► addToBatch() BatchItem n: capture task starts at once
   capture done  ─► .waiting     prepared screenshot kept in memory until a slot is free
   slot free     ─► .analyzing   at most maxConcurrentAnalyses (2), strictly in capture order:
                                 a screenshot still being captured holds back later ones
   result        ─► .ready / .noQuestions / .failed; stored in History as its own entry
⌃T ─► finishBatch()              position = first entry; later results fill in their own place
⌃. / ⌃, (or ⌃⌥→ / ⌃⌥←) ─► moveInBatch() through the entries (one per question, a placeholder per
                                 screenshot without one); stops at both ends
```

A position names a screenshot and a question index, so the shown answer stays put while other results arrive. A new batch, a single capture or Clear discards the batch; its late results are dropped because every update checks the batch ID. `AppCoordinator` registers the batch answer shortcuts (Next and Previous Answer in Batch) only while a finished batch is shown (`HotkeyManager.Action.registrations(for:batchShown:)`), so outside a batch their keys reach other apps.

## Key types

| Type | Where | Role |
| --- | --- | --- |
| `CaptureSession`, `CapturePhase` | Kit/Models | One capture: ID, time, display, provider, phase, questions, active index, page, verification |
| `CaptureSessionManager` | Kit/State | Main-actor state machine. Each capture gets a new session ID; results for an older ID are dropped. Cancels the superseded task. Also runs the batch queue. |
| `CapturePipeline`, `CapturedScreen` | Kit/State | The platform's two steps: a quick capture that returns a prepared screenshot, and its slow `analyze()` |
| `CaptureBatch`, `BatchItem`, `BatchEntry` | Kit/Models | Batch screenshots with their status and results; the flat answer list in capture order with display numbers |
| `QuestionResult`, `AnswerOption` | Kit/Models | Validated, display-ready question with original and display labels |
| `LabelMapper`, `QuestionNumbering` | Kit/Analysis | Deterministic labels (A…Z, AA…; T/F incl. Pravda/Nepravda, Ano/Ne) and numbering (visible numbers kept, never invented) |
| `ResultValidator` | Kit/Analysis | Rejects unknown option IDs, wrong answer counts, invented numbers, unverifiable "web verified" claims |
| `AIProvider` | Kit/Providers | Protocol with capabilities (vision, structured output, web search, reasoning). Implementations: OpenAI Responses (API key and ChatGPT plan), Anthropic Messages, Gemini, OpenRouter |
| `PromptBuilder` | Kit/Prompts | System and user prompts; all screen, OCR, study and web text wrapped in escaped `untrusted` tags |
| `SearchIndex`, `TextChunker` | Kit/Search | BM25 search with Czech-friendly folding and prefix stemming |
| `ScreenCaptureService`, `DisplayResolver` | App/Core/Capture | ScreenCaptureKit capture and display choice |
| `ImagePreprocessor`, `PrivacyRedactor`, `JPEGMetadataStripper` | App/Core/Capture | OCR, redaction, downscaling, metadata-free JPEG |
| `HotkeyManager`, `HotkeyValidator` | App/Core/Hotkeys | Carbon `RegisterEventHotKey`; reserved and system shortcut checks |
| `KeychainService` | App/Core/Security | The only place secrets are stored |
| `ChatGPTAuthService` | App/AI/Authentication | Sign in with ChatGPT (PKCE, loopback redirect, ID token verification, refresh, revoke) |
| `HistoryStore` | App/Core/Persistence | SwiftData store of completed sessions |
| `StudyLibrary` | App/Core/Persistence | Extracted text chunks of the user's study files |
| `MenuBarController`, `AnswerIndicator`, `AnswerBarRenderer` | App/Features/MenuBar | Two status items: the app menu and the non-interactive answer display. `StatusItemPlacement` saves a place for each before macOS places it: the answer at the right end of the app icons, written again on every show because hiding deletes it, and the menu icon just left of it unless the user dragged it elsewhere. macOS 26 otherwise puts a new or re-shown item at the far left, the first place it hides on a full menu bar |

## Concurrency

- The app target uses Swift 6 with main-actor default isolation and approachable concurrency. UI state, settings and stores are main-actor; capture, OCR, image encoding and network calls run in `@concurrent` functions.
- `CaptureSessionManager` owns at most one running task. Starting a capture cancels the previous task and changes the current session ID before any await, so a late response cannot overwrite newer results.
- In batch mode it owns one task per busy screenshot (capture or analysis). Results hop back to the main actor and are applied only if the batch ID matches and the item is still in the state that started the task, so a cancelled or discarded item never changes.
- Sign-in token refreshes are serialized in `ChatGPTAuthService`, so rotating refresh tokens are never used twice.

## Persistence

| Data | Where | Notes |
| --- | --- | --- |
| Settings | `UserDefaults` key `settings.v1` (JSON) | No secrets. Tolerant decoding: unknown keys ignored, invalid values fall back to defaults |
| API keys, ChatGPT tokens | Keychain, service `app.answerbar.mac.secrets` | Not synchronized to iCloud |
| History | `~/Library/Containers/app.answerbar.mac/Data/Library/Application Support/AnswerBar/History.store` | SwiftData; retention purge; can be disabled |
| Study library | `…/Application Support/AnswerBar/StudyLibrary/` | Only extracted text chunks; the original files are never copied |

Screenshots are never written to disk.
