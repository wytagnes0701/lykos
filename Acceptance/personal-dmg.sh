#!/bin/bash
# Verify the artifact consumers actually receive, without launching it.
set -euo pipefail
cd "$(dirname "$0")/.."
release=$(plutil -extract CFBundleShortVersionString raw Info.plist)
build=$(plutil -extract CFBundleVersion raw Info.plist)
image="Lykos-${release}-Build${build}-Personal.dmg"
(
  cd dist
  [[ $(shasum -a 256 "$image") == "$(cat "$image.sha256")" ]]
  shasum -a 256 -c "$image.sha256"
  hdiutil verify -quiet "$image"
)
mount=$(mktemp -d /private/tmp/lykos-personal.XXXXXXXX)
mounted=false
cleanup() {
  if $mounted; then hdiutil detach -quiet "$mount" || return 1; fi
  rmdir "$mount"
}
trap cleanup EXIT
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "dist/$image"
mounted=true
[[ $(readlink "$mount/Applications") == /Applications ]]
cmp Personal/首次開啟授權指南.txt "$mount/首次開啟授權指南.txt"
app="$mount/Lykos.app"
[[ -d "$app" && ! -L "$app" ]]
./verify-release.sh --local "$app"
for part in Lykos LykosFanService LykosCleanService m1ddc; do
  signature=$(codesign -dv "$app/Contents/MacOS/$part" 2>&1)
  grep -Fxq 'Signature=adhoc' <<<"$signature"
done
echo "PASS — mounted Build $build, ad hoc signatures, Applications shortcut and guide"
