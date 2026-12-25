#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

var events: [String] = []
var attempts: [Int] = []
var steps: [String] = []
var reasons: [String] = []
@MainActor func makeJourney() -> SetupJourney {
    SetupJourney { signal, step, attempt, elapsed in
        events.append(signal.name)
        attempts.append(attempt)
        steps.append(step.rawValue)
        if let reason = signal.reason { reasons.append(reason) }
        precondition(elapsed >= 0)
    }
}

let reconnect = makeJourney()
reconnect.start(returning:true)
reconnect.record(.step(.ready))
reconnect.record(.exited)
precondition(events.isEmpty)

precondition(SetupJourney.ConnectionSource.saved.discoveryFailure == .savedPairingNotFound)
precondition(SetupJourney.ConnectionSource.newPairing.discoveryFailure == .newPairingNotFound)
precondition(SetupJourney.ConnectionSource.preparation.discoveryFailure == .discoveryStalled)
let flow = makeJourney()
flow.start(returning:false)
flow.start(returning:false)
flow.record(.step(.vpn))
flow.record(.step(.connected))
flow.record(.step(.mode))
flow.record(.recovery(.discoveryRetry))
flow.record(.recovery(.macHelp))
flow.record(.step(.continued))
flow.record(.step(.pair))
flow.record(.step(.pairing))
flow.record(.blocked(.advertisingTimeout))
flow.record(.recovery(.pairAgain))
flow.record(.step(.pairing))
flow.record(.step(.approval))
flow.record(.background)
flow.record(.background)
flow.record(.step(.peer))
flow.record(.step(.saved))
flow.record(.step(.finding))
flow.record(.resumed)
flow.record(.resumed)
flow.record(.step(.ready))
flow.record(.step(.ready))
flow.record(.exited)
precondition(events == [
    "Phone Setup Started", "VPN Connection Started", "VPN Connected", "Developer Mode Discovery Started",
    "Setup Recovery", "Setup Recovery", "Developer Mode Continue Tapped", "Pairing Screen Viewed",
    "Pairing Started", "Setup Blocked", "Setup Recovery", "Pairing Started", "Pairing Approval Requested",
    "Setup Backgrounded", "Pairing Peer Connected", "Pairing Saved", "Phone Connection Started",
    "Setup Resumed", "Phone Setup Completed"
])
precondition(reasons == ["discoveryRetry", "macHelp", "advertisingTimeout", "pairAgain"])
precondition(attempts[9] == 1 && attempts.last == 2)
precondition(steps[9] == "Pairing Started")

let dismissed = makeJourney()
dismissed.start(returning:false)
dismissed.record(.step(.pair))
dismissed.record(.exited)
dismissed.record(.exited)
dismissed.record(.step(.ready))
precondition(events.count == 22 && events.last == "Setup Exited")
precondition(steps.last == "Pairing Screen Viewed" && attempts.last == 0)
let recovery = makeJourney()
recovery.start(returning:false)
recovery.record(.step(.pairing))
recovery.record(.step(.approval))
recovery.record(.recovery(.discoveryRetry))
precondition(attempts.last == 1 && steps.last == "Pairing Approval Requested")
recovery.record(.step(.mode))
recovery.record(.background)
recovery.record(.resumed)
recovery.record(.recovery(.discoveryRetry))
recovery.record(.step(.mode))
precondition(steps.last == "Developer Mode Discovery Started")
precondition(attempts.last == 1 && reasons.last == "discoveryRetry")
recovery.record(.recovery(.pairingRetryRequested))
recovery.record(.step(.pairing))
recovery.record(.step(.approval))
precondition(attempts.last == 2)
precondition(reasons.suffix(2) == ["discoveryRetry", "pairingRetryRequested"])
recovery.record(.recovery(.discoveryHelpExpanded))
recovery.record(.recovery(.discoveryRetry))
recovery.record(.recovery(.pairingModeMissing))
precondition(reasons.suffix(3) == ["discoveryHelpExpanded", "discoveryRetry", "pairingModeMissing"])
precondition(events.suffix(3).allSatisfy { $0 == "Setup Recovery" })
// A single round trip may just be someone checking the instructions.
var delayed = SetupJourney.Handoff()
for _ in 1...3 {
    precondition(delayed.leave(waitingForPeer:true) == .leftForApproval)
    precondition(delayed.resume(waitingForPeer:true, reachedPeer:false, expired:false) == .returnedBeforePeer)
    precondition(delayed.resume(waitingForPeer:true, reachedPeer:false, expired:false) == nil)
    precondition(delayed.offerHelp)
}
precondition(delayed.leave(waitingForPeer:true) == .leftForApproval)
precondition(delayed.resume(waitingForPeer:false, reachedPeer:true, expired:false) == .returnedAfterPeer)
precondition(!delayed.offerHelp)
precondition(!SetupJourney.Handoff().offerHelp)
var early = SetupJourney.Handoff()
precondition(early.leave(waitingForPeer:false, starting:true) == .leftBeforeAdvertising)
precondition(early.leave(waitingForPeer:true) == nil)
precondition(early.resume(waitingForPeer:true, reachedPeer:false, expired:false) == .returnedBeforePeer)
precondition(early.offerHelp)
precondition(early.leave(waitingForPeer:true) == .leftForApproval)
precondition(early.resume(waitingForPeer:false, reachedPeer:true, expired:false) == .returnedAfterPeer)
precondition(!early.offerHelp)
var handoff = SetupJourney.Handoff()
precondition(handoff.leave(waitingForPeer:false) == nil)
precondition(handoff.resume(waitingForPeer:true, reachedPeer:false, expired:false) == nil)
precondition(!handoff.offerHelp)
precondition(handoff.leave(waitingForPeer:true) == .leftForApproval)
precondition(handoff.leave(waitingForPeer:true) == nil)
precondition(handoff.resume(waitingForPeer:true, reachedPeer:false, expired:false) == .returnedBeforePeer)
precondition(handoff.resume(waitingForPeer:true, reachedPeer:false, expired:false) == nil)
precondition(handoff.offerHelp)
precondition(handoff.leave(waitingForPeer:true) == .leftForApproval)
precondition(handoff.resume(waitingForPeer:false, reachedPeer:true, expired:false) == .returnedAfterPeer)
precondition(!handoff.offerHelp)
precondition(handoff.leave(waitingForPeer:true) == .leftForApproval)
precondition(handoff.resume(waitingForPeer:false, reachedPeer:false, expired:true) == .returnedExpired)
precondition(!handoff.offerHelp)
precondition(handoff.leave(waitingForPeer:true) == .leftForApproval)
precondition(handoff.resume(waitingForPeer:false, reachedPeer:false, expired:false) == .returnedEnded)
precondition(!handoff.offerHelp)
recovery.record(.handoff(.leftForApproval))
recovery.record(.handoff(.returnedBeforePeer))
precondition(events.suffix(2) == ["Pairing Handoff", "Pairing Handoff"])
precondition(reasons.suffix(2) == ["leftForApproval", "returnedBeforePeer"])
precondition(steps.last == "Pairing Approval Requested" && attempts.last == 2)
for outcome in [SetupJourney.Execution.granted, .fallback, .expired] {
    recovery.record(.execution(outcome))
    precondition(events.last == "Pairing Background Work" && reasons.last == outcome.rawValue)
    precondition(steps.last == "Pairing Approval Requested" && attempts.last == 2)
}
let support = makeJourney()
support.start(returning:true)
let guide = "https://skyphone.anandxyz.chatgpt.site/troubleshooting.html"
precondition(SetupJourney.troubleshootingGuide.absoluteString == guide)
precondition(support.troubleshootingURL == nil)
let links: [(SetupJourney.Reason, String)] = [
    (.vpnFailed, "vpn-01"), (.networkUnavailable, "net-01"), (.localNetworkDenied, "net-02"),
    (.developerModeDisabled, "dev-01"), (.pairingTimeout, "pair-01"), (.pairingRejected, "pair-02"),
    (.savedPairingNotFound, "find-01"), (.secureConnectionFailed, "link-01"), (.busy, "phone-01"),
    (.downloadFailed, "prep-01"), (.firstFrameStalled, "ctrl-01")
]
let prior = events.count
for (reason, anchor) in links {
    support.record(.blocked(reason))
    precondition(support.troubleshootingURL?.absoluteString == guide + "#" + anchor)
}
support.record(.blocked(.vpnFailed))
precondition(support.supportID == "VPN-01")
support.record(.step(.vpn))
precondition(support.supportID == nil && support.troubleshootingURL == nil)
support.record(.blocked(.localNetworkDenied))
precondition(support.supportID == "NET-02" && events.count == prior)
precondition(SetupJourney.reference(.pairingTimeout) != SetupJourney.reference(.secureConnectionFailed))
// A hint does not block the VPN step or alter the setup progress.
let advisory = makeJourney()
advisory.start(returning:false)
advisory.record(.wifi(.unavailable))
advisory.record(.step(.vpn))
advisory.record(.step(.connected))
precondition(events.suffix(3) == ["Setup Wi-Fi Path","VPN Connection Started","VPN Connected"])
precondition(reasons.last == "unavailable" && advisory.supportID == nil)
var wifi = SetupJourney.WiFiRecovery()
precondition(wifi.verificationHint.title == "Check Wi-Fi")
wifi.path = .unavailable
precondition(wifi.verificationHint.title == "Join a Wi-Fi network")
precondition(wifi.verificationHint.detail.contains("Settings → Wi-Fi"))
precondition(!wifi.shouldRetry(failedDiscovery:false, canResume:true))
wifi.path = .available
precondition(wifi.verificationHint.detail.contains("tap Try again"))
precondition(!wifi.shouldRetry(failedDiscovery:false, canResume:true))
wifi.path = .unknown
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
wifi.path = .available
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
wifi.path = .unavailable
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
// Leaving the failed discovery screen disarms any pending retry.
precondition(!wifi.shouldRetry(failedDiscovery:false, canResume:true))
wifi.path = .available
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
wifi.path = .unavailable
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
wifi.path = .available
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:false))
precondition(wifi.shouldRetry(failedDiscovery:true, canResume:true))
advisory.record(.recovery(.wifiRestored))
precondition(reasons.last == "wifiRestored" && events.last == "Setup Recovery")
wifi.path = .unavailable
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
wifi.path = .available
precondition(!wifi.shouldRetry(failedDiscovery:true, canResume:true))
typealias Phase = SetupJourney.StartupPhase
precondition(Phase(rawValue:"private device name") == nil)
precondition(Phase(rawValue:"openingTunnel")?.guidance.contains("secure connection") == true)
precondition(Phase(rawValue:"discoveringServices")?.guidance.contains("developer services") == true)
precondition(Phase(rawValue:"startingDisplay")?.guidance.contains("first image") == true)
for phase in Phase.allCases {
    precondition(!phase.guidance.contains("SkyPhone connected") && phase.guidance.contains("pairing is saved"))
}
print("Setup analytics checks passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SetupJourney.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
