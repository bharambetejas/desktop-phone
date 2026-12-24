#!/bin/bash
# Fail if an app needs a library that is not inside it. A simulator can hide this by finding the library in Xcode's build folder.
set -euo pipefail
APP="${1:?usage: check-bundle.sh path/to/App.app}"; EXE="$APP/$(basename "$APP" .app)"
[ -f "$EXE" ] || { echo "FAIL no executable at $EXE"; exit 1; }
otool -l "$EXE" | grep -A2 LC_RPATH | grep -q "@executable_path/Frameworks" || { echo "FAIL the app does not look in its Frameworks folder"; exit 1; }
BAD=0; N=0
while IFS= read -r f; do
  file -b "$f" | grep -q "Mach-O" || continue
  while IFS= read -r lib; do
    N=$((N + 1))
    # Swift's own libraries come with iOS.
    case "$lib" in @rpath/libswift*) continue;; esac
    [ -e "$APP/Frameworks/${lib#@rpath/}" ] || { echo "FAIL missing ${lib#@rpath/}, needed by ${f#"$APP"/}"; BAD=1; }
  done < <(otool -L "$f" | awk '$1 ~ /^@rpath\// {print $1}' | sort -u)
done < <(find "$APP" -type f \( -perm -100 -o -name '*.dylib' \))
[ $BAD = 0 ] && echo "PASS all $N bundled-library references are inside the app"
exit $BAD
