# AnswerBar

AnswerBar is a native macOS menu bar app that reads the multiple-choice questions on your screen and shows the suggested answers in the menu bar, for example **5. (E)** or **6. (B)(D)**.

You press a shortcut, AnswerBar captures one display once, asks the AI provider you chose, and shows one answer at a time. Move between questions with Next and Previous Question. For a long test, batch mode lets you capture question after question without waiting for the AI. Nothing is captured until you press the shortcut, and nothing is written to disk except the history you can turn off.

AnswerBar is a study aid. Use it for practice tests, homework and self-checks; do not use it where your school or exam rules forbid outside help. It contains no features for hiding from monitoring or proctoring software.

## Requirements

- macOS 14 Sonoma or later, Apple Silicon
- Screen Recording permission (macOS asks on the first capture)
- One AI provider: Sign in with ChatGPT (your ChatGPT plan), or an API key for OpenAI, Anthropic, Google Gemini or OpenRouter

## Using it

| Action | Default shortcut |
| --- | --- |
| Capture and Analyze | ⌃⌥⌘A |
| Next Question | ⌃⌥→ |
| Previous Question | ⌃⌥← |
| Start or Finish Batch | ⌃T |
| Next Answer in Batch | ⌃. (only while a finished batch is shown) |
| Previous Answer in Batch | ⌃, (only while a finished batch is shown) |

All shortcuts can be changed in Settings → Keyboard Shortcuts. ⌃← and ⌃→ alone switch Spaces in Mission Control; to use them for AnswerBar, turn off "Move left a space" and "Move right a space" in System Settings → Keyboard → Keyboard Shortcuts → Mission Control first. The answer appears at the right end of the app icons, next to the system icons, with the checklist icon just left of it. When the menu bar is full (beside the notch of a MacBook it fills quickly, and screen recording or a Focus adds more icons), macOS hides the leftmost icons, so other apps' icons go before AnswerBar's. You can ⌘-drag the checklist icon elsewhere and it keeps that place; the answer always comes back at the right end. The checklist icon in the menu bar opens the menu with the question list, History, Study Library, the practice test, Settings and Quit.

### Batch mode

1. Press ⌃T. The menu bar shows `Batch`.
2. For each question, press Capture and Analyze, then go on to the next question. The counter grows (`Batch 3`). AnswerBar analyzes the screenshots in the background, two at a time, in the order you took them.
3. Press ⌃T again. The menu bar shows the first answer, for example `1. (C)`, and keeps it there. Move through the answers in capture order with Next and Previous Answer in Batch (⌃. and ⌃,, or the keys you record in Settings → Keyboard Shortcuts → Batch mode); Next and Previous Question work too. Answers still being analyzed show an hourglass and fill in when ready.

The batch answer shortcuts are registered only while a finished batch is shown, so outside a batch those keys keep working in your other apps.

Questions without a printed number are numbered by their place in the batch. When other questions in the batch show printed numbers, assigned numbers get a `#` (for example `#2.`), so they never look printed. A new batch or a normal capture replaces the batch; finished answers are in History.

What the menu bar shows:

| Display | Meaning |
| --- | --- |
| `5. (E)` | Question 5, suggested answer E |
| `6. (B)(D)` | Question 6, two answers (multiple choice) |
| `3. (T)` | True/False question; T = True (Pravda, Ano), F = False |
| `7. (?)` dashed | The model could not decide; no guess is shown |
| `8. (…)` dotted | The question is cut off on screen; scroll and capture again |
| `1/3` | Very long answer sets are split into pages; Next Question shows the rest |
| `Batch 3` | Batch mode is on and three screenshots were taken (a warning sign means one failed) |
| `2.` hourglass | Batch: this screenshot is still being analyzed |
| `2.` warning sign | Batch: capturing or analyzing this screenshot failed (the menu says why) |
| `2.` dashed square | Batch: no supported question on this screenshot |

Supported: single choice, multiple choice and true/false questions with radio buttons or checkboxes, lettered, numbered or unlabeled options, including questions with images and tables. Open-ended questions are counted but not answered.

## Building

```bash
brew install xcodegen
xcodegen generate
open AnswerBar.xcodeproj
```

See [Documentation/DEVELOPMENT.md](Documentation/DEVELOPMENT.md) for signing, tests and deployment to another Mac.

## Credentials and privacy

Add your own provider key in Settings → AI Providers, or use Sign in with ChatGPT where available. AnswerBar stores credentials in the macOS Keychain. Keep credentials, signing files and local deployment settings out of Git.

Screen captures are sent to the AI provider you choose. Read the [privacy documentation](Documentation/PRIVACY.md) before capturing screens that contain personal or confidential information.

## Documentation

- [Architecture](Documentation/ARCHITECTURE.md)
- [Development](Documentation/DEVELOPMENT.md)
- [Testing](Documentation/TESTING.md)
- [AI providers](Documentation/AI_PROVIDERS.md)
- [Sign in with ChatGPT](Documentation/CHATGPT_AUTHENTICATION.md)
- [Security](Documentation/SECURITY.md)
- [Privacy](Documentation/PRIVACY.md)
- [Roadmap](Documentation/ROADMAP.md)
- [Changelog](CHANGELOG.md)
- [Implementation checklist](CHECKLIST.md)
