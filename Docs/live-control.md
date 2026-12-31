# Live text and control recovery

The live session accepts single-line UTF-8 text up to 4,096 bytes. Up to 32 printable ASCII characters use the existing keyboard path. For other supported text, the paired worker snapshots the general clipboard in memory, stages the text and sends Command-V as separate Indigo key events. The client waits for the final key release. Delivery does not prove that the selected field accepted the paste. Check the next image before continuing. Clipboard contents are never sent to the model or written to diagnostics. If the previous items cannot be fully captured (including unresolved representations or more than 4 MiB total), the worker declines the paste before writing.

After key release or cancellation the worker allows 350 ms for paste consumption. It restores the original items, ordered formats and bytes only if both the staged text and the expected change counter still match. This includes an originally empty clipboard. Restoration is best effort. A lost session or service failure may leave the staged text behind. The service lacks atomic compare-and-set, so a copy between the last check and either write can still race that write. The snapshot does not preserve source-app metadata, expiration or local-only policy. The supervised probe retains its original text restrictions.

The screenshot session checks the foreground process locally. A successful read is followed by a 250 ms delay. A slow read or command can extend this interval. The monitor requests only the foreground process and sends no process ID to the model. It cannot detect a view change within an app. Before the first successful lookup, or when the service is missing, existing screenshot safeguards remain in effect. After binding, three failed reads pause input until a successful lookup. Each failed lookup drops the reader so the next attempt reconnects.

A detected app switch or retryable input failure closes input admission, discards queued commands and pending launches, releases held inputs, and drains the in-flight screenshot. A fresh frame must arrive before control resumes. A failed command is never replayed. Input repair can reopen the touch, keyboard and button services up to three consecutive times on the existing tunnel. A lost tunnel or revoked pairing still requires reconnection.

### Local loss during an authorized call

A switch of foreground app can suspend input before a display read fails. Each verified screenshot replenishes one geometry reader repair, independent of that suspension. An unverified screenshot cannot replenish it.

If the authenticated phone session ends with an automatically retryable failure, the live frame pump may reconnect the same saved device twice per call, with at most 15 seconds per interruption including teardown and first frame. The existing realtime channel and system share must remain active. No pairing, VPN changes, permission requests or action replay occur during repair. Stop and loss of authorization end recovery. If recovery fails, Start sharing is the manual retry.

Live Phone Recovery records attempt, fresh_frame and ended elapsed from interruption, and next_action elapsed from the first recovered publication. Only an accepted command received after publication qualifies. No device ID, app name, image or command content is included.

## Verification

Run `bash Scripts/test-live.sh`, `bash Scripts/test-launch-worker.sh` and, after the native build, `cargo test --manifest-path .build/glide-pairing/Rust/Cargo.toml --locked -p device-hub-ffi -p ictl-ax --lib -- --test-threads=1`.

On a development phone, test a disposable field with accented characters, Japanese, emoji and a string longer than 32 bytes. Check the entire value, including any duplicate or stray characters. In an isolated test build, fail one keyboard delivery before writing it. Verify the input revision changes, the same session returns to ready with a new frame, and only a new command produces input. Switch between Calculator and Clock during a call and verify that controls only resume after new frames. Remove fault injection before installing the candidate.

## Service errors and acknowledgements

After session creation or an ordered command message, a server, internal or rate-limit error can be recovered. During a safety check, before acceptance, on an unknown error, or at the twelfth consecutive error, the session stops. Only a successful phone action resets the count. Recovery cancels active touches and pending launches, keeps command receipts, and closes input admission until a new screen is published. It never initiates a retry. Authentication, quota, expiration, confirmation and safety refusals remain terminal.

Both ink and phone actions feed one acknowledgement queue. It sends up to 16 results per message, at least 25 ms apart. It stops the session if sending fails or the queue would exceed 1,024 results. Incoming commands retain the existing 128-event limit. Local diagnostics retain the total service error count and the last recognized code, without free-form server text.

Short ASCII input waits for each key release with an 8 ms native hold. Vertical scrolling retains its 120 ms endpoint hold. A 50 ms hold allowed inertial drift on the 17 Pro. During the first two seconds after input the renderer can refresh an unchanged image after 250 ms. Motion and post-input confirmation checks still apply. App names are indexed in memory for at most ten seconds on a single launch worker. A missing key forces a fresh lookup. Ambiguous names are refused, hidden/internal apps and clips are excluded, and suspension or a failed connection discards the index. Changes to the installed app list during that window may take up to ten seconds to appear.

Run `bash Scripts/test-call-recovery.sh` for service errors, acknowledgement pacing, cancellation and delivery failure. The design follows [Mobile Dive #6](https://github.com/PallavAg/mobile-dive/pull/6) and [#5](https://github.com/PallavAg/mobile-dive/pull/5).

## Interrupted microphone and idle sessions

During an audio interruption, SkyPhone stops publishing screen frames, releases held touches and discards pending input. The same live session tries to recover the microphone every 1.5 seconds for up to 20 seconds. Audio must flow again and SkyPhone must publish a new screen before a new command can run. Pause, Stop and input mute cancel automatic recovery. Mute requires an explicit unmute. If recovery runs out of time, the session ends.

An active session ends after two minutes without phone actions or assistant replies. Sound at that boundary adds up to ten seconds for a response. Background sound alone cannot extend it again. Paused sessions have sharing off and resume only by request.

Run `bash Scripts/test-audio.sh` for timing and signal checks. On a physical iPhone, interrupt a live Calculator session with Siri, return within 20 seconds and verify that no old command executes. Confirm a fresh voice request works after recovery. Repeat while pressing Pause or Stop during recovery and verify capture does not restart. Hold an interruption for more than 20 seconds and verify the session ends. Check a quiet call for two minutes and an active call that crosses the same boundary.

## Automatic redial

Only the loss of an established WebRTC transport permits recovery. The client drains ordered terminal events, cancels pending input and replaces the peer on the existing local share. A closed data channel or failed ICE transport is distinct from a server close, safety check, phone disconnection, pause or Stop. Duplicate command receipts survive the transport change. A fresh screen must be published before input. The app sends the last assistant answer as quoted context and asks the new call to wait for the user. There is no replay of a prior task or audio.

Delays are 0.5, 2 and 4.5 seconds. A minute of stable connection resets the budget. A session offer with an uncertain outcome is never resubmitted. A new account, interrupted sharing or expired permission cancels recovery.

Run `bash Scripts/test-call-redial.sh` and `bash Scripts/test-call-recovery.sh`. For device QA, close only the peer after a Calculator result with another app in front. Verify one active share, no duplicate input, then give a fresh follow-up by voice. Repeat with Stop during backoff, a pending permission question, a server refusal, and phone link loss. Verify none reconnect. Confirm the microphone still works after successive replacements and that a fourth consecutive drop ends the session.
