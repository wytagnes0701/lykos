#!/bin/bash
# Standalone check for a downloaded release. Requires only macOS system tools.
# Does not launch the app, remove quarantine, install services or grant access.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
fail() { echo "FAIL — $*" >&2; exit 1; }
[[ $# == 3 ]] || { echo "Usage: check-archive.sh release.zip expected-sha256 expected-team-id" >&2; exit 2; }
zip=$1
digest=$2
team=$3
[[ -f "$zip" && ! -L "$zip" ]] || fail "Expected a release ZIP"
[[ $digest =~ ^[a-f0-9]{64}$ && $team =~ ^[A-Z0-9]{10}$ ]] || fail "Invalid digest or team ID"
actual=$(shasum -a 256 < "$zip")
[[ ${actual%% *} == "$digest" ]] || fail "Release ZIP checksum mismatch"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ditto -x -k "$zip" "$tmp"
app="$tmp/Lykos.app"
[[ -d "$app" && ! -L "$app" ]] || fail "Expected Lykos.app at archive root"
codesign --verify --deep --strict --all-architectures "$app"
root="$app/Contents"
id=local.burrow.Cleaner.Next
plist="$root/Library/LaunchDaemons/$id.FanService.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$root/Info.plist") == "$id" &&
   $(plutil -extract CFBundleExecutable raw "$root/Info.plist") == Lykos &&
   $(plutil -extract Label raw "$plist") == "$id.FanService" &&
   $(plutil -extract BundleProgram raw "$plist") == Contents/MacOS/LykosFanService ]] ||
  fail "Unexpected app or helper definition"
clean="$root/Library/LaunchDaemons/$id.CleanService.plist"
[[ $(plutil -extract Label raw "$clean") == "$id.CleanService" &&
   $(plutil -extract BundleProgram raw "$clean") == Contents/MacOS/LykosCleanService ]] ||
  fail "Unexpected Clean helper definition"
for part in Lykos LykosFanService LykosCleanService m1ddc; do
  exe="$root/MacOS/$part"
  expected=$id
  if [[ $part == LykosCleanService ]]; then expected="$id.CleanService"; fi
  if [[ $part == LykosFanService ]]; then expected="$id.FanService"; fi
  [[ -x "$exe" && ! -L "$exe" ]] || fail "Missing $part"
  if [[ $part == m1ddc ]]; then expected="$id.m1ddc"; fi
  signature=$(codesign -dvvv "$exe" 2>&1)
  grep -Fxq "Identifier=$expected" <<<"$signature" || fail "Unexpected identifier for $part"
  grep -q '^Authority=Developer ID Application:' <<<"$signature" || fail "Missing Developer ID Application signature for $part"
  grep -Fxq "TeamIdentifier=$team" <<<"$signature" || fail "Unexpected signing team for $part"
  grep -q 'flags=.*runtime' <<<"$signature" || fail "Missing hardened runtime for $part"
  grep -q '^Timestamp=' <<<"$signature" || fail "Missing secure timestamp for $part"
done
spctl --assess --type execute --verbose=2 "$app"
echo "PASS — release archive and Gatekeeper assessment for build $(plutil -extract CFBundleVersion raw "$root/Info.plist")"
