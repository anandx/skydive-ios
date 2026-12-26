#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
let picker = LivePhoneRecovery.pickerReturn
precondition(picker(true,true,0) == .proceed)
precondition(picker(true,false,1.99) == .wait)
precondition(picker(true,true,1.99) == .proceed)
precondition(picker(true,false,2) == .lost)
precondition(picker(false,true,0) == .lost)
var phone = LivePhoneRecovery()
@MainActor func tick(_ time: Double, allowed: Bool = true, busy: Bool = false, retry: Bool = true,
          connected: Bool = false, reachable: Bool = true) -> LivePhoneRecovery.Step {
    phone.step(now:time, authorized:allowed, busy:busy, retryable:retry,
               connected:connected, reachable:reachable)
}
precondition(tick(0) == .end)
phone.begin(now:1)
precondition(tick(1, connected:true) == .end) // unrelated replacement
precondition(tick(1, retry:false) == .end)    // rejection
precondition(tick(1, busy:true) == .wait)     // old teardown
precondition(tick(2, reachable:false) == .wait)
precondition(tick(3) == .connect)
precondition(tick(3.1, busy:true) == .wait)
precondition(tick(3.2, allowed:false, busy:true) == .end)
precondition(tick(3.3, retry:false) == .end)
precondition(tick(3.5) == .wait)
precondition(tick(4) == .connect)
precondition(tick(5) == .end)
precondition(tick(5, connected:true) == .adopt)
precondition(tick(6, allowed:false, connected:true) == .end)
precondition(tick(16, busy:true) == .end)
precondition(tick(16, connected:true) == .end)
precondition(phone.accepted(arrival:5,now:6) == nil)
precondition(phone.published(at:7) == 6)
precondition(phone.published(at:8) == nil)
precondition(phone.accepted(arrival:6,now:9) == nil)
precondition(phone.accepted(arrival:8,now:10) == 3)
precondition(phone.accepted(arrival:9,now:11) == nil)
phone.begin(now:12)
var lost = LivePhoneRecovery()
lost.begin(now:0)
@MainActor func route(_ now: Double, _ down: Bool) -> LivePhoneRecovery.Step {
    lost.step(now:now,authorized:true,busy:false,retryable:true,connected:false,reachable:true,routeDisconnected:down)
}
precondition(route(0,true) == .wait)
precondition(route(1.9,false) == .connect)
precondition(route(2,true) == .wait)
precondition(route(3.9,true) == .wait)
precondition(route(4,true) == .end)
precondition(lost.attempts == 1)
precondition(tick(12) == .end) // no reset on an intermittent success
print("PASS: phone retry eligibility, teardown, backoff, deadline, revocation, frame and action milestones")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/LivePhoneRecovery.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
