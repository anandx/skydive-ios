# First-run analytics

The Product Overview board uses seven-day unique-installation funnels. Recent cohorts have incomplete windows. Earlier builds only have App Opened, Phone Setup Completed and the session events. Compare first-open builds with similar observation time.

- **01 · Sign-in** follows Onboarding Started → Sign In Started → Sign In Completed → Phone Setup Started → Phone Setup Completed. Onboarding Started is recorded once on first observed launch without a previous connection. Restored credentials can bypass sign-in. The sign-in method is browser or code.
- **02 · Discovery** follows Phone Setup Started → VPN Connection Started → VPN Connected → Developer Mode Discovery Started → Developer Mode Continue Tapped → Pairing Screen Viewed. Discovery Visible means a local Bonjour observation. Continue is a user action and does not prove the OS setting changed. Saved devices can skip pairing.
- **03 · Pairing** follows Pairing Screen Viewed → Pairing Started → Pairing Code Issued → Pairing Peer Connected → Pairing Saved → Phone Connection Started → Phone Setup Completed. Peer connection is inferred from a repeated challenge. Ready means the phone can stream. A saved record alone is insufficient.
- **04–06 · Diagnostics** count distinct installations by Setup Blocked.setup_reason, Setup Exited.setup_step and Setup Recovery.setup_reason. Failures may recover and one installation may appear in multiple categories. Mac help means instructions opened. Closing the sheet before Ready is an exit. A Settings visit is background/resume. An app killed by iOS may have no exit event.
- **Activation** continues through Sharing Prompt Viewed, Sharing Accepted, Session Start Requested, Live Session Started, Microphone Permission Requested, Microphone Allowed, Live Session Connected and First Phone Action Accepted. Permission requests include checks of prior grants. Sign-in, sharing, restore and microphone issues also feed Setup Blocked. Gate tracking ends at the first accepted action.

Setup events carry the latest milestone, seconds since sheet entry and the pairing attempt number within this presentation. A seven-day funnel can span retries. Use event timelines to inspect ordering. No codes, device names, account identifiers or free-form failure messages are added. Run Scripts/test-setup-analytics.sh to check event order without contacting Mixpanel.

## Skydive availability

After a successful ChatGPT login, SkyPhone checks account availability before phone setup using the read-only [Freefall account probe](https://github.com/colonelpanic8/freefall/blob/main/src/protocol.rs). No live session starts. Only an explicit boolean in a successful response counts. Unavailable accounts can switch or recheck. Network errors and ambiguous responses allow retry or explicit continuation. The live session remains authoritative.

In Mixpanel, use Sign In Completed → Skydive Access Checked filtered to `access_result=available` → Phone Setup Started. For build comparisons starting after the check, attribute the first step to the build of Skydive Access Checked with that same filter. Break down all checks by `access_result` (available, unavailable, unknown) and `check_source` (browser, code, restored, retry). Use only browser and code for immediate post-login results. Checks include returning sign-ins, while Sign In Completed only covers pending onboarding. Count installations separately from attempts. No prior builds can be backfilled.

### Session refusals and recovery in 107

For Live Session Ended with failure stage `sessionAnswer` and HTTP status 403, `session_403_code` records a fixed allowlist of error categories. Missing codes are `missing` and unfamiliar strings are `other`. No free-form error message or raw response is sent. A refusal alone does not establish whether the account is ineligible.

Build 109 adds `after_session_403` to **Skydive Access Checked** for checks made while an ambiguous session refusal requires verification. Both access events include `access_failure` only for an unknown result. Values are timeout, offline, network, unauthorized, forbidden, forbiddenHTML, rateLimited, server, redirect, badRequest (400), notFound (404), conflict (409), unprocessable (422), otherHTTP, html, malformed or invalidResponse. These describe the read-only check. They cannot establish entitlement or the cause of an earlier session failure. A failed recheck never starts sharing or clears the session gate.

For saved denials, **Check access again** emits **Session Access Rechecked** with `recheck_result` of `available`, `unavailable`, `unknown` or `saveFailed`. Only `available` unlocks a manual start. The check itself never starts sharing. Count a recovery only after a subsequent Live Session Connected, and track First Phone Action Accepted separately. Keep these checks separate from post-login availability.

## Diagnosing an incomplete setup

Pairing Progress and Pairing Failed keep the original phase, foreground state and attempt duration. Once a record is saved, a failed connection or missing image generates Post Pairing Blocked instead of Pairing Failed. A missing image is a prompt to prepare the phone, not a failed download. Check subsequent preparation events, Setup Blocked and Phone Setup Completed before counting abandonment.

Preparation reports the latest stage observed by the app. Rapid intermediate stages can be skipped between polls. The stage localizes an interruption but cannot prove a specific network, hardware or OS cause. The setup report preview includes up to 60 recent timed events for this sheet and the most recent pairing summary. Testers can send it without a note, or close without sending. VPN status is sampled at preview time. Local Network access is unknown unless the app observed a denial.

Build 99 splits Phone Check into discovery, connection, first frame, fresh frame, touch readiness and final control checks. A discovery timeout before connecting reports savedPairingNotFound for a reused record, newPairingNotFound immediately after a new code, or discoveryStalled during preparation. These labels describe what the app observed. A saved record can outlive the phone’s trust or the app installation. If the user removed SkyPhone in Developer Mode, use Pair again. Try again reuses the record. Do not classify an unknown nearby Bonjour announcement as proof that the selected phone rejected its pairing.

## Build 100

Each new expansion of “Developer Mode not showing?” triggers discovery and records Setup Recovery with `setup_reason=discoveryHelpExpanded`. Collapsing is silent. Only the explicit retry button uses `discoveryRetry`. “Developer Mode missing?” during pairing uses `pairingModeMissing`. Older builds grouped these recovery paths under `discoveryRetry`. If there was an active challenge, the old host ends with `developerModeRetry` instead of `cancelled`. Count this as recovery in progress. The user requests a replacement with Get a new code (`newCodeRequested`). A background expiration or timeout also waits for that tap. Count a later save as recovery. The explicit Restart pairing button still ends the current attempt.

From build 116, Live Session Ended with `end_reason=serviceError` includes `service_error_code` from a fixed list or `unclassified`. Count `rate_limit_exceeded` and `rate_limit_error` separately from usage limits. This describes the terminal realtime event only. Recovered events are excluded. For session-start HTTP 429 use `failure_stage=sessionAnswer` and `http_status=429`. Neither signal identifies the allowance or reset time.

For Live Session Ended with `end_reason=connectionFailed`, group by `failure_stage` first. Inspect `http_status` for the last authentication or realtime response, `url_error_code` for URL loading failures, `audio_error_code` for audio session OSStatus, and `ice_state` and `channel_state` for WebRTC enum values captured before closing the peer. Fields without measurements are omitted. An HTTP success followed by a channelOpen failure means the command channel failed to open. No response body, SDP, URL, pairing code or error description is sent.

SkyPhone checks whether chatgpt.com responds during local VPN setup using unauthenticated HEAD requests. A network failure after a successful baseline flags a possible VPN conflict. The flag cannot identify another VPN or establish causality. A false value also covers unavailable baselines. The check never gates a session.

Developer Image Download Attempt Failed records file, mirror, attempt, duration_ms, a sanitized error category and optional http_status per failed request. The other mirror can still succeed. Per mirror, the manifest has 15 seconds, small metadata files 6 seconds each, and the disk image 60 seconds. Preparation gets 240 seconds in the native layer and 270 seconds in Swift. Ordinary reconnect deadlines are unchanged.

## Phone discovery recovery

Ordinary checks have a 10-second total budget. Discovery gets up to five seconds, with one fresh Bonjour client after two seconds or an early browser exit. Connection uses the remaining time. Explicit image preparation retains 25 seconds for discovery and 270 seconds for preparation.

Phone Discovery Result includes routeRenewed when SkyPhone has restarted its own stalled VPN, and routeRecovered only when that attempt reaches a usable screen. Up to two renewals share the original ten-second check deadline. A shared VPN is never restarted. These outcomes contain no interface or provider identifiers.

Phone Discovery Result records restart, rediscovered (connection requested after restart), or a terminal diagnosis in outcome. It includes a restarted flag and no device identity. Count Phone Setup Completed and First Phone Action Accepted separately. A discovery timeout alone does not establish that a saved pairing was removed.

## Pairing handoff in build 112

On the PIN-free flow, compare Pairing Started → Pairing Approval Requested → Pairing Peer Connected per setup attempt. Pairing Handoff records `leftBeforeAdvertising` if the scene backgrounds during startup and `leftForApproval` while awaiting approval. Neither proves the destination was Settings. A `returnedBeforePeer` keeps the listener active. From build 120, Restart pairing is in Pairing help on the first return. After a second return without a peer it moves to a visible button. Only an explicit restart records Setup Recovery `restartPairing` and replaces the listener. Check whether a peer arrived later on the original attempt before counting a failure.

A device lock that interrupts the wait before contact records Pairing Failed and Setup Blocked with `deviceLocked`. The explicit Retry pairing action records `pairingRetryRequested`. This replaces a generic cancellation in that case. Compare saves and Ready after retry separately.

## Pairing handoff in build 105

For first-run setup, filter **Pairing Handoff** by `setup_reason`. Each background trip that begins with a visible unexpired code before contact emits `leftWithCode`. The first active callback for that trip records one observed outcome.

- `returnedBeforePeer` means SkyPhone was still waiting. It keeps the code and suggests reopening Developer Mode.
- `returnedAfterPeer` means the attempt advanced to peer contact or beyond. Check subsequent save and Ready events separately.
- `returnedExpired` means the attempt timed out or lost background time before observed contact.
- `returnedEnded` means the challenge was otherwise no longer active.

Count distinct installations, then inspect repeat trips by pairing attempt. Backgrounding alone cannot identify the destination app. A missing return can also mean setup finished in the background, the sheet closed, or the app was suspended. A peer can connect after the active callback. Count eventual recovery using Peer Connected, Saved and Ready.

## Pairing background work

For first-run pairing, group **Pairing Background Work** by `setup_reason` and pairing attempt. `granted` means iOS delivered the continued task. `fallback` means registration or submission failed or the app was already in the background (inactive also counted in 106). The normal short background task also covers pending requests. Absence of a grant alone does not prove denial. `expired` includes system expiration and cancellation from the system progress UI. No code, peer name or identifier is included.

In 107 the user still starts pairing in the foreground. SkyPhone requests continued processing on the first transition to inactive during that attempt, which can also be a system interruption. In 106 it requested the task at pairing start. Compare code to background and background to expiry separately. The grant can now come after the code. Count attempts that never leave the app separately. A refused short lease at background entry is reported as `backgroundDenied`, distinct from expiration after a grant.

Compare code to peer and code to saved by distinct installation, with equivalent follow-up. Split by time away and check for success on a later attempt. The 150-second waiting deadline only applies after a grant. The system may end execution earlier. Discovery-only checks never request continued processing.

For a device check, open Developer Mode, return to SkyPhone, start pairing and go back to Settings. Wait 30, 60, 90 or 120 seconds before selecting the host on separate runs. Record elapsed time from background to peer and verify the original code leads to a saved pairing. Check the grant, expiration and fallback signals independently. Use the phone directly for any unlock prompts. Never record codes or passcodes.

In 109, the first departure with a code requests continued processing at UIKit resign-active, with the SwiftUI inactive transition as a fallback. An interruption before the code leaves this request available. A code arriving in the background uses the ordinary lease until the next foreground handoff. No extra allowance is guaranteed.

Group Pairing Failed events by `pair_background_source` and reason. `shortLease` means the ordinary lease was active at sampling, `continued` means a continued task had been delivered, `denied` means no ordinary lease was available at background entry and no continued task had been delivered, and `none` means neither grant was observed at sampling. A `backgroundExpired` outcome during saving now checks for a saved record on retry. An app cancellation takes precedence over callbacks that arrive after cancellation. iOS does not distinguish user cancellation of system progress from system expiration on the continued task's expiration callback.

Build 109 adds `realtime_request_ms` and `realtime_request_count` on Live Session Connected and on connection failures when a request ran. Duration covers the final realtime POST, excluding authentication and WebRTC setup. A second POST is possible only after HTTP 401 and token refresh. Timeouts do not replay the offer. Compare successful answers beyond 24 seconds with failures at the new 40-second request timeout. The URL loading timeout measures inactivity, not a total session deadline.

For build 109 onward, Pairing Failed with reason `cancelled` includes
`pair_cancel_source`. The first terminal event wins. `restart` records the
explicit Restart pairing action and `setupClosed` records closing active pairing.
`cleanup` and `taskCancelled` identify code paths and do not establish user intent.
A restart can lead to a later save on the same installation.

## Pairing progress after 108

The continued pairing task reports waiting time as progress. In 106 and 108 it stayed at one step while the user typed the code, and 58% of expired grants ended 30 to 40 seconds after the grant. Moving the request in 107 did not change the share of grants that expired (112 of 333 on 106, 107 of 303 on 108). Compare `granted` to `expired` time. Device checks must stay in Settings for at least 60 seconds after the grant, since a 25-second check ends before the stall.

A wrong six-digit code reports `incorrectCode`. Earlier builds counted it as `pairingRejected` with `pair_setup_stage=pair_setup_received` and `pair_setup_reason=auth`. Add the two when comparing builds.

## 110 setup-first measurement

Compare same-build distinct installations starting at Phone Setup Started, then Ready and First Phone Action Accepted within 10 minutes and 60 minutes. Allow sign-in on either side of Ready. Keep App Opened as a second denominator so users who leave before setup are counted. Compare first-time installs separately from upgrades and retries. Do not require a pairing code (109) or an approval request (110) in the common funnel.

For pairing specifically use Pairing Started → Pairing Peer Connected → Pairing Saved → Phone Setup Completed. Split pre-peer expiry from post-save verification failures. Phone VPN Route reports only existing_route (true means the local round-trip check succeeded). Local Tap Check records started, verified, interrupted or failed. A verified in-app tap is not a live phone action.

Phone VPN Choice records outcome (shown, keep, switch) when a possible tunnel conflict requires a decision. Dismissal counts as keep. A switch is consent for one attempt. The inline prompt adds `vpn_source` (`setup` including reconnect, `tap` for the local test, or `session` for session start). Earlier builds omit it. Count repeat setup prompts separately from later checks. A second shown event alone does not establish a failed switch. Use Phone VPN Route and subsequent setup events to measure success. No provider names, interface details or IP addresses are included.

Support references on Setup Blocked and the feedback screen
- VPN-01 covers VPN startup. Check consent and whether another VPN is required.
- NET-01 and NET-02 cover network availability and Local Network permission respectively.
- DEV-01 covers Developer Mode discovery.
- PAIR-01 covers timing or background availability. PAIR-02 covers rejected or invalid pairing.
- FIND-01 covers discovery after pairing. LINK-01 covers secure connection or transport.
- PHONE-01 covers a locked or busy phone. PREP-01 covers developer image preparation. CTRL-01 covers frames or controls.

Use setup_reason and setup_step for detail. Do not request private credentials, codes or device addresses.

### Build 111 Wi-Fi observation

For a first setup without an already connected route, `Setup Wi-Fi Path` records
`setup_reason` as `available`, `unavailable`, or `unknown` before VPN connection.
An unavailable Wi-Fi path is advisory. Follow these installations through VPN
Connected, Pairing Saved and Phone Setup Completed to measure actual outcomes.
`Setup Recovery` with `wifiRestored` marks a single automatic discovery retry
after Wi-Fi returns and the setup screen is active. No SSID or addresses are
collected. Build 110's pre-VPN `networkUnavailable` blocker is retired.

When first setup needs to replace a detected VPN, Connect and continue downloads
and verifies missing developer-image files before switching. A failed download
requires an explicit retry or a choice to switch and download later. `Developer Image Prefetch`
records only `outcome` (started, verified, failed). These are pre-switch downloads,
not evidence that the image was mounted or phone control is ready. Keeping the
VPN or closing the sheet does not authorize a switch. Previously cached files
are verified again before use. Preparing the phone still requires separate
consent. The native downloader retains both sources for missing files.

When Pair Verify reports repeated transient transport failures and restarting the VPN is unsafe or unavailable, Phone Discovery Result records `browserRetryPending` while allowing 800 ms for the existing browser to recover. A late success or rejection cancels the pending restart. `browserRetry` marks the single additional discovery restart on the same route and `browserRetryReady` marks subsequent screen readiness. The original ten-second deadline applies. These events do not identify a VPN provider or prove a VPN failure.

Phone VPN Reachability records a completed connectivity check after starting a new SkyPhone tunnel. A reused route does not trigger a new switch check. The only event-specific properties are `before`, `after` (reachable, unreachable or unknown), and `recheck` (true on manual or foreground retry). A missing or late baseline is unknown. A post-switch network failure receives one delayed retry. A response, including HTTP 403, means the host responded. It does not establish access or session availability. Only a reachable to unreachable transition suggests a possible VPN conflict. Compare subsequent checks, setup completion and first actions separately. Cancelled checks and stale results are discarded.

## All session starts from build 119

Use **Session Start Attempted** for first-time and returning users. The standard path begins after any guide or notification decision and before restoring phone control. An explicit start after cellular recovery is a separate attempt with `start_path=cellularResume`. Offline checks, automatic redials and local recovery do not start new attempts. Session Start Requested retains its onboarding scope.

Hold `attempt_id` constant through Live Session Started, Live Session Connected, First Live Frame Published, First Phone Action Accepted and Live Session Ended. First Live Frame Published marks the first local WebRTC submission for the attempt, including across redials. It does not confirm remote receipt. Count attempts when measuring retries. The random ID is scoped to a single start and is never saved as account or device identity. Segment by `onboarding_pending` or `start_path`. Session Start Interrupted records a pre-live exit in `start_exit` (userCancelled, backgrounded, vpnDismissed, inactiveTimeout, eligibilityChanged, restoreInterrupted, restoreFailed, cellularRecovery or screenUnavailable). Only userCancelled identifies the explicit restore Cancel button. Earlier builds grouped several outcomes under cancelled. A missing outcome can reflect app termination or incomplete follow-up. Check failure_stage and http_status on Live Session Ended for service failures.
