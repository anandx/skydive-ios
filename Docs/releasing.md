# Release procedure

Release the portable Swift package by a semantic version tag on this repository.
There is no npm/PyPI upload: this is a Swift library, not a JavaScript/Python wrapper.
The first version is `0.1.0-alpha.1`; prerelease APIs may change.

1. Run `swift test`, the Linux core suite and bootstrap integrity tests.
2. Run the manual **Validate cell-use** workflow. Require a passing iPhone build
   and the supported Apple integration suites before attaching its unsigned IPA.
3. Confirm the artifact bundle/version, arm64 device executable and required
   license files. Never upload a personalized/signed archive, provisioning profile,
   pairing record or developer image.
4. Tag the exact validated source as `0.1.0-alpha.1` (update for later releases).
5. Create a GitHub prerelease with the unsigned IPA, `SHA256SUMS` and `build-info.json`.
   State the source revision, CI run and package changes.
6. Resolve and build an external SwiftPM consumer against the public tag.

Build metadata must distinguish app build number, package version, agent API
version and native dependency revision. The pure Swift package source is covered
by Apache-2.0; native dependencies keep their own licenses. GitHub automatically
provides tagged source archives.

For a package/template-only release, run the **Validate embedded tunnel** workflow
when that component changes. It compiles the iOS host and extension and checks
the embedded bundle. Publish the tagged sources and release notes without a new
full-demo IPA when the phone runtime/demo is unchanged; keep its existing release
link.

## SkyPhone TestFlight and App Store builds

Archive the iOS app as usual, then export the new archive with its App Store
Connect export options. Set `uploadSymbols` to `true` in the options plist.

```sh
python3 Scripts/export-app-store.py SkyPhone.xcarchive ExportOptions.plist export
```

The script caches the iOS WebRTC dSYM for the version pinned in `project.yml`,
checks its UUID against the archived framework, and adds it to the archive
before running Xcode's export. The export options control whether Xcode exports
locally or uploads to App Store Connect. Use `--allow-provisioning-updates` if
the export needs Xcode to update signing assets. Keep the archive for crash
symbolication.

### Export declaration

The SkyPhone app includes standard encryption in its dependencies. For the
current distribution excluding France, the build 101 questionnaire required no
additional documentation. Config/Info.plist sets ITSAppUsesNonExemptEncryption
to false for this configuration. The export script checks the archived app
for a Boolean declaration before upload. The flag does not set territories.
Recheck Apple's [export documentation requirements](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)
before changing encryption, adding France, or reusing this configuration for a
different product.

### Pairing diagnostics

On build 102, filter Mixpanel's Pairing Failed by App Build Number and reason
rejected. Break down by pair_setup_stage and pair_setup_reason. The same
categories appear in setup feedback. Compare pair_background_seconds and
pair_background_remaining_seconds where available. Remaining time is an iOS
estimate. A closed socket after pair_setup_sent means the challenge was sent
but no complete response arrived. An auth result alone cannot identify a typo.
Keep backgroundExpired, cancellation and discoveryStalled separate.

Run Scripts/test-pair-setup.sh after bootstrapping DeviceHub. After building
the native framework, run cargo test --locked --lib protocol::setup from
.build/glide-pairing/Rust.
