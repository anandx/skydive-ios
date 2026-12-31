#!/bin/bash
# Run on macOS after Xcode resolves the WebRTC package.
set -euo pipefail
cd "$(dirname "$0")/.."
headers="${1:-.build/DerivedData/SourcePackages/artifacts/webrtc/WebRTC/WebRTC.xcframework/ios-arm64/WebRTC.framework/Headers}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ln -s "$(cd "$headers" && pwd)" "$tmp/WebRTC"
xcrun clang -Wno-unused-value -fobjc-arc -I"$tmp" -IExamples/CellUseDemo -framework Foundation \
    -framework AVFoundation Tests/AudioPeer/Device.m -o "$tmp/test"
"$tmp/test"
