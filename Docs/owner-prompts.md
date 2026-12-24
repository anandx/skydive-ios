# Answering during a session

An explicit `computer.confirm` request pauses phone actions. Review the proposed step in SkyPhone or expand a short notification and choose Allow or Don’t Allow. Questions over 160 UTF-8 bytes require in-app review. Empty requests and requests over 512 bytes fail closed. The app never interprets speech or typed text as approval for a pending confirmation. The provider decides when to request confirmation. The app does not classify purchases or enforce a policy on arbitrary screen actions.

The decision is specific to one request. A 90-second timeout, cancellation, pause, or lost channel cannot grant approval. Commands received in the same batch or while waiting are fenced off. Control needs a fresh frame and a new command after either decision. Screens and microphone audio continue sharing during review.

Tap the keyboard during a live session to type a command or reply. Tap it again to hide the composer without sending. Tap the expand button to review and edit longer instructions. In the expanded field, Return adds a line and the send arrow submits. In the compact field, Send or Return submits the text to OpenAI (up to 4,000 UTF-8 bytes) and closes the composer on success. A failed send keeps the draft for manual retry. A confirmation request or session end clears the draft.

You can also expand the latest assistant notification and tap Reply. Returning to the app, new phone input, a replacement alert or session teardown revokes the notification reply. Drafts and confirmation prompts stay out of local session diagnostics and saved reply history. Notification previews may be visible on the Lock Screen.

## Checks

Run `bash Scripts/test-owner-prompt.sh`, `bash Scripts/test-live.sh` and `bash Scripts/test-call-recovery.sh`. On a physical test phone, use harmless mock actions and a test account.

1. Exercise Allow and Don’t Allow in the app and via an expanded notification. Check receipt order, that no queued gesture runs, and that the session stays live for a new command.
2. Repeat with notifications off, long text, timeout, withdrawal, pause, Stop and a fresh session. Stale notification actions must have no effect. Check the app can receive a second notification after completing the first.
3. Reply to a clarification in another app and inside SkyPhone. Check that the agent receives the answer once and that neither delivery types it into the foreground app.
4. Open and hide the keyboard with a draft. Reopen it, send with Return, and check that the keyboard dismisses. Test Pause and Stop with the keyboard open. Verify a new session has no old draft.
5. Paste a multiline draft, expand and collapse without sending, then check text preservation. In expanded mode verify Return adds a line, long drafts scroll, and the arrow sends once. Verify over-limit paste and approval preemption.
6. Check the Clock hint on first use. After the first accepted phone action, verify it stays hidden across sessions.
