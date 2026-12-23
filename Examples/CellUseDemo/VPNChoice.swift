import SwiftUI

/// One request per visible screen. Dismissal, backgrounding and caller
/// cancellation all preserve the current connection.
@MainActor @Observable
final class VPNChoice {
    enum Source: String { case setup, session, tap }
    private let source: Source
    init(_ source: Source) { self.source = source }

    private(set) var presented = false
    @ObservationIgnored private var answer: AsyncStream<Bool>.Continuation?

    func confirm() async -> Bool {
        guard !presented, !Task.isCancelled else { return false }
        let (stream, sink) = AsyncStream<Bool>.makeStream()
        answer = sink
        presented = true
        SkyPhoneAnalytics.vpnChoice("shown", source: source.rawValue)
        defer {
            answer = nil
            presented = false
            sink.finish()
        }
        for await allow in stream {
            guard !Task.isCancelled else { return false }
            SkyPhoneAnalytics.vpnChoice(allow ? "switch" : "keep", source: source.rawValue)
            return allow
        }
        return false
    }

    func resolve(_ allow: Bool) {
        answer?.yield(allow)
        answer?.finish()
        answer = nil
    }
}

extension View {
    /// Replace only the contents of the enclosing navigation stack. Keep the
    /// owning view and its connection task alive until the decision returns.
    func inlineVPNChoice(_ choice: VPNChoice, offerDownload: Bool = false) -> some View {
        modifier(InlineVPNChoice(choice: choice, offerDownload: offerDownload))
    }
}

private struct InlineVPNChoice: ViewModifier {
    let choice: VPNChoice
    let offerDownload: Bool
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        ZStack {
            if choice.presented {
                VPNConflictScreen(offerDownload: offerDownload) { allow in
                    choice.resolve(allow && phase == .active)
                }
            } else {
                content
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background { choice.resolve(false) }
        }
        .onDisappear { choice.resolve(false) }
    }
}

struct VPNConflictScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    let offerDownload: Bool
    let finish: (Bool) -> Void
    @State private var cached = false
    @State private var showingHelp = false
    @State private var downloading = false
    @State private var failed = false
    @Environment(\.scenePhase) private var phase

    private var needsFiles: Bool { offerDownload && !cached }
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if showingHelp {
                    VStack(alignment: .leading, spacing: 16) {
                        Button("Back") { showingHelp = false }
                            .accessibilityIdentifier("vpnChoiceBack")
                            .frame(minHeight: 44)
                        Text("Using your own VPN")
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("SkyPhone couldn’t reach this device through your current VPN. If you need it for work or ChatGPT, tap Cancel to keep it connected.")
                        Text("Already using Shadowrocket?").font(.headline)
                        Text("Open Shadowrocket’s Settings tab and scroll down to Misc. If you see Include Routes 10.7.0.1/32, turn it on, reconnect Shadowrocket, then return to SkyPhone and try again.")
                        Text("Can’t find the switch? Tap Cancel to keep your VPN connected. Check for a Shadowrocket update in the App Store.")
                            .accessibilityIdentifier("vpnMissingRouteHelp")
                        Link("Shadowrocket on the App Store", destination: URL(string: "https://apps.apple.com/app/id932747118")!)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("vpnShadowrocketStore")
                        Text("Optional paid app. Proxy service sold separately.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text("Only need a proxy for ChatGPT?").font(.headline)
                        Text("If phone control works but ChatGPT can’t connect, you can use your own Trojan server (TCP over TLS). In SkyPhone, open Settings → Advanced → Automatic proxy. It’s off by default.")
                        Text("This covers account requests and session setup. Browser sign-in and voice use their usual connections. You still need a working local route for phone control.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Link("VPN setup and tested configurations", destination: URL(string: "https://skyphone.anandxyz.chatgpt.site/#vpn")!)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("vpnSetupFAQ")
                    }
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.white).frame(width: 86, height: 86)
                        .background(LinearGradient(colors: [.cyan, .blue, .indigo],
                            startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                        .shadow(color: .blue.opacity(0.2), radius: 14, y: 7).accessibilityHidden(true)
                    VStack(spacing: 10) {
                        Text("Connect to SkyPhone").font(.title.bold()).tracking(-0.6)
                            .accessibilityAddTraits(.isHeader)
                        Text("SkyPhone uses a local VPN to control your iPhone.")
                            .foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center)
                    if downloading {
                        ProgressView("Downloading and checking setup files…")
                        Text("Your current VPN stays on until the files are ready.")
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "info.circle").foregroundStyle(.blue).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Another VPN may be active").font(.headline)
                                Text("Switching to SkyPhone may disconnect your VPN and interrupt access to ChatGPT or work.")
                            }
                        }
                        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                        if failed {
                            Text("The download failed. Your VPN hasn’t changed. Try again or switch now and download the files during setup.")
                        } else if needsFiles {
                            Text("Before switching, SkyPhone will download up to 21 MB of setup files from GitHub or jsDelivr.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(.horizontal, 24).padding(.vertical, 20).frame(maxWidth: .infinity)
        }
        .id(showingHelp)
        .background(LinearGradient(
            colors: [colorScheme == .dark ? Color.blue.opacity(0.15) : Color(red: 0.9, green: 0.95, blue: 1),
                     Color(uiColor: .systemBackground)], startPoint: .top, endPoint: .bottom
        ).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if !downloading && !showingHelp {
                VStack(spacing: 8) {
                    Button {
                        if needsFiles { downloading = true }
                        else { finish(true) }
                    } label: {
                        Text(failed ? "Retry download" : "Connect and continue")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(.white)
                            .background(Color(red: 0.14, green: 0.35, blue: 0.88), in: RoundedRectangle(cornerRadius: 20))
                    }
                    if failed {
                        Button("Switch and download later") { finish(true) }.frame(minHeight: 44)
                    }
                    Button { showingHelp = true } label: {
                        HStack {
                            Text("I need my current VPN")
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }
                }.padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .navigationTitle("Phone setup").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { finish(false) }
                    .accessibilityIdentifier("vpnChoiceCancel")
            }
        }
        .task {
            if offerDownload { cached = await DDIPrefetch.isCached() }
        }
        .task(id: downloading) {
            guard downloading else { return }
            SkyPhoneAnalytics.prefetch("started")
            do {
                try await DDIPrefetch.fetch()
                try Task.checkCancellation()
                SkyPhoneAnalytics.prefetch("verified")
                finish(phase == .active)
            } catch {
                guard !Task.isCancelled else { return }
                SkyPhoneAnalytics.prefetch("failed")
                failed = true
                downloading = false
            }
        }
    }
}

struct VPNRecoveryActions: View {
    let model: ProbeModel
    var showCheckAgain = true
    let disconnect: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if showCheckAgain {
                Button { model.checkVPNReachability() } label: {
                    Label(model.checkingVPN ? "Checking…" : "Check again", systemImage:"arrow.clockwise")
                        .frame(minHeight:44)
                }.disabled(model.checkingVPN)
            }
            Button("Disconnect SkyPhone VPN", role:.destructive) {
                guard !model.localConnection.usingExistingRoute else {
                    model.clearVPNWarning()
                    return
                }
                disconnect()
            }.frame(minHeight:44)
        }.font(.subheadline.weight(.semibold))
    }
}
