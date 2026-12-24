#!/bin/bash
# Build the Release app for the iPhone simulator, open it twice (the second time restores the session), and fail with the crash details if it dies.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-build/simulator}"; mkdir -p "$OUT"; ID=com.bharambetejas.deskphone
read -r DEV NAME < <(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
best = max(((tuple(map(int, re.findall(r"\d+", r.split("iOS-")[1]))), d["name"], d["udid"]) for r, ds in json.load(sys.stdin)["devices"].items() if "iOS-" in r for d in ds if d["name"].startswith("iPhone")))
print(best[2], best[1], "iOS", ".".join(map(str, best[0])))')
echo "Simulator: $NAME"
(xcrun simctl boot "$DEV" 2>/dev/null; xcrun simctl bootstatus "$DEV" -b > /dev/null) & BOOT=$!
xcodebuild build -project DeskPhone.xcodeproj -scheme DeskPhone -configuration Release -destination "id=$DEV" -derivedDataPath "$OUT/dd" -skipMacroValidation -skipPackagePluginValidation > "$OUT/build.log" 2>&1 || { grep -E "error:|FAILED" "$OUT/build.log" | sort -u | head -40; exit 1; }
wait $BOOT
APP="$OUT/dd/Build/Products/Release-iphonesimulator/DeskPhone.app"
scripts/check-bundle.sh "$APP"
xcrun simctl install "$DEV" "$APP"
touch "$OUT/start"
FAIL=0
for n in 1 2; do
  PID=$(xcrun simctl launch --stdout="$PWD/$OUT/out$n.txt" --stderr="$PWD/$OUT/err$n.txt" "$DEV" $ID | awk '{print $NF}') || PID=0
  sleep 12
  xcrun simctl io "$DEV" screenshot "$OUT/launch$n.png" > /dev/null 2>&1 || true
  if [ "$PID" != 0 ] && kill -0 "$PID" 2>/dev/null; then echo "PASS launch $n: still running after 12 s"; else echo "FAIL launch $n: the app exited"; FAIL=1; tail -40 "$OUT/err$n.txt" || true; fi
  xcrun simctl terminate "$DEV" $ID 2>/dev/null || true
done
if [ $FAIL = 1 ]; then
  sleep 8
  find ~/Library/Logs/DiagnosticReports -name 'DeskPhone*.ips' -newer "$OUT/start" -exec cp {} "$OUT/" \;
  python3 scripts/crash-summary.py "$OUT"/*.ips || true
  xcrun simctl spawn "$DEV" log show --last 3m --style compact --predicate 'process == "DeskPhone" AND messageType >= 16' 2>/dev/null | tail -40 | cut -c1-600 || true
fi
exit $FAIL
