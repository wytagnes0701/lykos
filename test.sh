#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build
xcrun swift Localization/compile.swift .build/translations
clang -Wall -c Sources/Probe.c -o .build/testprobe.o
xcrun swiftc -j 4 -framework IOKit -D TESTING -swift-version 5 -import-objc-header Sources/Probe.h Sources/*.swift Tests/Tests.swift Tests/SyntheticHistory.swift Tests/AITests.swift Tests/SessionTests.swift Tests/AppTransactions.swift Tests/OptimizeAITests.swift Tests/HardwareStartupTests.swift Tests/NetworkTests.swift Tests/InterfaceTests.swift Tests/ProtectionTests.swift Tests/DryRunTests.swift .build/testprobe.o -o .build/tests
.build/tests
