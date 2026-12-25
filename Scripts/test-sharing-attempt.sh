#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
@MainActor final class GlideAccount { func usage() async -> AccountUsage? { nil } }
var startup = SharingAttempt(now: 0)
precondition(startup.startup(now: 180, active: true, backgrounded: false, capturing: false) == .finish(.sharingPickerTimeout))
precondition(startup.select(now: 1) && startup.start())
precondition(startup.startup(now: 2, active: false, backgrounded: true, capturing: true) == .finish(.sharingBackgrounded))
precondition(GlideReport.End.sharingBackgrounded.sharingMessage.contains("Tap Start sharing"))
precondition(startup.startup(now: 2, active: false, backgrounded: false, capturing: true) == .wait)
precondition(startup.observe(complete: false, at: 3) == .waiting)
precondition(startup.startup(now: 21, active: true, backgrounded: false, capturing: true) == .finish(.sharingFirstFrameTimeout))
precondition(startup.observe(complete: true, at: 4) == .complete)
precondition(startup.startup(now: 5, active: false, backgrounded: false, capturing: true) == .wait)
precondition(startup.startup(now: 21, active: false, backgrounded: false, capturing: true) == .finish(.sharingPanelTimeout))
precondition(startup.startup(now: 6, active: true, backgrounded: false, capturing: true) == .connect)
precondition(startup.end())
precondition(startup.startup(now: 7, active: true, backgrounded: false, capturing: true) != .connect)
let reasons: [GlideReport.End] = [.sharingCancelled, .sharingStopped, .sharingBackgrounded, .sharingFirstFrameTimeout, .sharingPanelTimeout, .sharingPickerTimeout, .sharingUnavailable, .sharingInterrupted, .stopped]
precondition(Set(reasons.map { $0.rawValue }).count == reasons.count)
for reason in reasons {
    let data = try JSONEncoder().encode(reason)
    let saved = try JSONDecoder().decode(GlideReport.End.self, from: data)
    precondition(saved == reason)
}
var pending = SharingMailbox<Int>()
let now = Date()
precondition(pending.offer(0, at: now))
for i in 1...10000 { precondition(!pending.offer(i, at: now)) }
precondition(pending.take().frame?.0 == 10000)
precondition(pending.offer(1, at: now))
precondition(!pending.offer(nil, at: now))
precondition(!pending.offer(2, at: now.addingTimeInterval(1)))
let batch = pending.take()
precondition(batch.gap == now && batch.frame?.0 == 2)
precondition(pending.offer(3, at: now))
precondition(!pending.offer(nil, at: now, stopped: true))
precondition(!pending.offer(4, at: now))
let end = pending.take()
precondition(end.stopped && end.frame == nil && !pending.offer(5, at: now))
var cancelled = SharingAttempt(now: 0)
precondition(cancelled.expired(now: 180))
precondition(cancelled.end())
precondition(!cancelled.select(now: 181))
for stopBeforeStart in [true, false] {
    var attempt = SharingAttempt(now: 0)
    precondition(attempt.select(now: 4))
    precondition(!attempt.select(now: 5))
    precondition(attempt.expired(now: 24))
    if !stopBeforeStart {
        precondition(attempt.start())
        precondition(!attempt.ready(active: true, capturing: true))
        precondition(attempt.observe(complete:true,at:6) == .complete)
        precondition(attempt.ready(active:true,capturing:true))
        precondition(attempt.observe(complete:false,at:8) == .interrupted)
        precondition(attempt.observe(complete:true,at:7) == .ignored)
        precondition(attempt.observe(complete:false,at:9) == .waiting)
        precondition(!attempt.ready(active:true,capturing:true))
        precondition(attempt.observe(complete:true,at:10) == .complete)
        precondition(attempt.ready(active:true,capturing:true))
        precondition(attempt.observe(complete:false,at:11) == .interrupted)
        precondition(!attempt.ready(active:true,capturing:true))
    }
    precondition(attempt.end())
    precondition(!attempt.end())
    precondition(!attempt.start())
    precondition(!attempt.select(now: 30))
    precondition(attempt.observe(complete:true,at:35) == .ignored)
    precondition(!attempt.ready(active:true,capturing:true))
    var next = SharingAttempt(now: 30)
    precondition(next.select(now: 31))
    precondition(next.observe(complete:true,at:32) == .complete)
    precondition(next.start())
    precondition(!next.ready(active:false,capturing:true))
    precondition(!next.ready(active:true,capturing:false))
    precondition(next.ready(active:true,capturing:true))
}
print("Picker cancellation, repeat selection, stop, timeouts, late events, readiness and explicit restart passed")
SWIFT
xcrun swiftc -swift-version 6 Examples/CellUseDemo/{SharingAttempt,GlideDiagnostics,AccountUsage}.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
