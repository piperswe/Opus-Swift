#!/usr/bin/env bash
set -euo pipefail
for pair in 'iphonesimulator ios15.0' 'appletvsimulator tvos15.0' 'watchsimulator watchos8.0' 'xrsimulator xros1.0'; do
    read -r sdk target <<<"$pair"
    swift build -c release --target Opus --triple "arm64-apple-${target}-simulator" --sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" --scratch-path ".build/simulator-$sdk" --build-system native "$@"
done
