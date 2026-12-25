#!/bin/bash
# Check that YouTube plays in an iPhone web view, without and with the browser's ad script. Needs Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
sudo xcode-select -s "$(ls -d /Applications/Xcode*.app | sort -V | tail -1)"
OUT="${1:-build/video}"; A="$OUT/Video.app"; mkdir -p "$A"; ID=com.deskphone.videotest
python3 -c 'import re; print("let adScript = " + re.search(r"static let video = (#\"\"\".*?\"\"\"#)", open("App/Sources/Support/AdBlock.swift").read(), re.S)[1])' > "$OUT/Script.swift"
xcrun -sdk iphonesimulator swiftc -swift-version 5 -target "$(uname -m)-apple-ios18.0-simulator" -o "$A/Video" Tests/simulator/Video.swift "$OUT/Script.swift"
plutil -create xml1 "$A/Info.plist"
for kv in CFBundleIdentifier=$ID CFBundleExecutable=Video CFBundleName=Video CFBundlePackageType=APPL CFBundleShortVersionString=1 CFBundleVersion=1 MinimumOSVersion=18.0; do plutil -insert "${kv%%=*}" -string "${kv#*=}" "$A/Info.plist"; done
plutil -insert UILaunchScreen -json '{}' "$A/Info.plist"; plutil -insert UIApplicationSceneManifest -json '{"UIApplicationSupportsMultipleScenes":false}' "$A/Info.plist"
codesign -s - "$A"
DEV=$(xcrun simctl list devices available -j | python3 -c 'import json,re,sys; print(max((tuple(map(int,re.findall(r"\d+",r.split("iOS-")[1]))),d["udid"]) for r,ds in json.load(sys.stdin)["devices"].items() if "iOS-" in r for d in ds if d["name"].startswith("iPhone"))[1])')
xcrun simctl boot "$DEV" || true; xcrun simctl bootstatus "$DEV" -b > /dev/null; xcrun simctl install "$DEV" "$A"
for on in 0 1; do
  SIMCTL_CHILD_AD_SCRIPT=$on xcrun simctl launch --stderr="$PWD/$OUT/err$on.txt" "$DEV" $ID > /dev/null; sleep 42
  echo "ad script $on: $(grep RESULT "$OUT/err$on.txt" || tail -3 "$OUT/err$on.txt")"
  xcrun simctl io "$DEV" screenshot "$PWD/$OUT/video$on.png" > /dev/null 2>&1 || true; xcrun simctl terminate "$DEV" $ID || true
done
