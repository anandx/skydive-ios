# Automatic proxy

Use this optional route when the local phone-control tunnel needs to stay active and selected ChatGPT HTTPS requests need a separate network path. It defaults to off and requires one user-supplied Trojan server supporting TCP over TLS.

## Try it on a signed build

1. End the active session. In Settings → Advanced → Automatic proxy, enable the switch and enter the server, port and password. If the certificate name differs from the address, enter it in TLS server name. Use a server you trust. Subscription URLs, transport plugins and disabling certificate checks are unsupported.
2. Tap **Test connection**. This tries the draft settings with a HEAD request to each allowed host. It sends no account credentials and does not save edits. An HTTP response, even 401 or 403, demonstrates HTTPS reachability only.
3. Save and reopen settings to check persistence. Verify account access, session setup, voice and local phone control independently. Repeat with the proxy off. Disabling retains the saved node. **Remove saved node** deletes it.
4. With a test node, check an invalid credential and mismatched certificate name. A failed proxied request should report an error without falling back to a direct request. Cancel a test and dismiss the form to check teardown. Redact credentials, hostnames, identifiers and private screen content before sharing diagnostics.

## Routing and privacy

- Account availability, device authorization, token exchange and refresh, usage, the reachability probe and realtime session negotiation use the selected route. Browser sign-in, local callbacks, WebRTC media, feedback and device control keep their existing paths.
- With the switch off, requests use the caller’s URLSession without reading Keychain. Only the opt-in flag lives in preferences. With the switch on, a missing, invalid or unreadable device-only Keychain item stops the request. The app never installs a root certificate or changes system VPN configuration.
- Proxied requests use a fresh ephemeral session and an authenticated HTTP CONNECT listener on IPv4 loopback. Both layers restrict destinations to chatgpt.com and auth.openai.com on port 443. Redirects and proxy failover are disabled. The relay requires TLS 1.2 or later to the node and forwards the inner HTTPS stream untouched. The proxy operator can observe destinations and traffic metadata.
- A route change affects subsequent requests. Do not assume proxy reachability proves local pairing, voice connectivity or cellular startup.

## Tests

Run `bash Scripts/test-trojan.sh` from the checkout root. The C suite uses synthetic inputs for framing, fragmentation, authentication, destination checks and length limits. On macOS with Xcode 27, the same script checks Swift validation and a local TLS failure, then type-checks the integration for iOS. The mock never completes a real authenticated proxy exchange.

Run `bash Scripts/test-login.sh` and `bash Scripts/test-live.sh` on macOS for the existing system-route fixtures. Follow the project's build instructions for the complete app and use a signed device build for the manual checks above.
