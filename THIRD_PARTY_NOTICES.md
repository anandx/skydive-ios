# Third-party components

cell-use uses Device Hub iOS, copyright its contributors, under its MIT license:
https://github.com/JaviSoto/device-hub-ios/tree/1fcdfb0a6799b62f05625d0cbb359bec57256b94

The dependency is fetched at an immutable revision. Its unmodified LICENSE,
Licenses directory, and transitive notices are preserved in that checkout; the
app bundles that license as DeviceHub-MIT.txt and its Licenses directory. A copy
of the pinned upstream license is also in this repository's Licenses directory.
Device Hub includes a patched
MIT-licensed idevice library, copyright Jackson Coxson and contributors.

`Patches/idevice-cryptex.patch` adapts the Cryptex1, RemoteXPC and TSS code
from [idevice 49e9584](https://github.com/jkcoxson/idevice/tree/49e95846aede47a819177fcd51fcfbf92f1087a1)
under the same MIT license. SkyPhone uses HTTPS for Apple personalization.
The optional setup flow fetches the [27C47 assets](https://github.com/doronz88/DeveloperDiskImage/tree/69c05aa371c3b85178bd293eea030a4bfb40b847/PersonalizedImages/Xcode_iOS_DDI_Cryptex)
at runtime. No Apple disk image is bundled.

The TLS trust anchors from [webpki-roots 1.0.12](https://crates.io/crates/webpki-roots/1.0.12)
are distributed under [CDLA-Permissive-2.0](Licenses/webpki-roots-CDLA.txt).

Build 7 applies the checksum-pinned `Patches/devicehub-media-diagnostics.patch`
to three upstream Swift files. Build 8 extends it with an explicit software-only
decoder selection and actual hardware-decoder queries. The bounded media-failure
recorder remains. Decoder recovery and authentication are unchanged. Source and resulting-file hashes
are verified by our bootstrap script; upstream license files remain unchanged.
Build 9 additionally patches the Swift native factory/marshaller, the matching
C/Rust operation enum, native request validation, and protocol dispatch to add
a bounded PNG screenshot experiment. The patch now covers nine files. It leaves
existing screenshot/video operations and authentication intact. The reproducible
patch generator is `Scripts/generate-probe-patch.py`.
Build 10 extends the PNG operation with authenticated tap input and owned input
cleanup, using the upstream HID implementation. It adds a worker-lifecycle patch
and now covers ten upstream files. `Patches/png-input-loop.rs` is the source
fragment used by the generator. Existing video sessions retain their behavior.

No StikPair or StikDebug source is incorporated. Their documentation informed
the feasibility investigation. There is no claimed affiliation with Apple or
the upstream projects.

The public alpha preserves the build 20 native patch, including swipe, keyboard
and release-all input in the PNG session. Historical "Phone Probe" comments in
that checksum-pinned patch refer to the development prototype of cell-use.
The Apache-2.0 license for our original code does not replace dependency licenses.

## SkyPhone iOS client

The client adds the [WebRTC Swift package](https://github.com/stasel/WebRTC)
pinned in project.yml. Its upstream third-party notices apply.

The Skydive icon, mark, and visual references are from Skydive bundled with
the ChatGPT macOS app. The app and README use those assets for this personal
build. The repository's code license does not grant rights to third-party
artwork or trademarks.

## Mixpanel

SkyPhone uses the [Mixpanel Swift SDK](https://github.com/mixpanel/mixpanel-swift)
and [MixpanelSwiftCommon](https://github.com/mixpanel/mixpanel-swift-common),
copyright Mixpanel, Inc., under the Apache License 2.0 bundled as `LICENSE`.
MixpanelSwiftCommon includes code from `json-logic-swift` under the MIT License.

```
MIT License

Copyright (c) 2019 Advantage FSE

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
