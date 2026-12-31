#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp/main.swift" <<'PY'
from pathlib import Path
import sys
src=Path("Examples/CellUseDemo")
analytics=(src/"SkyPhoneAnalytics.swift").read_text()
home=(src/"GlideHome.swift").read_text()
live=(src/"GlideLive.swift").read_text()
assert home.count("live.start(")==2
assert home.count("SkyPhoneAnalytics.SessionAttempt(.standard)")==1
assert home.count("attempt:.init(.cellularResume)")==1
assert home.index("SkyPhoneAnalytics.gate(.start)") < home.index("SkyPhoneAnalytics.SessionAttempt(.standard)") < home.index("model.resumeCellularLink()")
assert "defer { if let exit { attempt.interrupted(startCancellation ?? exit) } }" in home
assert "exit = nil" in home and "exit = .cellularRecovery" in home and "exit = .restoreFailed" in home
assert live.index("let publishingGeneration = generation") < live.index("generation == publishingGeneration") < live.index("source.capturer(") < live.index("sessionAttempt?.framePublished(")
assert live.count("sessionAttempt = attempt")==1
assert "attempt.interrupted(.screenUnavailable)" in live
assert "track(.sessionStarted,attempt:attempt)" in live
def part(a,b):
    return analytics[analytics.index(a):analytics.index(b,analytics.index(a))]
Path(sys.argv[1]).write_text("""
import Foundation
typealias Properties = [String:Any]
@MainActor enum SkyPhoneAnalytics {
    typealias SessionConnection = Int
    static let isConfigured = true
    static let pendingKey = UUID().uuidString
    static var events: [(String,Properties)] = []
    static func send(name:String,properties:Properties,flush:Bool){events.append((name,properties))}
    static func addRequestTiming(_ trace:Int?,to properties:inout Properties){}
""" + part("    enum Event:","    private static let token") + part("    enum Gate:","    static func denialRechecked") + part("    static func track(_","    static func phoneCheck") + part("    static func trackSessionMilestone","    static func phoneRecovery") + part("    private static func send(_","    private static func send(name:") + """
}
typealias A = SkyPhoneAnalytics
defer { UserDefaults.standard.removeObject(forKey:A.pendingKey) }
UserDefaults.standard.set(true,forKey:A.pendingKey)
A.gate(.start)
var first = A.SessionAttempt(.standard)
A.track(.sessionStarted,attempt:first)
A.trackSessionMilestone(.sessionConnected,elapsed:1,attempt:first)
first.framePublished(elapsed:1.2)
first.framePublished(elapsed:1.3)
precondition(A.events.filter{$0.0=="First Live Frame Published"}.count == 1)
precondition(UserDefaults.standard.bool(forKey:A.pendingKey))
A.trackSessionMilestone(.firstPhoneAction,elapsed:2,attempt:first)
A.gate(.start)
let returning = A.SessionAttempt(.standard)
returning.interrupted(.restoreFailed)
let retry = A.SessionAttempt(.cellularResume)
retry.interrupted(.screenUnavailable)
precondition(A.events.filter{$0.0=="Session Start Requested"}.count == 1)
let starts = A.events.filter{$0.0=="Session Start Attempted"}.map{$0.1}
precondition(starts.count==3 && Set(starts.compactMap{$0["attempt_id"] as? String}).count==3)
precondition(starts.compactMap{$0["onboarding_pending"] as? Bool} == [true,false,false])
precondition(starts.compactMap{$0["start_path"] as? String} == ["standard","standard","cellularResume"])
for (i,range) in [1...5,6...7,8...9].enumerated() {
    for j in range {precondition(A.events[j].1["attempt_id"] as? String == starts[i]["attempt_id"] as? String)}
}
precondition(A.events.compactMap{$0.1["start_exit"] as? String} == ["restoreFailed","screenUnavailable"])
print("First start, returning start, cellular resume, interruptions and correlation passed")
""")
PY
swiftc -swift-version 6 "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
