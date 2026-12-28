#!/bin/bash
# Walks through the Debug app and captures screenshots into build/screenshots (about seven minutes; takes focus).
# Storage uses generated sample folders. Review every image for private process names before publishing.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build/Walkthrough.xcresult build/screenshots
# A known, bounded CPU load for the walkthrough to find in Processes.
printf '#include <time.h>\nint main(void){time_t end=time(0)+120;volatile double x=0;while(time(0)<end)for(int i=0;i<1000000;i++)x+=i;return 0;}\n' \
  | xcrun clang -x c -O1 -o build/mpburn -
LOG="$(mktemp -t macpulse-walkthrough)"
xcodebuild build-for-testing -project MacPulse.xcodeproj -scheme MacPulse -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath build/DerivedData-mac CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- -quiet
build/mpburn & BURN=$!
trap 'kill $BURN 2>/dev/null || true; rm -f build/mpburn' EXIT
STATUS=0
TEST_RUNNER_MACPULSE_WALKTHROUGH=1 xcodebuild test-without-building -project MacPulse.xcodeproj -scheme MacPulse \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData-mac \
  -resultBundlePath build/Walkthrough.xcresult -only-testing:MacPulseUITests/WalkthroughUITests > "$LOG" 2>&1 || STATUS=$?
grep -E "WALK|error:|Executed" "$LOG" | sort -u || true
xcrun xcresulttool export attachments --path build/Walkthrough.xcresult --output-path build/screenshots >/dev/null
python3 - <<'PY'
import json, os
folder = "build/screenshots"
for test in json.load(open(f"{folder}/manifest.json")):
    for a in test["attachments"]:
        source = f'{folder}/{a["exportedFileName"]}'
        if source.endswith(".png"): os.rename(source, f'{folder}/{a["suggestedHumanReadableName"].split("_")[0]}.png')
        elif os.path.exists(source): os.remove(source)
PY
ls build/screenshots
exit $STATUS
