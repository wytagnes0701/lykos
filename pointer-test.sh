#!/bin/bash
# Opt in to real pointer input. Start on Lykos's Clean screen and leave the mouse
# untouched. --updates also fetches the public catalog and requires an available update.
set -eu
cd "$(dirname "$0")"
mkdir -p .build
xcrun swiftc Tests/PointerSmoke.swift -o .build/PointerSmoke
exec .build/PointerSmoke "$@"
