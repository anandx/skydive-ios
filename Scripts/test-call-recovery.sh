#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/Checks.swift" <<'SWIFT'
import Foundation

@main struct Checks {
    @MainActor static func main() async throws {
        var state = CallRecovery()
        let transient = ["error":["code":"server_error"]]
        precondition(!state.recover(transient, checkingSafety:false))
        state.accepted = true
        precondition(!state.recover(transient, checkingSafety:true))
        for fatal in ["invalid_session","insufficient_quota","usage_limit_reached","authentication_error",
                      "invalid_event","session_expired","client_upgrade_required","unknown","safety_blocked"] {
            precondition(!state.recover(["error":["code":fatal,"type":"server_error"]],checkingSafety:false))
        }
        precondition(!state.recover([:],checkingSafety:false))
        precondition(state.recover(["code":"rate_limit_exceeded"],checkingSafety:false))
        state.actionSucceeded()
        for _ in 1...11 { precondition(state.recover(transient,checkingSafety:false)) }
        precondition(!state.recover(transient,checkingSafety:false))

        var times = [ContinuousClock.Instant]()
        var ids = [Int]()
        var sizes = [Int]()
        let replies = CommandReplies(send:{ part in
            times.append(.now)
            sizes.append(part.count)
            ids += part.map { $0["command_id"] as! Int }
            return true
        },failed:{ fatalError() })
        for i in 0..<35 { replies.append(["command_id":i]) }
        for _ in 0..<100 where ids.count < 35 { try await Task.sleep(for:.milliseconds(5)) }
        precondition(ids == Array(0..<35) && sizes == [16,16,3])
        for (a,b) in zip(times,times.dropFirst()) { precondition(b-a >= .milliseconds(25)) }
        replies.append(["command_id":35])
        replies.cancel()
        try await Task.sleep(for:.milliseconds(40))
        precondition(ids.count == 35)
        var failures = 0
        let broken = CommandReplies(send:{ _ in false },failed:{ failures += 1 })
        broken.append([:])
        broken.append([:],afterFrame:true)
        try await Task.sleep(for:.milliseconds(30))
        broken.releaseReceipts()
        try await Task.sleep(for:.milliseconds(30))
        precondition(failures == 1)
        let full = CommandReplies(send:{ _ in fatalError("Overflow sent a partial reply") },
                                  failed:{ failures += 1 })
        for _ in 0...1024 { full.append([:]) }
        precondition(failures == 2)
        // When a later action is slow, the first receipt must already be on its way.
        var early = [Int]()
        let live = CommandReplies(send:{ early += $0.map { $0["id"] as! Int }; return true },
                                  failed:{ fatalError() })
        live.append(["id":1])
        for _ in 0..<50 where early.isEmpty { try await Task.sleep(for:.milliseconds(2)) }
        precondition(early == [1])
        live.append(["id":2])
        for _ in 0..<50 where early.count < 2 { try await Task.sleep(for:.milliseconds(2)) }
        precondition(early == [1,2])
        var received = [Int]()
        let stale = CommandReplies(send:{ batch in
            for item in batch {
                let id = item["id"] as! Int
                precondition((item["success"] as! Bool) == (id == 2))
                received.append(id)
            }
            return true
        },failed:{ fatalError() })
        stale.append(["id":1,"success":false],afterFrame:true)
        stale.append(["id":2,"success":true])
        try await Task.sleep(for:.milliseconds(40))
        precondition(received.isEmpty)
        stale.releaseReceipts()
        stale.releaseReceipts()
        for _ in 0..<50 where received.count < 2 { try await Task.sleep(for:.milliseconds(3)) }
        precondition(received == [1,2])
        stale.append(["id":3,"success":false],afterFrame:true)
        for _ in 0..<100 where received.count < 3 { try await Task.sleep(for:.milliseconds(6)) }
        precondition(received == [1,2,3])
        stale.append(["id":4,"success":false],afterFrame:true)
        stale.cancel()
        stale.releaseReceipts()
        try await Task.sleep(for:.milliseconds(400))
        precondition(received == [1,2,3])
        print("Recovery, refusal, safety, pacing, ordering, cancellation and send failure passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/CallRecovery.swift "$tmp/Checks.swift" -o "$tmp/check"
"$tmp/check"
