# Privacy

AnswerBar captures your screen only when you press the Capture shortcut (or choose Capture in its menu). It never captures in the background, on a timer or on its own. In batch mode each press still takes exactly one screenshot; the prepared (downscaled, masked) image waits in memory until it is analyzed and is dropped when the batch is cancelled, cleared or replaced.

## What is sent, and to whom

| Data | Sent to | When |
| --- | --- | --- |
| One JPEG of the selected display (AnswerBar's own windows excluded, menu bar strip greyed out, metadata removed, downscaled) | The AI provider you chose | Each capture |
| Text recognized on the screen (OCR) | The same provider | Each capture, unless Settings → Privacy → Send recognized text is off |
| Short passages from your study library that match the screen text | The same provider | Only when the study library is on and has enabled documents |
| Short question text (no image) | Brave Search | Only when you turned on the search fallback and added a Brave key |
| Additional copies of the request | Up to three more models | Only when multi-model verification is on |

Nothing is sent to the AnswerBar developer. AnswerBar has no analytics, telemetry or crash reporting.

Each provider handles your data under its own terms. With Sign in with ChatGPT, requests are sent with `store: false`.

## Personal-data masking (on by default)

Settings → Privacy → Mask personal data before sending is on by default. It masks e-mail addresses, phone numbers, payment card numbers (Luhn-checked), IBANs and Czech/Slovak birth numbers: they are blacked out in the image and replaced in the recognized text before anything is sent. When on-device text recognition finds a match but cannot locate it precisely, the whole text line is blacked out. It works on the text that OCR recognizes, so it is best effort: handwriting, unusual fonts or data inside pictures may be missed.

The menu bar strip is greyed out in every capture by default (Settings → Privacy → Hide the menu bar in captures), including when the menu bar is set to hide automatically, so earlier answers shown by AnswerBar are never sent back to a model.

## What is stored on this Mac

| Data | Location | Control |
| --- | --- | --- |
| Screenshots | Nowhere: processed in memory and discarded | — |
| History (questions, options, answers, explanations, sources, provider and model) | App container, SwiftData store | Settings → History: turn off, set retention (default 30 days), delete entries, clear all |
| Study library (extracted text of your files) | App container | Remove documents in the Study Library window; your original files are never copied or changed |
| Settings | App preferences | — |
| API keys and ChatGPT sign-in | macOS Keychain, not synced to iCloud | Remove in Settings → AI Providers |

The app runs in the macOS App Sandbox and can read only files you choose in an open panel or drag in.

## Logs

AnswerBar writes operational logs to the macOS unified log (subsystem `app.answerbar.mac`): states, durations, sizes and error types. It never logs API keys, tokens, screen text, questions or answers.

## Permissions

| Permission | Why |
| --- | --- |
| Screen Recording | To capture the display when you press the shortcut |
| Network (outgoing) | To reach the AI provider and, if enabled, Brave Search |
| Network (incoming, loopback only) | To receive the Sign in with ChatGPT redirect on 127.0.0.1 during sign-in |
| Files you select (read-only) | To import study materials |

AnswerBar needs no Accessibility or Input Monitoring permission: global shortcuts use the system hot-key API, which delivers only the registered key combinations.
