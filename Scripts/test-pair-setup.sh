#!/bin/bash
# Exercise the pinned Swift wire sanitizer and error type with no device state.
set -euo pipefail
cd "$(dirname "$0")/.."
transport=.build/devicehub/Packages/DeviceHubKit/Sources/DeviceHubTransport
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
    echo 'import Foundation'
    sed -n '/^public struct NativeSessionFailure:/,/^}/p' "$transport/NativeSessionBoundary.swift"
    sed -n '/^public struct PairSetupFailure:/,/^}/p' "$transport/PairingOperation.swift"
    cat <<'SWIFT'
for stage in ["pair_setup", "pair_setup_sent", "pair_setup_received", "pair_setup_identity", "pair_setup_saving"] {
    for reason in ["auth","closed","socket","response","peer","storage","timeout","failed"] {
        let wire = NativeSessionFailure(code:"pair_setup_" + reason, stage:stage, retryable:false)
        let detail = PairSetupFailure(wire)
        precondition(detail?.reason.rawValue == reason && detail?.stage.rawValue == stage)
    }
}
for (code, stage) in [("pair_setup_private", "pair_setup_sent"), ("pair_setup_auth", "private"),
                      ("pair_verify_failed", "pair_verify"), ("pair_setup_timeout", "pair_verify")] {
    precondition(PairSetupFailure(NativeSessionFailure(code:code, stage:stage, retryable:false)) == nil)
}
precondition(PairSetupFailure.incomplete.reason == .incomplete)
print("Pair setup categories and unknown-value filtering passed")
SWIFT
} > "$tmp/main.swift"
swift "$tmp/main.swift"
