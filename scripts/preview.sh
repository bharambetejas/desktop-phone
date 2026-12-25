#!/bin/bash
# Wrap the Catalyst build in an app bundle for running on this Mac. No Xcode needed.
# Usage: preview.sh            build and open the interactive preview
#        preview.sh bundle     only assemble the bundle
#        preview.sh test DIR PART...   run self-test parts in parallel, saving logs and screenshots in DIR
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/DeskPhone.app
P=App/.build/out/Products/Debug-maccatalyst
bundle() {
  [ -f App/Resources/Web/editor.js ] || (cd Web && npm ci --ignore-scripts && npm run build)
  rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
  cp "$P/DeskPhone" "$APP/Contents/MacOS/"
  cp -R App/Resources/Web "$APP/Contents/Resources/Web"
  find "$P" "$P/PackageFrameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -exec cp -R {} "$APP/Contents/Frameworks/" \; 2>/dev/null || true
  find "$P" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;
  sed -e 's/$(EXECUTABLE_NAME)/DeskPhone/; s/$(PRODUCT_BUNDLE_IDENTIFIER)/com.deskphone.preview/; s/$(PRODUCT_NAME)/DeskPhone/; s/$(PRODUCT_MODULE_NAME)/DeskPhone/; s/$(MARKETING_VERSION)/1.0/; s/$(CURRENT_PROJECT_VERSION)/1/' App/Info.plist > "$APP/Contents/Info.plist"
  plutil -remove LSRequiresIPhoneOS "$APP/Contents/Info.plist"
  plutil -insert LSMinimumSystemVersion -string 15.0 "$APP/Contents/Info.plist"
  plutil -insert UIDeviceFamily -json '[2]' "$APP/Contents/Info.plist"
  install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/DeskPhone" 2>/dev/null || true
  codesign --force --deep -s - "$APP" 2>/dev/null
}
case "${1:-}" in
  bundle) bundle ;;
  test)
    OUT=$2; shift 2; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd); PIDS=(); SSHD= VNCD= BOX=
    # Stops only the servers started below.
    trap 'for p in $SSHD $VNCD; do kill $p 2>/dev/null || true; done; [ -z "$BOX" ] || docker stop -t 1 "$BOX" >/dev/null' EXIT
    for part in "$@"; do
      rm -rf "$OUT/$part"; mkdir -p "$OUT/$part/home"
      if [ "$part" = ssh ]; then
        K="$OUT/ssh/server"; mkdir -p "$K"; chmod 700 "$K"; PORT=$((RANDOM % 10000 + 30000))
        ssh-keygen -q -t ed25519 -N '' -f "$K/host"; touch "$K/authorized"
        printf 'Port %s\nListenAddress 127.0.0.1\nHostKey %s/host\nAuthorizedKeysFile %s/authorized\nPidFile none\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\n' "$PORT" "$K" "$K" > "$K/config"
        /usr/sbin/sshd -D -e -f "$K/config" 2> "$K/log" & SSHD=$!
        export DESKPHONE_SSH_PORT=$PORT DESKPHONE_SSH_USER=$USER DESKPHONE_SSH_AUTHORIZED="$K/authorized"
      fi
      if [ "$part" = vnc ]; then
        export DESKPHONE_VNC_PORT=$((RANDOM % 10000 + 40000)) DESKPHONE_VNC_LOG="$OUT/vnc/server.txt"
        python3 Tests/servers/vnc.py "$DESKPHONE_VNC_PORT" "$DESKPHONE_VNC_LOG" 2> "$OUT/vnc/server-errors.txt" & VNCD=$!
      fi
      if [ "$part" = rdp ]; then
        docker image inspect deskphone-rdp-test >/dev/null 2>&1 || docker build -q -t deskphone-rdp-test Tests/servers
        mkdir -p "$OUT/rdp/out"; chmod 777 "$OUT/rdp/out"; export DESKPHONE_RDP_PORT=$((RANDOM % 10000 + 50000)) DESKPHONE_RDP_OUT="$OUT/rdp/out"
        BOX=$(docker run -d --rm -p "127.0.0.1:$DESKPHONE_RDP_PORT:3389" -v "$DESKPHONE_RDP_OUT:/out" deskphone-rdp-test); sleep 2
      fi
      DESKPHONE_HOME="$OUT/$part/home" DESKPHONE_SELFTEST="$OUT/$part" DESKPHONE_PART="$part" \
        "$APP/Contents/MacOS/DeskPhone" > "$OUT/$part/stdout.txt" 2>&1 & PIDS+=($!)
    done
    # Stop anything still running after a minute. Debian's test boots twice, so it gets longer.
    LIMIT=60; case " $* " in *" linux "*|*" install "*) LIMIT=420 ;; *" ads "*) LIMIT=100 ;; esac
    ( sleep $LIMIT; kill "${PIDS[@]}" ) >/dev/null 2>&1 & W=$!
    R=0; for p in "${PIDS[@]}"; do wait "$p" || R=1; done; { pkill -P $W; kill $W; } 2>/dev/null || true
    for part in "$@"; do echo "== $part"; cat "$OUT/$part/log.txt" 2>/dev/null || { echo "no log"; tail -5 "$OUT/$part/stdout.txt"; }; echo; done
    exit $R ;;
  *) scripts/catalyst-build.sh && bundle && open "$APP" ;;
esac
