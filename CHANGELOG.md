# Changelog

All notable changes to AnswerBar are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow [Semantic Versioning](https://semver.org/).

## [1.2.1] – 2026-12-07

### Fixed
- On a full menu bar (common beside the notch of a MacBook Air), pressing Capture and Analyze seemed to do nothing: the capture and the analysis ran, but the answer never appeared. On macOS 26 a menu bar item that is hidden and shown again comes back as a new item at the far left, and macOS drops the leftmost items first when the space beside the notch runs out. The answer now appears at the right end of the app icons, next to the system icons, every time, and the AnswerBar menu icon sits just left of it, so on a full menu bar macOS hides other apps' icons first. A menu icon you ⌘-drag elsewhere keeps its new place.

## [1.2.0] – 2026-12-07

### Added
- Next Answer in Batch and Previous Answer in Batch: their own shortcuts for moving through a finished batch, recordable in Settings → Keyboard Shortcuts → Batch mode (defaults ⌃. and ⌃, — the `>` and `<` keys). They are registered only while a finished batch is shown in the menu bar, so the rest of the time those keys reach your other apps, such as the browser. Next and Previous Question still work in a batch too.
- The batch menu names the keys that move through the answers.

## [1.1.0] – 2026-12-07

### Added
- Batch mode. Press ⌃T, take one screenshot per question with Capture and Analyze, press ⌃T again. Screenshots are analyzed in the background, two at a time and in capture order, while you keep capturing. When you finish, the menu bar shows the first answer (`1. (C)`); later answers fill in their own place as they arrive, without moving what you are looking at. While collecting, the menu bar shows how many screenshots you took (`Batch 3`).
- Previous Question (default ⌃⌥←) next to Next Question; both move through a batch in capture order and stop at its ends. In a single capture both wrap around.
- Batch placeholders in the menu bar for answers that are still on their way (hourglass), failed (warning) or have no question (dashed square); VoiceOver says which.
- The control menu lists every batch answer and lets you jump to one; Show Details shows each screenshot with its answers or problem.
- Arrow keys show next to their menu items.

### Changed
- Next Question defaults to ⌃⌥→ (was ⌃⌥⌘N), pairing with Previous Question. Settings that still hold the old default move to the new pair once; a shortcut you picked yourself is kept. ⌃← and ⌃→ alone belong to Mission Control; Settings explains how to free them.
- The capture pipeline is split into a quick capture step and a separate analysis step, so a batch never holds full-resolution screenshots and the question only has to stay on screen for the capture.

## [1.0.0] – 2026-12-07

First release.

### Added
- Menu bar answers such as `5. (E)` and `6. (B)(D)` with outlined circles, unresolved and incomplete markers, paging for large answer sets and VoiceOver labels.
- One-shot ScreenCaptureKit capture of the display with the frontmost app (or the pointer's display, or the main display), with AnswerBar's own windows excluded.
- Vision OCR in Czech and English, optional personal-data redaction, menu bar masking, metadata-free JPEG.
- Analysis of single-choice, multiple-choice and true/false questions with deterministic labels and numbering; unresolved and incomplete questions are never guessed.
- Providers: Sign in with ChatGPT (your ChatGPT plan), OpenAI API key, Anthropic, Google Gemini, OpenRouter. Model lists, connection test, performance modes.
- Web verification through provider search, optional Brave Search fallback, and "web verified" only for URLs that were actually retrieved.
- Optional multi-model verification with an adjudicator.
- Study Library for PDF, text, Markdown, Word, RTF and images, searched on this Mac.
- History with search, filters, details, retention and clearing.
- Two global shortcuts (Capture and Analyze, Next Question) with a recorder and conflict checks.
- Eight-step onboarding with a built-in practice test.
- Deployment script for building on one Mac and installing on another over SSH.

### Security
- Secrets only in the Keychain; Sign in with ChatGPT with PKCE, state (checked by the loopback listener), mandatory nonce, JWKS-verified ID token (`iss`, `aud`, `azp`, `exp`, `nbf`, `nonce`) and serialized refresh-token rotation.
- Untrusted screen, OCR, study, web and correction text is delimited, escaped (including quotes) and capped in prompts.
- JPEG metadata segments (Exif, XMP, IPTC, comments) removed at byte level; the image is not sent if this fails.
- Personal-data masking on by default; the menu bar strip is always masked.
- No silent spending: a ChatGPT plan limit never falls back to paid API use, other models never answer for a primary whose account failed, and web search on API-key providers needs its own opt-in.
- Results of the insecure-defaults audit and the sharp-edges review in `Documentation/SECURITY.md`.

### Fixed
- Crash when capturing on macOS 26.7, where menu bar windows report numbers above the 32-bit window ID range.
- Sign in with ChatGPT: every answer failed with "The stream ended before the response completed", because blank lines between streamed events were dropped.
- A `Retry-After` value of `inf` or `nan` no longer crashes the error message.
