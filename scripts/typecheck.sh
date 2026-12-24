#!/bin/bash
# Fast check of the app's own code, reusing library modules from the last catalyst-build.sh.
set -euo pipefail
cd "$(dirname "$0")/../App"
SDK=$(xcrun --sdk macosx --show-sdk-path); IOS="$SDK/System/iOSSupport"
P=$(find .build/out/Products -maxdepth 1 -type d -name '*maccatalyst*' | head -1)
MAPS=(); while read -r m; do MAPS+=(-Xcc "-fmodule-map-file=$m"); done < <(find .build/checkouts -path '*/include/module.modulemap'; find .build/out/Intermediates.noindex/GeneratedModuleMaps-maccatalyst -name 'Z.modulemap' -o -name 'd3des.modulemap' -o -name 'RoyalVNCKitC.modulemap')
swiftc -emit-sil -wmo -Onone -o /dev/null -parse-as-library -module-name DeskPhone -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-ios26.0-macabi -sdk "$SDK" -Fsystem "$IOS/System/Library/Frameworks" -I "$IOS/usr/lib/swift" -I "$P" -F "$P" -F "$P/PackageFrameworks" ${MAPS[@]+"${MAPS[@]}"} \
  $(find Sources -name '*.swift') 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^[^ ].*(error|warning):' | sed 's#.*/App/##' | sort -u
