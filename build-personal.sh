#!/bin/bash
# Build a locally signed personal copy without touching an installed or running app.
set -euo pipefail
cd "$(dirname "$0")"
umask 022
fail() { echo "Personal Edition: $*" >&2; exit 1; }
[[ $(uname -s) == Darwin ]] || fail "Requires macOS."
[[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]] || fail "Requires Apple silicon."
version=$(sw_vers -productVersion)
[[ ${version%%.*} -ge 14 ]] || fail "Requires macOS 14 or newer."
xcrun --sdk macosx --show-sdk-path >/dev/null || fail "Install Xcode with the macOS SDK."
for tool in swiftc clang vtool; do
  xcrun --find "$tool" >/dev/null || fail "Missing Xcode tool: $tool"
done

release=$(plutil -extract CFBundleShortVersionString raw Info.plist)
build=$(plutil -extract CFBundleVersion raw Info.plist)
[[ $release =~ ^[0-9]+([.][0-9]+)*$ && $build =~ ^[0-9]+$ ]] || fail "Invalid version"
image="Lykos-${release}-Build${build}-Personal.dmg"
out="$PWD/dist"
mkdir -p .build "$out"
work=$(mktemp -d "$PWD/.build/personal.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Acceptance" "$work/volume"
cp -R Assets Localization Sources Info.plist LICENSE THIRD_PARTY_NOTICES.md build.sh verify-release.sh "$work/"
cp Acceptance/release19-targets.sh "$work/Acceptance/"
cp Personal/首次開啟授權指南.txt "$work/volume/"
cd "$work"
app="Lykos.app"
LYKOS_SIGN_IDENTITY=- ./build.sh
./verify-release.sh --local "$app"
for part in Lykos LykosFanService LykosCleanService m1ddc; do
  signature=$(codesign -dv "$app/Contents/MacOS/$part" 2>&1)
  grep -Fxq 'Signature=adhoc' <<<"$signature" || fail "Unexpected signing identity: $part"
done
mv "$app" volume/
ln -s /Applications volume/Applications
hdiutil create -quiet -fs HFS+ -format UDZO -volname "Lykos Personal" -srcfolder volume "$image"
hdiutil verify -quiet "$image"
shasum -a 256 "$image" > "$image.sha256"
shasum -a 256 -c "$image.sha256"
mv -f "$image" "$image.sha256" "$out/"
printf 'Personal Edition (ad hoc, not notarized)\n%s\n%s\n' "$out/$image" "$out/$image.sha256"
