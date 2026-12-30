#!/bin/bash
# Build a fresh, isolated candidate. No live app replacement or system prompts.
set -euo pipefail
cd "$(dirname "$0")"
# mktemp keeps the enclosing candidate private. Resource copies and executables
# inside a distributable app must also work for other local accounts.
umask 022
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/candidate.XXXXXXXX")
echo "Candidate directory $stage"
cp -R Sources Tests Assets Localization Acceptance Info.plist LICENSE THIRD_PARTY_NOTICES.md build.sh test.sh verify-release.sh "$stage/"
(
  cd "$stage"
  ./build.sh >build.log 2>&1 || { tail -50 build.log; exit 1; }
  ./verify-release.sh --local
  xcrun swiftc Sources/HelperProtocol.swift Acceptance/FanIPC.swift -o .build/fan-ipc
  .build/fan-ipc
  bash Acceptance/clean-ipc.sh
  (
    archive=$(mktemp -d)
    trap 'rm -rf "$archive"' EXIT
    ditto -c -k --keepParent "Lykos.app" "$archive/local.zip"
    ditto -x -k "$archive/local.zip" "$archive/expanded"
    ./verify-release.sh --local "$archive/expanded/Lykos.app"
    for executable in Lykos LykosFanService LykosCleanService m1ddc; do
      path="Lykos.app/Contents/MacOS/$executable"
      cmp "$path" "$archive/expanded/$path"
    done
    echo "PASS — local archive round trip"
  )
  ./test.sh >tests.log 2>&1 || { tail -50 tests.log; exit 1; }
  .build/tests --package-acceptance "$PWD/Lykos.app"
  LYKOS_TEST_REMNANT_EVENTS=1 .build/tests >events.log 2>&1 || { tail -50 events.log; exit 1; }
  xcrun swiftc -framework IOKit -D TESTING -swift-version 5 -import-objc-header Sources/Probe.h \
    Sources/*.swift Tests/MenuBarRender.swift .build/testprobe.o -o .build/menu-render
  .build/menu-render
  ./Acceptance/review.sh >review.log 2>&1 || { tail -50 review.log; exit 1; }
  [[ $(grep -c '^PASS' tests.log) -ge 258 ]]
  [[ $(grep -c '^PASS' events.log) -ge 259 ]]
  [[ $(grep -c '^PASS' review.log) -eq 11 ]]
  echo "Passed $(grep -c '^PASS' review.log) language runs for Status and review dialogs."
  echo "Passed $(grep -c '^PASS' tests.log) standard and $(grep -c '^PASS' events.log) event-enabled groups."
)
for part in Sources Tests Assets Localization Acceptance Info.plist LICENSE THIRD_PARTY_NOTICES.md build.sh test.sh verify-release.sh; do
  diff -qr "$part" "$stage/$part"
done
echo "Local checks passed. Run ./verify-release.sh on the notarized bundle before distribution."
