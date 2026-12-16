# Development

## Requirements

- Xcode 27 or later (Swift 6.4)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- An Apple Development signing certificate (free Apple ID is enough)

## Project generation

The Xcode project is generated from `project.yml` and is not committed:

```bash
xcodegen generate
```

Run it again after adding or removing source files.

## Signing

Screen Recording permission and Keychain access are tied to the app's code signature. Ad-hoc signatures change on every build, which makes macOS ask for permission again. Use a stable certificate:

1. Find your identity: `security find-identity -v -p codesigning`
2. Create `Config/Signing.local.xcconfig` (git-ignored):

```
CODE_SIGN_IDENTITY = <SHA-1 of your Apple Development certificate>
DEVELOPMENT_TEAM = <your team ID>
```

Without this file the build is ad-hoc signed and still runs.

## Build and run

```bash
xcodebuild build -project AnswerBar.xcodeproj -scheme AnswerBar -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData \
  ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO
open build/DerivedData/Build/Products/Release/AnswerBar.app
```

The two overrides matter: the scheme gathers code coverage for tests, and `xcodebuild` then instruments every build of that scheme, Release and the AnswerBarKit package included. `Scripts/deploy.sh` passes them and refuses to deploy a binary that still contains coverage counters (`__profc_`).

AnswerBar is a menu bar app (`LSUIElement`); it has no Dock icon unless one of its windows is open.

## Logs

All logging uses `os.Logger` with subsystem `app.answerbar.mac`. Secrets, screen text and answers are never logged. At launch one line summarizes the state (version, permission, configured providers, shortcut registration). Starting and finishing a batch logs one line with the number of screenshots:

```bash
log show --last 10m --style compact --info --predicate 'subsystem == "app.answerbar.mac"'
```

## Deploying to another Mac

`Scripts/deploy.sh` builds, tests and deploys to another Mac over SSH:

```bash
cp Scripts/deploy.example.env Scripts/deploy.local.env   # then fill in host, user and key path
Scripts/deploy.sh               # test, build, copy, install, launch, show logs
Scripts/deploy.sh --skip-tests  # faster redeploy
Scripts/deploy.sh --logs-only   # only print the target's recent AnswerBar log
```

The target gets the app at `~/Desktop/AnswerBar.app` and the source tree at `~/Desktop/AnswerBar/`. Build caches, `Config/Signing.local.xcconfig`, `Scripts/deploy.local.env`, `.env` files and key or certificate files are excluded. The script uses the SSH key only through `ssh`/`scp`/`rsync` and never reads it.

Because the app is signed with the same certificate on every build, the target Mac keeps its Screen Recording permission across redeploys.

## Code layout

```
AnswerBar/
  App/            app delegate, coordinator, services, window manager
  AI/             Sign in with ChatGPT, provider factory, model catalog, live pipeline
  Core/           capture, hotkeys, persistence, security (Keychain), settings
  Features/       menu bar, settings, onboarding, history, study library, practice test
  Resources/      Info.plist, entitlements, asset catalog
Packages/AnswerBarKit/   domain logic, providers, prompts, validation, search, state machine
Tests/AnswerBarTests/    app-hosted tests (Swift Testing)
UITests/                 opt-in launch smoke test
Scripts/                 deploy.sh, GenerateAppIcon.swift
```
