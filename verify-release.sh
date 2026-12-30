#!/bin/bash
# Verification only. This script never uploads, signs, installs or changes a bundle.
set -euo pipefail
cd "$(dirname "$0")"
mode=distribution
if [[ ${1:-} == --local ]]; then mode=local; shift; fi
[[ $# -le 1 ]] || { echo 'Usage: ./verify-release.sh [--local] [app-path]' >&2; exit 2; }
app=${1:-"$PWD/Lykos.app"}
root="$app/Contents"
helper=local.burrow.Cleaner.Next.FanService
service="$root/Library/LaunchDaemons/$helper.plist"
fail() { echo "FAIL — $*" >&2; exit 1; }
[[ -d "$root" && ! -L "$app" ]] || fail "Missing app or symbolic link"
# A candidate built with a private umask can verify for its creator while
# remaining unusable from another account or the system Applications folder.
if [[ $mode == distribution ]]; then
  inaccessible=$(find "$app" \( -type d ! -perm -005 -o -type f ! -perm -004 \) -print -quit)
  [[ -z $inaccessible ]] || fail "Cannot read the package from another account: $inaccessible"
  for executable in Lykos LykosFanService LykosCleanService m1ddc; do
    [[ -z $(find "$root/MacOS/$executable" ! -perm -001 -print -quit) ]] ||
      fail "Missing execute permission for other accounts: $executable"
  done
fi
plutil -lint "$root/Info.plist" "$service"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable CFBundleIconFile; do
  [[ $(plutil -extract "$key" raw "$root/Info.plist") == Lykos ]] || fail "Incorrect $key"
done
[[ -f "$root/Resources/Lykos.icns" ]] || fail "Missing Lykos icon"
cmp Info.plist "$root/Info.plist" || fail "Bundle metadata differs from the source"
cmp "Sources/FanService/$helper.plist" "$service" || fail "Helper definition differs from the source"
[[ $(plutil -extract Label raw "$service") == "$helper" ]] || fail "Incorrect service label"
[[ $(plutil -extract BundleProgram raw "$service") == Contents/MacOS/LykosFanService ]] || fail "Incorrect helper path"
clean=local.burrow.Cleaner.Next.CleanService
definition="$root/Library/LaunchDaemons/$clean.plist"
plutil -lint "$definition"
cmp "Sources/CleanService/$clean.plist" "$definition" || fail "Incorrect Clean service definition"
[[ $(plutil -extract Label raw "$definition") == "$clean" ]] || fail "Incorrect Clean service label"
[[ $(plutil -extract BundleProgram raw "$definition") == Contents/MacOS/LykosCleanService ]] || fail "Incorrect Clean service path"
for document in LICENSE THIRD_PARTY_NOTICES.md; do
  cmp "$document" "$root/Resources/$document" || fail "Missing or changed $document"
done
cmp Sources/ThirdParty/m1ddc/LICENSE "$root/Resources/m1ddc-LICENSE.txt" || fail "Missing or changed m1ddc license"
for file in Assets/*; do
  cmp "$file" "$root/Resources/${file##*/}" || fail "Missing or changed asset"
done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swift Localization/compile.swift "$tmp"
for lang in "$tmp"/*.lproj; do
  plutil -convert xml1 -o "$tmp/reference.xml" "$lang/Localizable.strings"
  plutil -convert xml1 -o "$tmp/app.xml" "$root/Resources/${lang##*/}/Localizable.strings"
  grep -Fq '<key>About Lykos</key>' "$tmp/app.xml" || fail "Missing Lykos label in ${lang##*/}"
  if grep -Fiq 'Burrow' "$tmp/app.xml"; then fail "Old branding in ${lang##*/}"; fi
  cmp "$tmp/reference.xml" "$tmp/app.xml" || fail "Incorrect strings for ${lang##*/}"
done
codesign --verify --strict --deep --all-architectures "$app"
team=''
for part in Lykos LykosFanService LykosCleanService m1ddc; do
  exe="$root/MacOS/$part"
  [[ -x "$exe" && ! -L "$exe" ]] || fail "Missing executable $part"
  lipo "$exe" -verify_arch arm64
  expected=local.burrow.Cleaner.Next
  if [[ $part == LykosFanService ]]; then expected=$helper; fi
  if [[ $part == LykosCleanService ]]; then expected=$clean; fi
  if [[ $part == m1ddc ]]; then expected=local.burrow.Cleaner.Next.m1ddc; fi
  signature=$(codesign -dvvv "$exe" 2>&1)
  grep -Fxq "Identifier=$expected" <<<"$signature" || fail "Incorrect bundle identifier for $part"
  if [[ $mode == distribution ]]; then
    grep -q '^Authority=Developer ID Application:' <<<"$signature" || fail "$part requires Developer ID Application signing"
    grep -q 'flags=.*runtime' <<<"$signature" || fail "$part requires hardened runtime"
    grep -q '^Timestamp=' <<<"$signature" || fail "$part requires a secure timestamp"
    current=$(sed -n 's/^TeamIdentifier=//p' <<<"$signature")
    [[ $current =~ ^[A-Z0-9]{10}$ ]] || fail "Missing team for $part"
    [[ -z $team || $current == "$team" ]] || fail "App and helper teams differ"
    team=$current
  fi
done
bash Acceptance/release19-targets.sh "$app"
if [[ $mode == distribution ]]; then
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"
  echo "PASS — distribution package checks. Separate functional acceptance is required."
else
  echo "PASS — local bundle only. Developer ID, notarization and Gatekeeper remain unchecked."
fi
