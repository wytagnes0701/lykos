#!/bin/bash
# Exercise replacement and recovery in a disposable installation only.
set -euo pipefail
[[ $# == 2 ]] || { echo 'Usage: replacement.sh older-bundle newer-bundle' >&2; exit 2; }
old=$1
new=$2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
live="$work/Lykos.app"
staged="$work/Update.app"
verify() {
  local path=$1
  codesign --verify --deep --strict "$path"
  [[ $(plutil -extract CFBundleIdentifier raw "$path/Contents/Info.plist") == local.burrow.Cleaner.Next ]]
}
verify "$old"
verify "$new"
oldBuild=$(plutil -extract CFBundleVersion raw "$old/Contents/Info.plist")
newBuild=$(plutil -extract CFBundleVersion raw "$new/Contents/Info.plist")
[[ "$oldBuild" =~ ^[0-9]+$ && "$newBuild" =~ ^[0-9]+$ ]] && (( 10#$oldBuild < 10#$newBuild )) || {
  echo 'Select ascending numeric builds.' >&2
  exit 1
}
ditto "$old" "$live"
ditto "$new" "$staged"
# A missing packaged helper must prevent promotion. Only alter the temporary copy.
mv "$staged/Contents/MacOS/LykosFanService" "$work/helper"
if codesign --verify --deep --strict "$staged" 2>/dev/null; then exit 1; fi
verify "$live"
mv "$work/helper" "$staged/Contents/MacOS/LykosFanService"
verify "$staged"
cat >"$work/swap.swift" <<'SWIFT'
import Darwin
if CommandLine.arguments[3] == "before" { _exit(70) }
guard renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) == 0
else { perror("swap"); exit(1) }
if CommandLine.arguments[3] == "after" { _exit(71) }
SWIFT
xcrun swiftc "$work/swap.swift" -o "$work/swap"
# Exit the disposable child at each side of the atomic filesystem operation.
# A fresh process must be able to identify both complete copies by their contents.
check_pair() {
  verify "$live"
  verify "$staged"
  diff -qr "$live" "$1"
  diff -qr "$staged" "$2"
}
interrupted_swap() {
  local original=$1 candidate=$2 phase status
  for phase in before after; do
    status=0
    "$work/swap" "$live" "$staged" "$phase" || status=$?
    if [[ $phase == before ]]; then
      [[ $status == 70 ]]
      check_pair "$original" "$candidate"
    else
      [[ $status == 71 ]]
      check_pair "$candidate" "$original"
    fi
  done
}
interrupted_swap "$old" "$new"
interrupted_swap "$new" "$old"
"$work/swap" "$live" "$staged" retry
check_pair "$new" "$old"
echo "PASS — disposable bundle upgrade $oldBuild to $newBuild, interrupted promotion, rollback and retry"
