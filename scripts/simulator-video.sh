#!/bin/bash
# Check that YouTube plays in an iPhone web view, without and with the browser's ad script. Needs Xcode.
# Run it on a Mac at home: YouTube asks GitHub's servers to sign in, so it can't be checked in CI.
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
# A plain streamed video first: if that fails too, the simulator is at fault and not YouTube.
printf '%s\n' "plain 0 desktop https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8" "youtube-off 0 desktop" "youtube-on 1 desktop" "youtube-mobile 0 mobile" "vimeo 1 desktop https://player.vimeo.com/video/76979871" > "$OUT/cases"
while read -r name on mode page; do
  if [ -n "$page" ]; then export SIMCTL_CHILD_PAGE=$page; else unset SIMCTL_CHILD_PAGE; fi
  SIMCTL_CHILD_AD_SCRIPT=$on SIMCTL_CHILD_MODE=$mode xcrun simctl launch --stderr="$PWD/$OUT/err-$name.txt" "$DEV" $ID < /dev/null > /dev/null; sleep 42
  echo "ad script $on, $name: $(grep RESULT "$OUT/err-$name.txt" || tail -3 "$OUT/err-$name.txt")"
  xcrun simctl io "$DEV" screenshot "$PWD/$OUT/$name.png" < /dev/null 2>&1 | tail -1 || true; xcrun simctl terminate "$DEV" $ID < /dev/null || true
done < "$OUT/cases"
