#!/bin/bash
# Compile the app for Mac Catalyst using only Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/../App"
SDK=$(xcrun --sdk macosx --show-sdk-path)
IOS="$SDK/System/iOSSupport"
# SwiftTerm has a #Preview block whose macro ships only with Xcode. Drop it from the disposable checkout.
swift package resolve
{ grep -rl '^#Preview' .build/checkouts/SwiftTerm/Sources || true; } | while read -r F; do
  chmod u+w "$F"
  perl -0pi -e 's/^#Preview.*?^\}\n//msg' "$F"
done
exec swift build -j "${JOBS:-4}" --triple arm64-apple-ios26.0-macabi \
  -Xswiftc -Fsystem -Xswiftc "$IOS/System/Library/Frameworks" \
  -Xswiftc -I -Xswiftc "$IOS/usr/lib/swift" \
  -Xcc -iframework -Xcc "$IOS/System/Library/Frameworks" \
  -Xlinker -F"$IOS/System/Library/Frameworks" \
  -Xlinker -L"$IOS/usr/lib/swift" -Xlinker -L"$IOS/usr/lib" "$@"
