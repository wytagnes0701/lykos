#!/bin/bash
# Check the shipped arm64 load commands without launching any packaged code.
set -euo pipefail
[[ $# == 1 ]] || { echo 'Usage: bash release19-targets.sh app-path' >&2; exit 2; }
root="$1/Contents"
minimum=$(plutil -extract LSMinimumSystemVersion raw "$root/Info.plist")
status=0
for part in Lykos LykosFanService LykosCleanService m1ddc; do
  build=$(xcrun vtool -arch arm64 -show-build "$root/MacOS/$part")
  # Compare components numerically, treating omitted minor/patch fields as zero.
  if ! awk -v minimum="$minimum" -v part="$part" '
    function version(s) { return s ~ /^[0-9]+([.][0-9]+)?([.][0-9]+)?$/ }
    $1 == "platform" { platforms++; platform = $2 }
    $1 == "minos" { targets++; target = $2 }
    END {
      if (platforms != 1 || platform != "MACOS" || targets != 1 ||
          !version(target) || !version(minimum)) {
        print "FAIL — cannot establish arm64 macOS compatibility for " part
        exit 1
      }
      split(target, actual, "[.]")
      split(minimum, declared, "[.]")
      for (i = 1; i <= 3; i++) {
        if (actual[i]+0 < declared[i]+0) break
        if (actual[i]+0 > declared[i]+0) {
          print "FAIL — " part " requires macOS " target ", bundle declares " minimum
          exit 1
        }
      }
    }' <<<"$build" >&2; then
    status=1
  fi
done
exit "$status"
