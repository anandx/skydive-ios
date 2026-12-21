import DeviceHubMedia
import SwiftUI
import DeviceHubClient
import DeviceHubCore
import NetworkExtension
import Network
import UIKit

struct PhoneSetup: View {
    @Bindable var model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var stage: Stage = .welcome
    @State private var work: Task<Void,Never>?
    @State private var missingImage: DeviceSummary?
    @State private var preparingImage = false
    @State private var issue = ""
    @State private var showPairingSteps = false
    @State private var openSettings = false
    @State private var retryPair = false
    @State private var discoveryFailed = false
    // Only the user can confirm the switch. A Bonjour result is not that confirmation.
    @State private var confirmedMode = false
    @State private var visibleLocally = false
    @State private var tools = false

    enum Stage {
        case welcome, starting, reveal, pair, pairing, choose, finding, ready, failed
        var progress: Int {
            switch self {
            case .welcome, .starting, .reveal: 1
            case .pair, .pairing: 2
            default: 3
            }
        }
    }

    private var needsModeCheck: Bool {
        !returning && !confirmedMode && model.devices.isEmpty && !model.hasSession
    }

    private var busy: Bool { [.starting,.reveal,.pairing,.finding].contains(stage) }
    private var title: String {
        switch stage {
        case .welcome:
            if needsModeCheck { "Turn on Developer Mode" }
            else { returning ? "Reconnect your iPhone" : "Give Skydive control" }
        case .reveal: visibleLocally ? "Check Developer Mode" : "Starting discovery"
        case .starting: "Setting up Skydive"
        case .pair: "Pair this iPhone"
        case .pairing: model.pairingCode != nil ? "Your pairing code" : "Preparing your code"
        case .choose: "Which iPhone is this?"
        case .finding: preparingImage ? "Preparing your iPhone" : "Checking your iPhone"
        case .ready: "You’re all set"
        case .failed: missingImage == nil ? "Let’s try again" : "Developer image needed"
        }
    }
    private var detail: String {
        switch stage {
        case .welcome:
            if needsModeCheck { return "Open Settings → Privacy & Security → Developer Mode on this iPhone. If it’s missing, try Show Developer Mode below." }
            return returning ? "Skydive will use your saved pairing. Keep your iPhone unlocked and Wi-Fi on." : "Skydive needs a local connection to see your screen and tap for you. You choose when to share with OpenAI."
        case .reveal:
            return visibleLocally ? "Skydive is discoverable. Open Settings now and check Privacy & Security for Developer Mode." : "Keep Wi-Fi on and allow Local Network access. Wait here while Skydive checks its pairing signal."
        case .starting: return "Allow the requests from iOS. You may need to enter your iPhone passcode."
        case .pair: return "Start pairing to get a six-digit code. You’ll enter it in Settings under Privacy & Security → Developer Mode."
        case .pairing:
            return model.pairingCode == nil ? "Stay here until your six-digit code appears." : "Remember these digits before you switch to Settings. Only enter them on this iPhone."
        case .choose: return "Choose only the iPhone you’re holding."
        case .finding: return preparingImage ? "Keep this screen open and your iPhone unlocked while Skydive downloads and verifies the image, then checks screen and touch controls." : "Keep Wi-Fi on. Skydive is checking the screen and touch controls."
        case .ready: return "Your iPhone is connected. Screen sharing with OpenAI starts only when you start a live session."
        case .failed: return issue
        }
    }
    private var symbol: String {
        switch stage {
        case .welcome, .starting: "lock.shield.fill"
        case .reveal, .pair, .pairing: "gearshape.fill"
        case .ready: "checkmark"
        case .failed: "arrow.clockwise"
        default: "iphone"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing:20) {
                if stage != .ready && stage != .failed && !returning {
                    HStack(spacing:6) {
                        ForEach(1...3,id:\.self) { i in
                            Capsule().fill(i <= stage.progress ? Color.blue : Color.blue.opacity(0.14)).frame(height:5)
                        }
                    }.frame(width:116).accessibilityLabel("Step \(stage.progress) of 3")
                }
                Image(systemName:symbol).font(.system(size:36,weight:.medium))
                    .foregroundStyle(.white).frame(width:86,height:86)
                    .background(LinearGradient(colors:[.cyan,.blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
                    .shadow(color:.blue.opacity(0.2),radius:14,y:7).accessibilityHidden(true)
                VStack(spacing:10) {
                    Text(title).font(.title.bold()).tracking(-0.6).accessibilityAddTraits(.isHeader)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.multilineTextAlignment(.center)
                if busy && !(stage == .reveal && visibleLocally) && !(stage == .pairing && model.pairingCode != nil) { ProgressView().accessibilityLabel(title) }
                instructions
            }.padding(.horizontal,24).padding(.vertical,20).frame(maxWidth:.infinity)
        }
        .background(LinearGradient(colors:[Color(red:0.9,green:0.95,blue:1),.white],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
        .safeAreaInset(edge:.bottom) {
            if !busy && stage != .choose {
                VStack(spacing:12) { buttons }.frame(maxWidth:.infinity)
                    .padding(.horizontal,24).padding(.vertical,12)
            }
        }
        .navigationTitle("Phone setup").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button(busy || stage == .choose ? "Cancel" : "Close") {
                    if stage == .reveal { endDiscovery() }
                    else if busy || stage == .choose { disconnect() }
                    dismiss()
                }
            }
            if !busy && (model.hasSession || !model.devices.isEmpty || model.localConnection.status == .connected) {
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        if model.hasSession || model.agentRun != nil {
                            Button("Other controls",systemImage:"slider.horizontal.3") { tools = true }
                        }
                        if model.hasSession || model.localConnection.status == .connected {
                            Button("Disconnect",systemImage:"power",role:.destructive) { disconnect() }
                        }
                        if !model.devices.isEmpty {
                            Button("Pair again",systemImage:"arrow.clockwise") { begin(forcePair:true) }
                        }
                    } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("More options")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear {
            if stage == .reveal { endDiscovery() }
        }
        .onAppear {
            guard stage == .welcome, !needsModeCheck else { return }
            if model.phoneReady { stage = .ready }
            else if model.localConnection.status == .connected && model.initialized && !model.hasSession {
                if model.devices.isEmpty { stage = .pair }
                else if model.devices.count > 1 || (UserDefaults.standard.string(forKey:"glide.lastPhone").map { saved in
                    !model.devices.contains { $0.id.rawValue == saved }
                } ?? false) { stage = .choose }
            }
            else if model.agentRun != nil { tools = true }
        }
        .onChange(of:model.phoneReady) { _, ready in
            if stage == .ready && !ready && !tools { stage = .welcome }
        }
        .sheet(isPresented:$tools,onDismiss:{ stage = model.phoneReady ? .ready : .welcome }) {
            NavigationStack {
                ScrollView { GlidePanel(model:model).padding() }
                    .navigationTitle("Other controls").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { tools = false } }
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        switch stage {
        case .welcome where needsModeCheck:
            VStack(spacing:18) {
                item("lock.shield","Review Apple’s warning","Developer Mode reduces device security. If you turn it on, restart and confirm when iOS asks.")
                item("arrow.uturn.backward.circle","Return to Phone control","Enter your passcode only in iOS. Skydive’s six-digit pairing code comes later.")
                Button("Show Developer Mode") { reveal() }
                    .buttonStyle(.bordered)
            }.card()
        case .welcome, .starting:
            VStack(spacing:18) {
                item("network","Local network","Tap Allow so Skydive can find this iPhone.")
                item("shield","VPN configuration","Tap Allow to connect Skydive to this phone. This can replace another active VPN. Your regular internet traffic stays outside Skydive.")
            }.card()
        case .reveal:
            if visibleLocally {
                VStack(spacing:18) {
                    item("1.circle.fill","Turn on Developer Mode","Read Apple’s warning. If you choose to continue, restart and confirm with your passcode.")
                    item("2.circle.fill","Return to Skydive","After restarting, open Phone control, continue setup and start pairing for a new code.")
                    item("questionmark.circle","Still missing?","Reopen Privacy & Security while discovery is active. If it stays hidden, you may need Xcode on a Mac.")
                }.card()
                primary("Developer Mode is on") { endDiscovery(continueSetup:true) }
                Button("Retry discovery") { reveal() }
            }
        case .pair, .pairing:
            if let code = model.pairingCode, stage == .pairing {
                Text(verbatim:code)
                    .font(.system(size:40,weight:.bold,design:.monospaced))
                    .tracking(4).minimumScaleFactor(0.65).lineLimit(1)
                    .foregroundStyle(.blue)
                    .card()
            }
            DisclosureGroup("Show me how", isExpanded: $showPairingSteps) {
                VStack(spacing:18) {
                    item("1.circle.fill","Open Settings","Go to Privacy & Security → Developer Mode.")
                    item("2.circle.fill","Tap Pair with Skydive","If asked, enter your iPhone passcode first.")
                    item("3.circle.fill","Enter Skydive’s six digits","Return to Skydive after pairing. If you forget the code, switch back here to read it again.")
                }.padding(.top,16)
            }.card()
            if stage == .pairing && model.pairingCode != nil {
                Button("Developer Mode missing?") { reveal() }
                Button("Restart pairing") {
                    work?.cancel()
                    stage = .starting
                    work = Task {
                        await model.stop()
                        guard !Task.isCancelled else { return }
                        pair()
                    }
                }.buttonStyle(.bordered)
            }
        case .choose:
            ForEach(model.devices) { device in
                Button(device.name) { work = Task { await find(device) } }.buttonStyle(.bordered)
            }
        case .ready:
            VStack(spacing:16) {
                item("checkmark.circle.fill","Screen connected","Skydive can see this iPhone locally.")
                item("hand.tap.fill","Touch controls ready","Return to Skydive during a live session to stop it.")
            }.card()
        default: EmptyView()
        }
    }

    private func item(_ icon:String,_ name:String,_ body:String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:icon).font(.title3).foregroundStyle(.blue).frame(width:26)
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.headline)
                Text(body).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var buttons: some View {
        switch stage {
        case .welcome where needsModeCheck:
            primary("Developer Mode is on") { confirmedMode = true }
        case .welcome:
            primary(returning ? "Reconnect" : "Continue") { begin() }
        case .pair:
            primary("Start pairing") { pair() }
            Button("Show Developer Mode") { reveal() }
        case .ready: primary("Done") { dismiss() }
        case .failed:
            if let phone = missingImage {
                primary("Prepare iPhone") {
                    work = Task { await find(phone, prepareImage:true) }
                }
                Button("I used Xcode · Check again") { begin() }
            } else {
                if openSettings { Button("Open Skydive settings") { UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) } }
                if discoveryFailed {
                    primary("Retry discovery") { reveal() }
                    Button("Developer Mode is on") { continueAfterModeCheck() }
                } else {
                    primary(retryPair ? "Pair again" : "Try again") { begin(forcePair:retryPair) }
                }
            }
        default: EmptyView()
        }
    }

    private func primary(_ text:String, action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(text).font(.headline).frame(maxWidth:.infinity,minHeight:56)
                .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
        }.disabled(model.closing)
    }

    // Start the real pairing host before VPN setup. Publication alone doesn't
    // confirm local visibility, and neither signal tells us the iOS switch state.
    private func reveal() {
        work?.cancel()
        discoveryFailed = false
        visibleLocally = false
        stage = .reveal
        work = Task {
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            await model.prepare()
            guard !Task.isCancelled else { return }
            guard model.canStart, let name = try? await model.pairingServiceName() else {
                if !Task.isCancelled { fail("Couldn’t prepare discovery. Try again when phone control is idle.") }
                return
            }
            guard !Task.isCancelled else { return }
            guard model.canStart else { fail("Phone control is busy. Try again in a moment."); return }
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type:"_remotepairing-pairable-host._tcp", domain:"local."), using:parameters)
            browser.start(queue:.main)
            defer { browser.cancel() }
            model.startPairing(discoveryOnly:true)
            let start = ContinuousClock.now
            while model.pairing && !Task.isCancelled {
                if model.advertising && browser.browseResults.contains(where: {
                    guard case let .service(found, _, _, _) = $0.endpoint else { return false }
                    return found == name
                }) { visibleLocally = true }
                if start.duration(to:.now) > .seconds(visibleLocally ? 120 : 20) { break }
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if visibleLocally {
                fail("Discovery ended. If Developer Mode is on, continue setup. Otherwise try discovery again.")
            } else {
                fail("Couldn’t discover Skydive. Check Wi-Fi and allow Local Network in Skydive’s settings.",settings:true)
            }
        }
    }

    private func continueAfterModeCheck() {
        if needsModeCheck {
            confirmedMode = true
            stage = .welcome
        } else {
            begin()
        }
    }

    private func endDiscovery(continueSetup:Bool = false) {
        work?.cancel()
        stage = .starting
        work = Task {
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if continueSetup { continueAfterModeCheck() } else { stage = .welcome }
        }
    }

    private func disconnect() {
        work?.cancel()
        model.localConnection.disconnect()
        stage = .welcome
        work = Task { await model.stop() }
    }

    private func begin(forcePair:Bool = false) {
        missingImage = nil
        stage = .starting
        discoveryFailed = false
        openSettings = false
        retryPair = false
        work = Task {
            if model.hasSession || model.agentRun != nil || model.initialized { await model.stop() }
            guard !Task.isCancelled else { return }
            do { try await model.localConnection.connect(displayName:"Skydive") }
            catch {
                if !Task.isCancelled { fail("Allow Skydive to add a VPN configuration. If another VPN is active, pause it first.") }
                return
            }
            guard !Task.isCancelled else { return }
            await model.prepare()
            guard !Task.isCancelled else { return }
            guard model.initialized else { fail("Turn on Wi-Fi and allow Local Network in Skydive’s settings.",settings:true); return }
            model.startDiscovery()
            if forcePair || model.devices.isEmpty { stage = .pair }
            else if model.devices.count == 1 { await find(model.devices[0]) }
            else { stage = .choose }
        }
    }

    private func pair() {
        stage = .pairing
        guard model.canStart else { fail("Please wait a moment and try again.",pair:true); return }
        model.startPairing()
        work = Task {
            let start = Date()
            while model.pairing {
                let limit: TimeInterval = model.pairingCode == nil ? 20 : 120
                if Date().timeIntervalSince(start) > limit && !model.pairedNow {
                    await model.stop()
                    guard !Task.isCancelled else { return }
                    fail("Pairing timed out. Turn on Wi-Fi and start again for a fresh code.",pair:true)
                    return
                }
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard model.pairedNow, let selected = model.justPairedDevice else {
                explain("Pairing didn’t finish. Start again, select Skydive in Developer Mode and enter the new code promptly.",pair:true)
                return
            }
            await find(selected)
        }
    }

    private func find(_ selected: DeviceSummary, prepareImage: Bool = false) async {
        missingImage = nil
        preparingImage = prepareImage
        defer {
            preparingImage = false
        }
        stage = .finding
        while model.backgrounded {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        do {
            try Task.checkCancellation()
            try await model.waitForPhone(selected, preparingImage:prepareImage)
            if !returning { SkyPhoneAnalytics.track(.setupCompleted) }
            returning = true
            stage = .ready
            return
        } catch GlideReconnectError.busy {
            // The active preparation owns its connection and consent.
            fail("Phone control is busy. Wait for preparation to finish and try again.")
            return
        } catch {
            guard !Task.isCancelled else { return }
        }
        if model.hasSession || model.connecting { await model.stop() }
        guard !Task.isCancelled else { return }
        if case .developerImageUnavailable = model.lastFailure {
            missingImage = selected
            let prefix = prepareImage ? "Preparation failed. Check your internet connection and try again. " : ""
            fail(prefix + "Prepare “" + selected.name + "” for screen and touch control. Skydive downloads Apple’s developer image (21 MB) from a GitHub mirror, verifies it, and sends device identifiers to Apple for signing. You can also connect to Xcode on a Mac.")
            return
        }
        explain("Skydive couldn’t reach this iPhone. Keep Wi-Fi on, unlock your phone and check Local Network in Skydive’s settings.",settings:true)
    }

    private func fail(_ text:String,settings:Bool = false,pair:Bool = false) {
        discoveryFailed = stage == .reveal
        issue = text; openSettings = settings; retryPair = pair; stage = .failed
    }

    private func explain(_ fallback:String,settings:Bool = false,pair:Bool = false) {
        switch model.lastFailure {
        case .localNetworkDenied: fail("Turn on Local Network for Skydive, then come back and try again.",settings:true)
        case .developerModeDisabled:
            fail("Open Settings → Privacy & Security → Developer Mode. Turn it on and follow the restart instructions.")
            discoveryFailed = true
        case .deviceLocked: fail("Unlock this iPhone and try again.")
        case .deviceBusy: fail("End any other phone control session, then try again.")
        case .developerImageUnavailable,.developerImageIncompatible:
            fail("Reconnect your iPhone to Xcode on your Mac once to prepare it for control, then try again.")
        case .needsPairing,.pairingTimedOut,.pairingRejected,.incorrectPairingCode,.corruptPairingRecord,.peerAuthenticationFailed:
            fail("Start pairing again. Select Skydive in Developer Mode and enter the latest code.",pair:true)
        case .decoderFailed,.mediaStalled: fail("Hold this iPhone upright, unlock it and try again.")
        default: fail(fallback,settings:settings,pair:pair)
        }
    }
}

private extension View {
    func card() -> some View {
        padding(20).frame(maxWidth:.infinity).background(.white,in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.07),radius:16,y:6)
    }
}
