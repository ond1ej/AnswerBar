# Roadmap

## Before a wider release

- Run Sign in with ChatGPT end to end with a real Plus/Pro account and record the result.
- Run each provider's live connection test with real keys; verify Gemini from a network that reaches Google's API.
- Developer ID signing and notarization, so the app can be shared outside this setup without Gatekeeper warnings.
- Move secrets to the data-protection keychain (`WhenUnlockedThisDeviceOnly`) with a keychain access group, which needs the provisioning profile that comes with Developer ID signing (see SECURITY.md, accepted risk L2).
- Localize the interface into Czech (the code already uses localizable strings).

## Later

- Region capture (a rectangle instead of the whole display) for very large screens.
- Per-question re-analysis with a different model from the menu.
- Export a session as Markdown.
- Import the study library from a folder and keep it in sync.
- Optional on-device model for OCR-only checks when offline.

## Out of scope

- Open-ended or essay questions.
- Automatic answering, clicking or typing into the page.
- Background or scheduled capture.
- Any feature for hiding the app from monitoring, screen sharing or proctoring software.
