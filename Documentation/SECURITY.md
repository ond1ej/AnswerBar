# Security

This document describes what AnswerBar protects, how, what the two security reviews found, and which risks are accepted. Privacy (what data leaves the Mac) is covered in [PRIVACY.md](PRIVACY.md); the sign-in flow in [CHATGPT_AUTHENTICATION.md](CHATGPT_AUTHENTICATION.md).

## What is protected

| Asset | Why it matters |
| --- | --- |
| API keys (OpenAI, Anthropic, Gemini, OpenRouter, Brave Search) | They spend the user's money |
| ChatGPT sign-in (access, refresh and ID tokens) | It uses the user's ChatGPT plan and identifies the account |
| Screen contents | A capture can show anything that is on the display |
| History and study library | Questions, answers and the user's own study files |
| The user's choice of provider and billing | AnswerBar must never spend money or plan allowance the user did not choose |

## Threat model

| Threat | Main controls |
| --- | --- |
| A secret leaks through files, settings, logs, History or Git | Keychain only; settings and History contain no secrets (tested); log redaction; local configuration files are git-ignored; the deploy script excludes key and signing files |
| Another local process interferes with Sign in with ChatGPT | PKCE S256, `state` checked by the listener and again by the app, mandatory `nonce`, listener bound to 127.0.0.1 only |
| A forged or replayed ID token | Signature checked against the issuer's JWKS (RS256, ES256 only, `alg: none` rejected); `iss`, `aud`, `azp`, `exp`, `nbf` and `nonce` checked |
| Text on the screen, in study files or in web results steers the model ("prompt injection") | Untrusted text is delimited, escaped (tags and quotes) and capped; the system prompt says it is data, not instructions; results are validated against the options that exist |
| The model invents sources or certainty | "Web verified" only for the exact page the search returned; unknown option labels, wrong answer counts and incomplete questions are rejected or shown as unresolved |
| Silent spending | No automatic switch to a paid API when a ChatGPT plan limit is reached; multi-model verification cannot answer for a primary whose account failed; web search on API-key providers needs its own opt-in |
| Personal data in a capture | Personal-data masking on by default, menu bar strip masked, JPEG metadata removed at byte level (fails closed) |
| A captured image or answer is kept longer than intended | Images stay in memory; History has retention and can be turned off or cleared |

Out of scope by design: hiding the app from monitoring, screen-sharing or proctoring software, and bypassing protected content. AnswerBar has no such features and will not get them.

## Controls

**Secrets.** All secrets are generic-password items in the macOS Keychain, service `app.answerbar.mac.secrets`, marked not synchronizable. API keys are read from the Keychain for each request and not kept in memory afterwards; the ChatGPT session is kept in memory while the app runs, so refreshes do not hit the Keychain each time. The ChatGPT session item can only be read by the sign-in service; asking the Keychain wrapper for it as a provider key yields a credential that always fails. Settings (`UserDefaults`), History (SwiftData) and exported data never contain secrets; a test checks the encoded settings and History payloads.

**Sign in with ChatGPT.** Authorization code flow with PKCE (S256, 48 random bytes), `state` and `nonce` from `SecRandomCopyBytes`, compared in constant time. The redirect listener binds to `127.0.0.1` (never `localhost` or an external interface), answers `400` to any request with a missing or wrong `state` and keeps waiting, and stops after the matching redirect or five minutes. The ID token is verified against the issuer's JWKS. Refreshes are serialized (concurrent callers share one refresh); a rotated refresh token is kept in memory before it is written, so a failed Keychain write cannot lose it. A failed sign-in attempt while already signed in keeps the existing session and shows the error. Sign-out asks the issuer to revoke the refresh token when it offers a revocation endpoint (best effort), then deletes the Keychain item and the in-memory copy. Requests on the ChatGPT plan use `store: false`.

**Providers.** Only documented public HTTPS APIs, with the default App Transport Security. Provider errors are mapped to typed errors whose messages never contain credentials. A ChatGPT plan limit (`usageLimitReached`) is never retried and never replaced by API-key billing.

**Untrusted content in prompts.** Screen text, study passages, web results and correction messages are wrapped in tags marked `trust="untrusted"`. `<`, `>` and `"` inside them are replaced by look-alike characters, so they cannot close a tag or add an attribute. Screen text is capped at 12,000 characters, web snippets at 600, correction lines at 300 characters and 20 lines.

**Capture and images.** Capture runs only on the user's shortcut or menu command, one frame, in memory. AnswerBar's own windows are excluded (except the practice test). The menu bar strip is greyed out and its recognized text dropped, with the system menu bar thickness as the minimum height (auto-hidden menu bars, notched displays). The JPEG is re-encoded and then stripped at byte level of APP1 (Exif, XMP), APP3–APP15 (including IPTC) and comment segments; if the stripper cannot parse the file, the image is not sent.

**Logging.** Operational logs go to the unified log under `app.answerbar.mac`. Values are states, counts, sizes and error types. Error text passes through a redactor that removes OpenAI, Anthropic, OpenRouter, Gemini and Brave keys, bearer tokens, JWTs and token fields in JSON, form and header form.

**App hardening.** App Sandbox with four entitlements: outgoing network, incoming network (used only for the loopback listener), and read-only access to files the user picks. Hardened Runtime is on. The app is signed with a stable Apple Development certificate so the Screen Recording grant and Keychain access survive updates; the deploy script refuses ad-hoc signed builds.

**Deployment.** `Scripts/deploy.sh` uses the SSH key through the `ssh` client (`IdentitiesOnly`, `BatchMode`) and never reads or prints it. The source copy excludes build caches, `Config/Signing.local.xcconfig`, `Scripts/deploy.local.env`, `.env*`, `*.p12`, `*.pem`, `*.key` and provisioning profiles. The app is verified with `codesign --verify --deep --strict` on both Macs before it replaces the installed copy.

## Review results

Two reviews were run on 2026-12-07 against the whole repository.

**Insecure-defaults audit** (Trail of Bits `insecure-defaults`, 476 files, 6 categories). 15 candidates, all refuted on verification: no fallback secrets, default credentials, fail-open switches, weak crypto or debug leakage. Two optional hardening steps it suggested were done: the ID token `nonce` became mandatory, and the deploy script rejects ad-hoc signatures.

**Sharp-edges review** (Trail of Bits `sharp-edges`): 0 critical, 0 high, 4 medium, 10 low, 4 informational.

| ID | Finding | Resolution |
| --- | --- | --- |
| M1 | Redaction skipped a match when Vision could not place it | Fixed: the whole text line is masked instead |
| M2 | Multi-model verification answered with another model when the primary's account had failed | Fixed: account problems are thrown and the other requests cancelled; tested |
| M3 | Web search on by default also for API-key providers, which bill each search | Fixed: separate opt-in, off by default; tested |
| M4 | Personal-data masking off by default | Fixed: on by default; tested |
| L1 | Loopback listener accepted the first request, so a local process could end the sign-in | Fixed: wrong `state` gets 400 and the listener keeps waiting; tested |
| L2 | Keychain items have no `kSecAttrAccessible` class | Accepted, see below |
| L3 | A rotated refresh token could be lost if the Keychain write failed | Fixed |
| L4 | Correction messages were placed in the prompt unescaped | Fixed: escaped and capped; quotes also escaped everywhere; tested |
| L5 | Menu bar mask could be 0 with an auto-hidden menu bar, and was taken from the wrong display after a fallback | Fixed |
| L6 | The Keychain wrapper could hand out the ChatGPT session as an API key | Fixed; tested |
| L7 | ID token: optional nonce, no `azp` or `nbf` check, refreshed ID token stored unverified | Fixed; tested |
| L8 | `ProviderError` messages were lost in `localizedDescription`; a failed re-sign-in hid Sign Out | Fixed; tested |
| L9 | Automatic model choice used partial matches and fell back to the first listed model | Fixed: exact IDs only, newest stable Gemini of the tier; tested |
| L10 | History deletion and purge failures were silent; retention `0` was a bare magic number | Fixed: errors shown and rolled back; named constant |
| I1 | Log redactor missed Brave keys and JSON token fields | Fixed; tested |
| I2 | Overlapping redaction matches left part of a phone number | Fixed: matches merged; tested |
| I3 | "Web verified" accepted a same-site match | Fixed: exact page only; tested |
| I4 | Study import treated an unknown file size as 0 | Fixed: the file is refused |

## Accepted risks

**L2: Keychain accessibility class.** The items live in the login keychain (the file-based keychain macOS uses by default). On that keychain `kSecAttrAccessible` is not applied; access is governed by the item's access control list, which trusts AnswerBar's code signature, so another app reading an item triggers a macOS password prompt. Moving to the data-protection keychain, where `WhenUnlockedThisDeviceOnly` applies, needs a keychain access group entitlement and a matching provisioning profile. That is planned together with Developer ID signing ([ROADMAP.md](ROADMAP.md)).

**Local denial of service during sign-in.** A process running as the same user can occupy port 1455 (AnswerBar then uses a random free port) or keep sending wrong requests to the listener. It cannot complete or hijack the sign-in, because it does not know the `state`, the PKCE verifier or the `nonce`. At worst the user has to try again.

**Prompt injection is mitigated, not solved.** Escaping and validation stop screen text from breaking the prompt structure or inventing options, but a model can still be persuaded by convincing text on the screen to pick a wrong answer. Answers are suggestions: verification status and sources are shown with each one.

**Personal-data masking is best effort.** It depends on on-device text recognition and on the patterns it knows (see [PRIVACY.md](PRIVACY.md)).

## Reporting a problem

AnswerBar is a private project. Report security problems directly to the owner, not in a public issue.
