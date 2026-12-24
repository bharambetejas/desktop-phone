#!/bin/bash
# Build the bundled web tools and generate DeskPhone.xcodeproj. Needs Node and XcodeGen (brew install node xcodegen).
set -euo pipefail
cd "$(dirname "$0")/.."
(cd Web && npm ci --ignore-scripts --no-audit --no-fund && npm run -s build)
"${XCODEGEN:-xcodegen}" generate
# Pin the same dependency versions the Mac preview is tested with.
D=DeskPhone.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$D" && cp App/Package.resolved "$D/Package.resolved"
echo "Open DeskPhone.xcodeproj, choose your team under Signing & Capabilities, then run on your iPhone."
