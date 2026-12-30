#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc Sources/HelperProtocol.swift Sources/CleanPolicy.swift Sources/CleanProtocol.swift \
  Sources/CleanService/Inventory.swift Acceptance/CleanIPC.swift -o .build/clean-ipc
.build/clean-ipc
