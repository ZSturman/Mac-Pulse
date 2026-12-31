#!/bin/bash
# Installs the public release the way a new user would and checks it. For clean test machines (CI) only:
# it installs into /Applications and refuses to run where Mac Pulse already exists.
#
#   scripts/verify-install.sh download    # latest GitHub release, marked as downloaded, opened through Gatekeeper
#   scripts/verify-install.sh homebrew    # the documented Homebrew commands
#   scripts/verify-install.sh built       # no install: opens the app scripts/build.sh just built
set -euo pipefail
MODE="${1:?download, homebrew or built}"
APP="/Applications/Mac Pulse.app"
[[ "$MODE" == built ]] && APP="$PWD/build/DerivedData-mac/Build/Products/Debug/Mac Pulse.app"
OUT="$PWD/install-check"
REPO="ZSturman/Mac-Pulse"
mkdir -p "$OUT"
[[ -n "${CI:-}" ]] || { echo "For clean test machines only (set CI=1 to override)." >&2; exit 1; }
[[ "$MODE" == built || ! -e "$APP" ]] || { echo "Mac Pulse is already installed here." >&2; exit 1; }
# Nothing was installed before, so on a failure this removes only what the check itself installed.
[[ "$MODE" == built ]] || trap 'pkill -f "Mac Pulse.app/Contents/MacOS/Mac Pulse" || true; rm -rf "$APP"' EXIT
sw_vers; uname -m

signature() {
  codesign --verify --deep --strict "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose "$APP"
}
# macOS opens a quarantined app from a temporary read-only path, so match any location.
running() { pgrep -f "Mac Pulse.app/Contents/MacOS/Mac Pulse"; }
not_running() {
  echo "Mac Pulse is not running" >&2
  screencapture -x "$OUT/$MODE-not-running.png"
  sleep 15
  cp ~/Library/Logs/DiagnosticReports/Mac*Pulse* "$OUT/" 2>/dev/null || echo "No crash report"
  log show --last 3m --style compact --predicate 'eventMessage CONTAINS "MacPulse" OR process == "Mac Pulse"' > "$OUT/$MODE-log.txt" 2>/dev/null || true
  # Started directly, a failure says why.
  "$APP/Contents/MacOS/Mac Pulse" > "$OUT/$MODE-direct.txt" 2>&1 & local direct=$!
  sleep 15
  if kill -0 "$direct" 2>/dev/null; then echo "Started directly, it runs"; kill "$direct"; else
    local status=0; wait "$direct" || status=$?; echo "Started directly, it exited with $status"; fi
  tail -20 "$OUT/$MODE-direct.txt"
}
first_open() {
  open "$APP" &
  # The app's process already exists, suspended, while macOS asks; so look for the prompt itself.
  local prompt=""
  for _ in $(seq 1 30); do
    prompt="$(osascript -e 'tell application "System Events" to tell process "CoreServicesUIAgent" to get value of static texts of window 1' 2>/dev/null || true)"
    [[ "$prompt" == *"Mac Pulse"*"none was detected"* ]] && break
    sleep 3
  done
  screencapture -x "$OUT/$MODE-first-open-prompt.png"
  echo "First-open prompt: ${prompt:-none}"
  [[ "$prompt" == *"none was detected"* ]] || { echo "Expected macOS to ask before the first launch" >&2; exit 1; }
  osascript -e 'tell application "System Events" to tell process "CoreServicesUIAgent" to click button "Open" of window 1'
}
check_running() {
  for _ in $(seq 1 30); do running >/dev/null && break; sleep 1; done
  sleep 20
  local pid; pid="$(running)" || { not_running; exit 1; }
  screencapture -x "$OUT/$MODE-running.png"
  local before after
  before="$(ps -o time= -p "$pid")"; sleep 30; after="$(ps -o time= -p "$pid")"
  echo "CPU time over 30 seconds: $before -> $after"; ps -o %cpu,rss,etime -p "$pid"
  sample "$pid" 3 -file "$OUT/$MODE-sample.txt" >/dev/null 2>&1 || true
  osascript -e 'tell application "System Events" to get name of windows of process "Mac Pulse"'
  pluginkit -m -v -i com.local.MacPulse.Widget | grep MacPulse || [[ "$MODE" == built ]]
  osascript -e 'tell application "Mac Pulse" to quit'
  for _ in $(seq 1 10); do running >/dev/null || return 0; sleep 1; done
  echo "Mac Pulse did not quit" >&2; exit 1
}

if [[ "$MODE" == built ]]; then
  open "$APP"
  check_running
elif [[ "$MODE" == download ]]; then
  # Public links only, without signing in.
  URL="$(curl -fsSL "https://raw.githubusercontent.com/$REPO/main/README.md" | grep -oE "https://github.com/$REPO/releases/download/[^)]*\.zip" | head -1)"
  LATEST="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")"
  echo "README link: $URL"; echo "Latest release: $LATEST"
  [[ "$URL" == *"/${LATEST##*/}/"* ]] || { echo "The README doesn't link to the latest release" >&2; exit 1; }
  curl -fsSL -o "$OUT/app.zip" "$URL"
  shasum -a 256 "$OUT/app.zip"
  ditto -x -k "$OUT/app.zip" /Applications && rm "$OUT/app.zip"
  signature
  # What a browser adds, so macOS checks the app and asks before the first launch.
  xattr -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;$(uuidgen)" "$APP"
  first_open
  check_running
  rm -rf "$APP"
else
  brew trust --tap zsturman/tap 2>/dev/null || echo "This Homebrew doesn't need the trust step"
  brew install --cask zsturman/tap/mac-pulse
  signature
  xattr -p com.apple.quarantine "$APP" || echo "Homebrew didn't mark it as downloaded"
  first_open
  check_running
  brew uninstall --cask mac-pulse
  [[ ! -e "$APP" ]]
fi
echo "PASS: $MODE install"
