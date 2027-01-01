#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
let name = UUID().uuidString
let store = UserDefaults(suiteName:name)!
defer { store.removePersistentDomain(forName:name) }
let now = Date()
for acted in [true, false] {
    for (code, expected) in [("rate_limit_error",SessionLimit.rate), ("rate_limit_exceeded",.rate),
                              ("usage_limit_reached",.usage), ("insufficient_quota",.usage)] {
        let value = SessionLimit.classify(service:code, answerStatus:nil, acted:acted)!
        precondition(value.message.contains("last action") == acted)
        if !acted { precondition(value == expected) }
        SessionLimit.save(value,in:store,now:now)
        precondition(SessionLimit.recent(in:store,now:now.addingTimeInterval(90)) == value)
        precondition(SessionLimit.recent(in:store,now:now.addingTimeInterval(3600)) == nil)
        precondition(SessionLimit.recent(in:store,now:now.addingTimeInterval(-1)) == nil)
        SessionLimit.save(nil,in:store)
        precondition(SessionLimit.recent(in:store) == nil)
    }
}
precondition(SessionLimit.classify(service:nil,answerStatus:429,acted:false) == .rate)
for status in [401,403,404,500] {
    precondition(SessionLimit.classify(service:nil,answerStatus:status,acted:false) == nil)
}
precondition(SessionLimit.classify(service:"other",answerStatus:nil,acted:false) == nil)
print("Session limits passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SessionLimit.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
