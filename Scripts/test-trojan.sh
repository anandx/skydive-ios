#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=Examples/CellUseDemo
if [[ "$(uname -s)" == Darwin ]]; then
    # Link the C object and Swift test against the same macOS deployment target.
    export MACOSX_DEPLOYMENT_TARGET=15.0
fi
cc -std=c11 -Wall -Wextra -Werror -I"$src" -c "$src/TrojanWire.c" -o "$tmp/wire.o"
cc -std=c11 -Wall -Wextra -Werror -I"$src" Tests/Trojan/test_wire.c "$tmp/wire.o" -o "$tmp/wire"
"$tmp/wire"
if [[ "$(uname -s)" == Darwin ]]; then
    swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx15.0" \
        -import-objc-header "$src/TrojanWire.h" "$src"/Trojan{Route,Relay}.swift \
        Tests/Trojan/ProxySmoke.swift "$tmp/wire.o" -o "$tmp/proxy-smoke"
    "$tmp/proxy-smoke"
    xcrun --sdk iphoneos swiftc -typecheck -swift-version 6 -target arm64-apple-ios27.0 \
        -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -import-objc-header "$src/TrojanWire.h" \
        "$src"/Trojan{Route,Relay,Settings}.swift \
        "$src"/{SessionConnection,GlideAccount,AccountUsage,BrowserLogin}.swift
fi
