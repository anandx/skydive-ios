# First-run analytics

The Product Overview board uses seven-day unique-installation funnels. Recent cohorts have incomplete windows. Earlier builds only have App Opened, Phone Setup Completed and the session events. Compare first-open builds with similar observation time.

- **01 · Sign-in** follows Onboarding Started → Sign In Started → Sign In Completed → Phone Setup Started → Phone Setup Completed. Onboarding Started is recorded once on first observed launch without a previous connection. Restored credentials can bypass sign-in. The sign-in method is browser or code.
- **02 · Discovery** follows Phone Setup Started → Developer Mode Discovery Started → Developer Mode Continue Tapped → VPN Connection Started → VPN Connected → Pairing Screen Viewed. Discovery Visible means a local Bonjour observation. Continue is a user action and does not prove the OS setting changed. Saved devices can skip pairing.
- **03 · Pairing** follows Pairing Screen Viewed → Pairing Started → Pairing Code Issued → Pairing Peer Connected → Pairing Saved → Phone Connection Started → Phone Setup Completed. Peer connection is inferred from a repeated challenge. Ready means the phone can stream. A saved record alone is insufficient.
- **04–06 · Diagnostics** count distinct installations by Setup Blocked.setup_reason, Setup Exited.setup_step and Setup Recovery.setup_reason. Failures may recover and one installation may appear in multiple categories. Mac help means instructions opened. Closing the sheet before Ready is an exit. A Settings visit is background/resume. An app killed by iOS may have no exit event.
- **Activation** continues through Sharing Prompt Viewed, Sharing Accepted, Session Start Requested, Live Session Started, Microphone Permission Requested, Microphone Allowed, Live Session Connected and First Phone Action Accepted. Permission requests include checks of prior grants. Sign-in, sharing, restore and microphone issues also feed Setup Blocked. Gate tracking ends at the first accepted action.

Setup events carry the latest milestone, seconds since sheet entry and the pairing attempt number within this presentation. A seven-day funnel can span retries. Use event timelines to inspect ordering. No codes, device names, account identifiers or free-form failure messages are added. Run Scripts/test-setup-analytics.sh to check event order without contacting Mixpanel.

## Diagnosing an incomplete setup

Pairing Progress and Pairing Failed keep the original phase, foreground state and attempt duration. Once a record is saved, a failed connection or missing image generates Post Pairing Blocked instead of Pairing Failed. A missing image is a prompt to prepare the phone, not a failed download. Check subsequent preparation events, Setup Blocked and Phone Setup Completed before counting abandonment.

Preparation reports the latest stage observed by the app. Rapid intermediate stages can be skipped between polls. The stage localizes an interruption but cannot prove a specific network, hardware or OS cause. The setup report preview includes up to 60 recent timed events for this sheet and the most recent pairing summary. Testers can send it without a note, or close without sending. VPN status is sampled at preview time. Local Network access is unknown unless the app observed a denial.
