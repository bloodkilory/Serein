#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
export MACOSX_DEPLOYMENT_TARGET=13.0
mkdir -p build
xcrun swiftc -target "$(uname -m)-apple-macosx13.0" -module-name SereinChecks Sources/Localization.swift Sources/FileTools.swift Sources/SystemMetrics.swift Sources/StatusGlyph.swift Sources/MeterNumerals.swift Sources/MenuBarHider.swift Tests/CoreChecks.swift -o build/core-checks
./build/core-checks
