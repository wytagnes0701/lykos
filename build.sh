#!/bin/bash
set -eu
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
case "${1:-}" in
  ""|--next) destination="$PWD/Lykos.app" ;;
  *) echo "Usage: ./build.sh [--next]" >&2; exit 2 ;;
esac
# Never compile or sign in the live app. A failed build leaves it untouched.
mkdir -p .build
work=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
bundle="$work/Lykos.app"
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
clang -O2 -Wall -c Sources/Probe.c -o "$work/probe.o"
xcrun swiftc -target arm64-apple-macosx14.0 -whole-module-optimization -num-threads 3 -framework IOKit -swift-version 5 -O -import-objc-header Sources/Probe.h Sources/*.swift "$work/probe.o" -o "$work/Lykos"
cp Info.plist "$app/"
cp Assets/* LICENSE THIRD_PARTY_NOTICES.md "$app/Resources/"
xcrun swift Localization/compile.swift "$app/Resources"
cp "$work/Lykos" "$app/MacOS/Lykos"
mkdir -p "$app/Library/LaunchDaemons"
cp Sources/FanService/*.plist Sources/CleanService/*.plist "$app/Library/LaunchDaemons/"
xcrun swiftc -target arm64-apple-macosx14.0 -O -swift-version 5 Sources/HelperProtocol.swift Sources/FanService/main.swift -o "$app/MacOS/LykosFanService"
xcrun swiftc -target arm64-apple-macosx14.0 -O -swift-version 5 \
  -import-objc-header Sources/CleanService/Membership.h Sources/HelperProtocol.swift \
  Sources/CleanPolicy.swift Sources/CleanProtocol.swift Sources/CleanService/*.swift -o "$app/MacOS/LykosCleanService"
ddc=Sources/ThirdParty/m1ddc
clang -O2 -fmodules -I"$ddc/headers" -framework CoreDisplay "$ddc"/sources/*.m -o "$app/MacOS/m1ddc"
cp "$ddc/LICENSE" "$app/Resources/m1ddc-LICENSE.txt"
identity="${LYKOS_SIGN_IDENTITY:-${BURROW_SIGN_IDENTITY:--}}"
sign=(--force --sign "$identity")
if [[ "$identity" != - ]]; then sign+=(--options runtime --timestamp); fi
codesign "${sign[@]}" --identifier local.burrow.Cleaner.Next.CleanService "$app/MacOS/LykosCleanService"
codesign "${sign[@]}" --identifier local.burrow.Cleaner.Next.FanService "$app/MacOS/LykosFanService"
codesign "${sign[@]}" --identifier local.burrow.Cleaner.Next.m1ddc "$app/MacOS/m1ddc"
codesign "${sign[@]}" "$bundle"
codesign --verify --strict --deep "$bundle"

# Keep the compiler output for UUID comparisons. Publish the complete app by
# same-volume rename, swapping only a recognized previous build.
mv -f "$work/Lykos" .build/Lykos
if [[ -e "$destination" || -L "$destination" ]]; then
  [[ ! -L "$destination" && -d "$destination" &&
     $(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist") == local.burrow.Cleaner.Next ]] ||
    { echo "Unrecognized build destination. Leaving it untouched." >&2; exit 1; }
  # Never silently replace a certificate-signed app with an unrelated identity.
  previous=$(codesign -d -r- "$destination" 2>&1 | sed -n 's/^designated => //p')
  if [[ -n "$previous" ]]; then
    codesign --verify --strict -R="$previous" "$bundle" || {
      echo "Signing identity changed. Keeping the installed app and its privacy identity." >&2
      exit 1
    }
  fi
  xcrun swift - "$bundle" "$destination" <<'SWIFT'
import Darwin
guard renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) == 0
else { perror("Lykos bundle swap"); exit(1) }
SWIFT
else
  mv "$bundle" "$destination"
fi
