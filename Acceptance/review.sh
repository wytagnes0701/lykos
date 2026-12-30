#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
clang -c Sources/Probe.c -o "$out/probe.o"
swiftc -D TESTING -framework IOKit -swift-version 5 -import-objc-header Sources/Probe.h Sources/*.swift Acceptance/Review.swift "$out/probe.o" -o "$out/check"
swift Localization/compile.swift "$out"
for lang in en zh-Hans zh-Hant ja ko fr de it es pt-BR nl; do
  "$out/check" -burrowLanguage "$lang"
done
