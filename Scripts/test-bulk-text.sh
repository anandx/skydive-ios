#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 6 -emit-module -emit-library -module-name CellUse Sources/CellUse/*.swift -o "$tmp/libCellUse.dylib" -emit-module-path "$tmp/CellUse.swiftmodule"
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import CellUse
struct GlideError: Error { init(_ description: String) {} }
var cursor = GlideCursor(width: 720, height: 1500)
let printable = String(decoding: Array(32...126), as: UTF8.self)
for length in 1...128 {
    let text = String((printable + printable).prefix(length))
    let action = try cursor.decode(["type":"computer.text", "text":text])!
    let parts = LiveText.keyboardActions(for: action)!
    precondition(parts.count == (length + 31) / 32)
    var output = ""
    for part in parts {
        try await PhoneInputDelivery.deliver(part, acknowledgesKeyRelease: true, contextIsValid: { true }, send: {
            guard case .character(let character) = $0 else { fatalError() }
            output.append(character)
        }, sleep: { _ in fatalError("Extra delay") })
    }
    precondition(output == text)
}
let prefix = String(repeating: "a", count: 64)
for text in [prefix + "é", prefix + "🌎", prefix + prefix + "a", String(repeating:"x", count:4096)] {
    precondition(LiveText.keyboardActions(for:.typeText(text)) == nil)
}
let tap = PhoneAction.tap(x:0.5,y:0.5)
precondition(LiveText.keyboardActions(for:tap) == [tap])
for limit in [0, 31, 32, 33, 63, 64, 127] {
    var sent = 0
    var releases = 0
    do {
        for part in LiveText.keyboardActions(for:.typeText(prefix + prefix))! {
            try await PhoneInputDelivery.deliver(part, acknowledgesKeyRelease:true, contextIsValid:{ sent < limit }, send:{
                switch $0 {
                case .character: sent += 1
                case .releaseAll: releases += 1
                default: fatalError()
                }
            })
        }
        fatalError("Continued after context change")
    } catch PhoneInputDelivery.Failure.contextChanged {
        precondition(sent == limit && releases == 1)
    }
}
print("Live text passed lengths 1...128, printable ASCII, paste boundaries and interrupted delivery")
SWIFT
swiftc -swift-version 6 -I "$tmp" -L "$tmp" -lCellUse -Xlinker -rpath -Xlinker "$tmp" Examples/CellUseDemo/GlideCommands.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
