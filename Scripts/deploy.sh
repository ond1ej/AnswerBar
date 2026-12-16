#!/bin/zsh
# Builds AnswerBar on this Mac and deploys it to another Mac over SSH.
#
#   Scripts/deploy.sh [--skip-tests] [--no-launch] [--logs-only]
#
# Configuration comes from Scripts/deploy.local.env (git-ignored; see deploy.example.env):
#   DEPLOY_HOST, DEPLOY_USER, DEPLOY_KEY
#
# What it does:
#   1. regenerates the Xcode project, runs the Kit and app tests (unless --skip-tests)
#   2. builds the Release app and verifies its code signature
#   3. copies the source tree (no secrets, no build caches) to ~/Desktop/AnswerBar/ on the target
#   4. replaces ~/Desktop/AnswerBar.app on the target (staged, then swapped)
#   5. launches it in the logged-in user's session and prints AnswerBar's recent log lines
#
# It uses the SSH key directly through the ssh client and never reads or prints the key.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

SKIP_TESTS=0; LAUNCH=1; LOGS_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --skip-tests) SKIP_TESTS=1 ;;
    --no-launch) LAUNCH=0 ;;
    --logs-only) LOGS_ONLY=1 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

ENV_FILE="$ROOT/Scripts/deploy.local.env"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"
: "${DEPLOY_HOST:?Set DEPLOY_HOST in Scripts/deploy.local.env}"
: "${DEPLOY_USER:?Set DEPLOY_USER in Scripts/deploy.local.env}"
: "${DEPLOY_KEY:?Set DEPLOY_KEY in Scripts/deploy.local.env}"
DEPLOY_KEY="${DEPLOY_KEY/#\~/$HOME}"
[[ -f "$DEPLOY_KEY" ]] || { echo "SSH key not found at the configured path." >&2; exit 1; }

SSH_OPTS=(-i "$DEPLOY_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15)
TARGET="$DEPLOY_USER@$DEPLOY_HOST"
remote() { ssh "${SSH_OPTS[@]}" "$TARGET" "$@"; }
step() { print -P "%F{blue}==>%f $1"; }

show_logs() {
  step "Recent AnswerBar log on $DEPLOY_HOST"
  remote "/usr/bin/log show --last 3m --style compact --info --predicate 'subsystem == \"app.answerbar.mac\"' | tail -n 40"
  remote "pgrep -x AnswerBar >/dev/null && echo 'AnswerBar is running (pid '\$(pgrep -x AnswerBar)')' || echo 'AnswerBar is NOT running'"
  remote "ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -i '^AnswerBar' | head -3 || true"
}

if (( LOGS_ONLY )); then show_logs; exit 0; fi

step "Checking SSH access to $DEPLOY_HOST"
remote 'sw_vers -productVersion >/dev/null' || { echo "Cannot reach $TARGET over SSH." >&2; exit 1; }

if command -v xcodegen >/dev/null; then
  step "Generating Xcode project"
  xcodegen generate --quiet
fi

DERIVED="$ROOT/build/DerivedData"
if (( ! SKIP_TESTS )); then
  step "Running AnswerBarKit tests"
  (cd Packages/AnswerBarKit && swift test 2>&1 | tail -n 3)
  step "Running app tests"
  xcodebuild test -project AnswerBar.xcodeproj -scheme AnswerBar -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED" -only-testing:AnswerBarTests -quiet
fi

step "Building Release"
# The scheme gathers coverage for tests, and xcodebuild then instruments every build, Release and the
# AnswerBarKit package included. These overrides apply to all targets; the check below enforces them.
xcodebuild build -project AnswerBar.xcodeproj -scheme AnswerBar -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" -quiet \
  ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO
APP="$DERIVED/Build/Products/Release/AnswerBar.app"
codesign --verify --deep --strict "$APP"
if nm "$APP/Contents/MacOS/AnswerBar" | grep -q -e __profc_ -e __llvm_prf; then
  echo "error: the Release binary contains code-coverage instrumentation" >&2
  exit 1
fi
# An ad-hoc signature changes every build: the target Mac would lose its Screen Recording grant and
# Keychain access on each deploy. Require a real certificate (Config/Signing.local.xcconfig).
SIGNATURE_INFO=$(codesign -dvv "$APP" 2>&1)
if [[ "$SIGNATURE_INFO" != *$'\nAuthority='* ]]; then
  echo "The app is ad-hoc signed. Add Config/Signing.local.xcconfig (see Documentation/DEVELOPMENT.md)." >&2
  exit 1
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
echo "Built AnswerBar $VERSION ($BUILD)"

mkdir -p "$ROOT/dist"
ZIP="$ROOT/dist/AnswerBar-$VERSION-$BUILD.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

step "Copying source to ~/Desktop/AnswerBar/"
rsync -a --delete \
  --exclude 'build/' --exclude 'DerivedData/' --exclude '.build/' --exclude '.swiftpm/' --exclude 'dist/' \
  --exclude '*.xcresult' --exclude '*.xcarchive' --exclude 'xcuserdata/' --exclude '.DS_Store' \
  --exclude 'Config/Signing.local.xcconfig' --exclude 'Scripts/deploy.local.env' \
  --exclude '.env' --exclude '.env.*' --exclude '*.p12' --exclude '*.pem' --exclude '*.key' \
  --exclude '*.mobileprovision' \
  -e "ssh ${SSH_OPTS[*]}" "$ROOT/" "$TARGET:Desktop/AnswerBar/"

step "Installing ~/Desktop/AnswerBar.app"
remote 'mkdir -p ~/.answerbar-deploy && rm -rf ~/.answerbar-deploy/staging && mkdir ~/.answerbar-deploy/staging'
scp -q "${SSH_OPTS[@]}" "$ZIP" "$TARGET:.answerbar-deploy/AnswerBar.zip"
remote 'set -e
  ditto -x -k ~/.answerbar-deploy/AnswerBar.zip ~/.answerbar-deploy/staging
  codesign --verify --deep --strict ~/.answerbar-deploy/staging/AnswerBar.app
  if pgrep -x AnswerBar >/dev/null; then pkill -x AnswerBar; for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x AnswerBar >/dev/null || break; sleep 0.5; done; fi
  rm -rf ~/Desktop/AnswerBar.app
  mv ~/.answerbar-deploy/staging/AnswerBar.app ~/Desktop/AnswerBar.app
  rm -rf ~/.answerbar-deploy'
remote "/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ~/Desktop/AnswerBar.app/Contents/Info.plist"

if (( LAUNCH )); then
  step "Launching in the logged-in session"
  remote 'open ~/Desktop/AnswerBar.app'
  sleep 4
  show_logs
fi
step "Done"
