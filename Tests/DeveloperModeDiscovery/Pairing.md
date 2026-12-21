# Pairing regression checks

Run `swift test --package-path Runtime --filter PhoneProbeCoreTests` for the
clock and state transitions. Simulated elapsed time cannot establish how much
background execution iOS will grant.

## Physical device

Use a test iPhone with Developer Mode enabled, Wi-Fi on, and no competing
VPN. Keep the app detached from the debugger during the Settings handoff.
Do not record codes, passcodes, device names or pairing records.

1. Leave Settings on Privacy & Security → Developer Mode. Start a fresh
   pairing in SkyPhone. Begin timing when the code appears.
2. First wait in SkyPhone, then switch to Settings and complete pairing
   promptly. Repeat with 10, 25, 45 and 60 seconds of foreground delay.
   Use Pair again for each new attempt. Check that saving completes and
   control reaches the ready screen, or record any separate preparation step.
3. Repeat with the delay spent in Settings instead. If iOS ends background
   execution, check for an explanation and Get a new code. Confirm one tap
   begins a fresh attempt, then verify a quick retry works.
4. Switch back and forth during a single attempt. Check that an earlier
   background task cannot cancel a later one. Cancel and restart, then verify
   the previous attempt cannot change the new screen.
5. In Send Feedback, verify that last pairing details are off by default.
   Review the summary locally. No feedback submission is required.

## Analytics

Filter by build and device runtime. For Pairing Progress, order the phase
property by starting, codeShown, peerConnected, saving, saved and ready.
Pairing Failed carries the last phase and a reason. Inspect elapsed_seconds
and backgrounded for failures. Separate cancellation, iOS expiration and
post-save preparation from failed authentication. Count starts separately
from unique installations because a tester can retry.
