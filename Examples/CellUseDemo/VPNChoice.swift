import SwiftUI

/// One request per visible screen. Dismissal, backgrounding and caller
/// cancellation all preserve the current connection.
@MainActor @Observable
final class VPNChoice {
    enum Source: String { case setup, session, tap }
    private let source: Source
    init(_ source: Source) { self.source = source }

    enum Answer { case cancel, proceed, disconnect }
    private(set) var presented = false
    private(set) var recovery: (model: ProbeModel, generation: UInt64)?
    @ObservationIgnored private var answer: AsyncStream<Answer>.Continuation?

    func confirm() async -> Bool {
        await ask(recovering: nil) == .proceed
    }

    func recover(_ model: ProbeModel) async -> Bool {
        let generation = model.localConnection.manualStartGeneration
        let result = await ask(recovering: model)
        guard !Task.isCancelled, model.ownsVPN(generation) else { return false }
        if result == .disconnect {
            model.clearVPNWarning()
            model.localConnection.disconnect()
        }
        return result == .proceed
    }

    private func ask(recovering model: ProbeModel?) async -> Answer {
        guard !presented, !Task.isCancelled else { return .cancel }
        let (stream, sink) = AsyncStream<Answer>.makeStream()
        answer = sink
        recovery = model.map { ($0, $0.localConnection.manualStartGeneration) }
        presented = true
        SkyPhoneAnalytics.vpnChoice(model == nil ? "shown" : "recovery_shown", source: source.rawValue)
        defer {
            answer = nil
            presented = false
            recovery = nil
            sink.finish()
        }
        for await result in stream {
            guard !Task.isCancelled else { return .cancel }
            let outcome: String
            switch result {
            case .cancel: outcome = model == nil ? "keep" : "recovery_cancel"
            case .proceed: outcome = model == nil ? "switch" : "recovery_continue"
            case .disconnect: outcome = "recovery_disconnect"
            }
            SkyPhoneAnalytics.vpnChoice(outcome, source: source.rawValue)
            return result
        }
        return .cancel
    }

    func resolve(_ result: Answer) {
        answer?.yield(result)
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
                VPNChoiceScreen(choice: choice, offerDownload: offerDownload)
            } else {
                content
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background { choice.resolve(.cancel) }
        }
        .onDisappear { choice.resolve(.cancel) }
    }
}

struct VPNChoiceScreen: View {
    let choice: VPNChoice
    let offerDownload: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if let recovery = choice.recovery {
            // Observe the warning here so clearing it revalidates the route
            // before showing success. The tunnel controller isn't observable.
            let conflict = recovery.model.possibleVPNConflict
            if recovery.model.ownsVPN(recovery.generation) {
                VPNRecoveryScreen(model: recovery.model, conflict: conflict) { result in
                    choice.resolve(phase == .active ? result : .cancel)
                }
            } else {
                // A recheck can clear the warning because the route went away.
                // That isn't evidence of a successful recovery.
                ProgressView().task { choice.resolve(.cancel) }
            }
        } else {
            VPNConflictScreen(offerDownload: offerDownload) { allow in
                choice.resolve(allow && phase == .active ? .proceed : .cancel)
            }
        }
    }
}

private struct VPNRecoveryScreen: View {
    let model: ProbeModel
    let conflict: Bool
    let finish: (VPNChoice.Answer) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: conflict ? "network.slash" : "checkmark.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(conflict ? "Can’t reach ChatGPT" : "ChatGPT is reachable again")
                    .font(.title.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                if conflict {
                    Text("ChatGPT worked before SkyPhone connected. Try another network and check again.")
                        .multilineTextAlignment(.center)
                    Button { model.checkVPNReachability() } label: {
                        Text(model.checkingVPN ? "Checking…" : "Check again")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }.buttonStyle(.borderedProminent).disabled(model.checkingVPN)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Need your usual VPN?").font(.headline)
                        Text("Disconnect SkyPhone, reconnect your VPN in its app, then come back and try again.")
                        VPNRecoveryActions(model: model, showCheckAgain: false) { finish(.disconnect) }
                        DisclosureGroup("How to use your own VPN") {
                            VPNProviderHelp().padding(.top, 12)
                        }
                    }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 20))
                    Button("Continue anyway") { finish(.proceed) }
                        .disabled(model.checkingVPN).frame(minHeight: 44)
                } else {
                    Button("Continue") { finish(.proceed) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }.padding(24).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { finish(.cancel) }
            }
        }
    }
}

private struct VPNProviderHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SkyPhone can use your VPN if it routes 10.7.0.1 back to this iPhone. Reconnect your VPN after making changes, then try again in SkyPhone.")
            Text("Shadowrocket").font(.headline)
            Text("In Settings → Misc, turn on Include Routes 10.7.0.1/32 if available.")
            Text("No switch? Keep your VPN for internet access. Try a network where ChatGPT works without it, or ask your VPN provider about loopback support.")
                .accessibilityIdentifier("vpnMissingRouteHelp")
            Text("Custom profiles").font(.headline)
            Text("Only edit a profile you manage. Support varies by app and version.")
            Text("In sing-box 1.12 or later, add this to the tun inbound.")
            Text(verbatim: #""loopback_address": ["10.7.0.1"]"#).font(.footnote.monospaced()).textSelection(.enabled)
            Text("In Clash Mi or other compatible mihomo apps, add this under tun.")
            Text(verbatim: "loopback-address: [10.7.0.1]").font(.footnote.monospaced()).textSelection(.enabled)
            Text("In Surge, check with your provider for loopback support. Older reflect rules no longer work on recent versions.")
        }
    }
}

struct DownloadConnectionCheck: View {
    @State private var checking = false
    @State private var reachable: Bool?

    var body: some View {
        VStack(spacing: 4) {
            if checking {
                ProgressView("Checking download connection…")
                    .frame(minHeight: 44)
            } else {
                Button("Check download connection") { checking = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("checkDownloadConnection")
                if let reachable {
                    Label(reachable ? "Download server reached." : "Can’t reach a download server. Try another network or VPN.",
                          systemImage: reachable ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: checking) {
            guard checking else { return }
            let result = await DDIPrefetch.checkConnection()
            guard !Task.isCancelled else { return }
            reachable = result
            checking = false
        }
    }
}

private struct VPNConflictScreen: View {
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
                        if needsFiles {
                            Text("SkyPhone downloads up to 21 MB of setup files from GitHub or jsDelivr before changing your VPN.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            DownloadConnectionCheck()
                        }
                        VPNProviderHelp()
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
                            DownloadConnectionCheck()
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
