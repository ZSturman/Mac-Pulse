#!/bin/bash
# UI tests for the Debug app. Storage cleanup runs only against a disposable fixture in the temporary folder, with a
# fake Trash inside it and a simulated process list; settings go to a separate test preferences suite.
# The tests take keyboard and mouse focus for about a minute.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
rm -rf build/UITests.xcresult
xcodebuild test -project MacPulse.xcodeproj -scheme MacPulse -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath build/DerivedData-mac -resultBundlePath build/UITests.xcresult \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- -only-testing:MacPulseUITests "$@"
