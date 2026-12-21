# First-run analytics

The Product Overview board uses seven-day unique-installation funnels. Recent cohorts have incomplete windows. Earlier builds only have App Opened, Phone Setup Completed and the session events. Compare first-open builds with similar observation time.

- **01 · Sign-in** follows Onboarding Started → Sign In Started → Sign In Completed → Phone Setup Started → Phone Setup Completed. Onboarding Started is recorded once on first observed launch without a previous connection. Restored credentials can bypass sign-in. The sign-in method is browser or code.
- **02 · Discovery** follows Phone Setup Started → Developer Mode Discovery Started → Developer Mode Continue Tapped → VPN Connection Started → VPN Connected → Pairing Screen Viewed. Discovery Visible means a local Bonjour observation. Continue is a user action and does not prove the OS setting changed. Saved devices can skip pairing.
- **03 · Pairing** follows Pairing Screen Viewed → Pairing Started → Pairing Code Issued → Pairing Peer Connected → Pairing Saved → Phone Connection Started → Phone Setup Completed. Peer connection is inferred from a repeated challenge. Ready means the phone can stream. A saved record alone is insufficient.
- **04–06 · Diagnostics** count distinct installations by Setup Blocked.setup_reason, Setup Exited.setup_step and Setup Recovery.setup_reason. Failures may recover and one installation may appear in multiple categories. Mac help means instructions opened. Closing the sheet before Ready is an exit. A Settings visit is background/resume. An app killed by iOS may have no exit event.
- **Activation** continues through Sharing Prompt Viewed, Sharing Accepted, Session Start Requested, Live Session Started, Microphone Permission Requested, Microphone Allowed, Live Session Connected and First Phone Action Accepted. Permission requests include checks of prior grants. Sign-in, sharing, restore and microphone issues also feed Setup Blocked. Gate tracking ends at the first accepted action.

Setup events carry the latest milestone, seconds since sheet entry and the pairing attempt number within this presentation. A seven-day funnel can span retries. Use event timelines to inspect ordering. No codes, device names, account identifiers or free-form failure messages are added. Run Scripts/test-setup-analytics.sh to check event order without contacting Mixpanel.

## Skydive availability

After a successful ChatGPT login, SkyPhone checks account availability before phone setup using the read-only [Freefall account probe](https://github.com/colonelpanic8/freefall/blob/main/src/protocol.rs). No live session starts. Only an explicit boolean in a successful response counts. Unavailable accounts can switch or recheck. Network errors and ambiguous responses allow retry or explicit continuation. The live session remains authoritative.

In Mixpanel, use Sign In Completed → Skydive Access Checked filtered to `access_result=available` → Phone Setup Started. For build comparisons starting after the check, attribute the first step to the build of Skydive Access Checked with that same filter. Break down all checks by `access_result` (available, unavailable, unknown) and `check_source` (browser, code, restored, retry). Use only browser and code for immediate post-login results. Checks include returning sign-ins, while Sign In Completed only covers pending onboarding. Count installations separately from attempts. No prior builds can be backfilled.

## Diagnosing an incomplete setup

Pairing Progress and Pairing Failed keep the original phase, foreground state and attempt duration. Once a record is saved, a failed connection or missing image generates Post Pairing Blocked instead of Pairing Failed. A missing image is a prompt to prepare the phone, not a failed download. Check subsequent preparation events, Setup Blocked and Phone Setup Completed before counting abandonment.

Preparation reports the latest stage observed by the app. Rapid intermediate stages can be skipped between polls. The stage localizes an interruption but cannot prove a specific network, hardware or OS cause. The setup report preview includes up to 60 recent timed events for this sheet and the most recent pairing summary. Testers can send it without a note, or close without sending. VPN status is sampled at preview time. Local Network access is unknown unless the app observed a denial.

Build 99 splits Phone Check into discovery, connection, first frame, fresh frame, touch readiness and final control checks. A discovery timeout before connecting reports savedPairingNotFound for a reused record, newPairingNotFound immediately after a new code, or discoveryStalled during preparation. These labels describe what the app observed. A saved record can outlive the phone’s trust or the app installation. If the user removed SkyPhone in Developer Mode, use Pair again. Try again reuses the record. Do not classify an unknown nearby Bonjour announcement as proof that the selected phone rejected its pairing.

## Build 100

Tapping Developer Mode missing? immediately starts another discovery attempt (`discoveryRetry`). If there was an active challenge, the old host ends with `developerModeRetry` instead of `cancelled`. Count this as recovery in progress. The user requests a replacement with Get a new code (`newCodeRequested`). A background expiration or timeout also waits for that tap. Count a later save as recovery. The explicit Restart pairing button still ends the current attempt.

For Live Session Ended with `end_reason=connectionFailed`, group by `failure_stage` first. Inspect `http_status` for the last authentication or realtime response, `url_error_code` for URL loading failures, `audio_error_code` for audio session OSStatus, and `ice_state` and `channel_state` for WebRTC enum values captured before closing the peer. Fields without measurements are omitted. An HTTP success followed by a channelOpen failure means the command channel failed to open. No response body, SDP, URL, pairing code or error description is sent.

SkyPhone checks whether chatgpt.com responds during local VPN setup using unauthenticated HEAD requests. A network failure after a successful baseline flags a possible VPN conflict. The flag cannot identify another VPN or establish causality. A false value also covers unavailable baselines. The check never gates a session.

Developer Image Download Attempt Failed records file, mirror, attempt, duration_ms, a sanitized error category and optional http_status per failed request. The other mirror can still succeed. Per mirror, the manifest has 15 seconds, small metadata files 6 seconds each, and the disk image 60 seconds. Preparation gets 240 seconds in the native layer and 270 seconds in Swift. Ordinary reconnect deadlines are unchanged.

## Phone discovery recovery

Ordinary checks have a 10-second total budget. Discovery gets up to five seconds, with one fresh Bonjour client after two seconds or an early browser exit. Connection uses the remaining time. Explicit image preparation retains 25 seconds for discovery and 270 seconds for preparation.

Phone Discovery Result records restart, rediscovered (connection requested after restart), or a terminal diagnosis in outcome. It includes a restarted flag and no device identity. Count Phone Setup Completed and First Phone Action Accepted separately. A discovery timeout alone does not establish that a saved pairing was removed.
