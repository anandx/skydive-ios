import DeviceHubMedia
import SwiftUI
import DeviceHubClient
import DeviceHubCore
import NetworkExtension
import Network
import UIKit
import UserNotifications

struct PhoneSetup: View {
    @Bindable var model: ProbeModel
    var continueToNotifications: (() -> Void)? = nil
    @State private var offerNotifications = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var journey = SetupJourney(emit: SkyPhoneAnalytics.setup)
    @Environment(\.scenePhase) private var phase
    @State private var stage: Stage = .welcome
    @State private var work: Task<Void,Never>?
    @State private var missingImage: DeviceSummary?
    @State private var preparingImage = false
    @State private var showingFeedback = false
    @State private var connectionSource: SetupJourney.ConnectionSource?
    @State private var phoneCheck: PhoneCheck?
    @State private var preparationStep: PreparationStep?
    @State private var issue = ""
    @State private var openSettings = false
    @State private var retryPair = false
    @State private var discoveryIssue: String?
    @State private var retriedDiscovery = false
    @State private var revealRetries = 0
    @State private var needsReplacementCode = false
    @State private var refreshedCode = false
    @State private var showModeHelp = false
    // Only the user can confirm the switch. A Bonjour result is not that confirmation.
    @State private var completedModeStep = false
    @State private var modeDisabled = false
    @State private var tools = false

    enum Stage {
        case welcome, starting, reveal, pair, pairing, expired, choose, finding, ready, failed
        var progress: Int {
            switch self {
            case .welcome, .starting, .reveal: 1
            case .pair, .pairing, .expired: 2
            default: 3
            }
        }
    }

    private var needsModeCheck: Bool {
        modeDisabled || (!returning && !completedModeStep && model.devices.isEmpty && !model.hasSession)
    }

    private var busy: Bool { [.starting,.reveal,.pairing,.finding].contains(stage) }
    private var pairingStep: Bool { stage == .pair || stage == .pairing }
    private var showingMode: Bool { stage == .reveal || (stage == .welcome && needsModeCheck) }
    private var compactHeader: Bool { pairingStep || showingMode }
    private var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    private var appName: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String ?? "SkyPhone" }
    private var title: String {
        switch stage {
        case .welcome:
            if needsModeCheck { "Turn on Developer Mode" }
            else { returning ? "Reconnect your iPhone" : "Give SkyPhone control" }
        case .reveal: "Turn on Developer Mode"
        case .starting: "Setting up SkyPhone"
        case .pair: UIDevice.current.userInterfaceIdiom == .pad ? "Pair this iPad" : "Pair this iPhone"
        case .pairing:
            model.pairingAttempt?.phase == .saving ? "Saving pairing" :
                (model.pairingCode != nil ? (refreshedCode ? "Your new pairing code" : "Your pairing code") : "Preparing your code")
        case .expired: "Your code expired"
        case .choose: "Which iPhone is this?"
        case .finding: preparingImage ? "Preparing your iPhone" : "Checking your iPhone"
        case .ready: "You’re all set"
        case .failed: missingImage == nil ? "Let’s try again" : (preparationStep == nil ? "Developer image needed" : "Preparation stopped")
        }
    }
    private var modeDetail: String { "\(appName) needs this to control your \(deviceName)." }
    private var detail: String? {
        switch stage {
        case .welcome:
            if needsModeCheck { return modeDetail }
            return returning ? "SkyPhone will use your saved pairing. Keep your iPhone unlocked and Wi-Fi on." : "SkyPhone needs a local connection to see your screen and tap for you. You choose when to share with OpenAI."
        case .reveal:
            return modeDetail
        case .starting: return "Allow the requests from iOS. You may need to enter your iPhone passcode."
        case .pair: return "Tap Start pairing and wait for your six-digit code before opening Settings."
        case .pairing:
            if model.pairingAttempt?.phase == .saving { return "Finishing the connection. Keep this iPhone unlocked." }
            return model.pairingCode == nil ? "Stay here until your six-digit code appears." : nil
        case .expired: return "The old code no longer works. You’ll need to pair again."
        case .choose: return "Choose only the iPhone you’re holding."
        case .finding:
            if let phoneCheck { return phoneCheck.rawValue + "… Keep SkyPhone open and your iPhone unlocked." }
            return preparingImage ? (preparationStep?.activity ?? "Connecting to your iPhone") + "… Keep this screen open and your iPhone unlocked." : "Keep Wi-Fi on. SkyPhone is checking the screen and touch controls."
        case .ready: return "Your iPhone is connected. Screen sharing with OpenAI starts only when you start a live session."
        case .failed: return issue
        }
    }
    private var symbol: String {
        switch stage {
        case .welcome, .starting, .reveal: "lock.shield.fill"
        case .pair, .pairing: "gearshape.fill"
        case .ready: "checkmark"
        case .expired: "clock.arrow.circlepath"
        case .failed: "arrow.clockwise"
        default: "iphone"
        }
    }

    private var setupReport: String {
        let device = UIDevice.current
        let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"
        let vpn = model.localConnection.status == .connected ? "connected" : "not connected"
        let network = model.lastFailure == .localNetworkDenied ? "denied" : "unknown"
        return [
            "SkyPhone \(build), \(device.model), \(device.systemName) \(device.systemVersion)",
            "VPN now: \(vpn), local network permission: \(network)",
            connectionSource.map { "Connection source: " + $0.rawValue },
            phoneCheck.map { "Last check: " + $0.rawValue }, model.pairingSummary, journey.summary
        ].compactMap { $0 }.joined(separator:"\n")
    }

    @ViewBuilder private var reportButton: some View {
        if SendFeedback.endpoint != nil {
            Button("Report setup issue") { showingFeedback = true }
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
                if stage != .pairing || model.pairingCode == nil {
                    Image(systemName:symbol).font(.system(size:compactHeader ? 25 : 36,weight:.medium))
                        .foregroundStyle(.white).frame(width:compactHeader ? 58 : 86,height:compactHeader ? 58 : 86)
                        .background(LinearGradient(colors:[.cyan,.blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
                        .shadow(color:.blue.opacity(0.2),radius:14,y:7).accessibilityHidden(true)
                }
                VStack(spacing:10) {
                    Text(title).font(.title.bold()).tracking(-0.6).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }.multilineTextAlignment(.center)
                if busy && stage != .reveal && !(stage == .pairing && model.pairingCode != nil) { ProgressView().accessibilityLabel(title) }
                instructions
            }.padding(.horizontal,24).padding(.vertical,20).frame(maxWidth:.infinity)
        }
        .background(LinearGradient(
            colors:[colorScheme == .dark ? Color.blue.opacity(0.15) : Color(red:0.9,green:0.95,blue:1),
                    Color(uiColor:.systemBackground)],
            startPoint:.top,endPoint:.bottom
        ).ignoresSafeArea())
        .safeAreaInset(edge:.bottom) {
            if showingMode || (!busy && stage != .choose && stage != .pair) {
                VStack(spacing:12) { buttons }.frame(maxWidth:.infinity)
                    .padding(.horizontal,24).padding(.vertical,12)
            }
        }
        .navigationTitle("Phone setup").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button((busy && stage != .reveal) || stage == .choose ? "Cancel" : "Close") {
                    journey.record(.exited)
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
                            Button("Pair again",systemImage:"arrow.clockwise") { journey.record(.recovery(.pairAgain)); begin(forcePair:true) }
                        }
                    } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("More options")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: phase) { _, phase in
            if phase == .background { journey.record(.background) }
            if phase == .active { journey.record(.resumed) }
        }
        .onDisappear {
            if !showModeHelp && !tools && !showingFeedback { journey.record(.exited) }
            if stage == .reveal { endDiscovery() }
        }
        .task {
            guard continueToNotifications != nil, !returning, SessionNotifications.preferred else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            offerNotifications = settings.authorizationStatus == .notDetermined
        }
        .onAppear {
            journey.start(returning:returning)
            guard stage == .welcome else { return }
            if needsModeCheck {
                if !modeDisabled && !model.pairing && model.agentRun == nil { reveal() }
                return
            }
            if model.phoneReady { journey.record(.step(.ready)); stage = .ready }
            else if model.localConnection.status == .connected && model.initialized && !model.hasSession {
                if model.devices.isEmpty { journey.record(.step(.pair)); stage = .pair }
                else if model.devices.count > 1 || (UserDefaults.standard.string(forKey:"glide.lastPhone").map { saved in
                    !model.devices.contains { $0.id.rawValue == saved }
                } ?? false) { journey.record(.step(.choose)); stage = .choose }
            }
            else if model.agentRun != nil { tools = true }
        }
        .onChange(of:model.phoneReady) { _, ready in
            if stage == .ready && !ready && !tools { stage = .welcome }
        }
        .sheet(isPresented:$showingFeedback) {
            if let endpoint = SendFeedback.endpoint {
                NavigationStack {
                    SendFeedback(endpoint:endpoint, pairingSummary:setupReport, diagnostics:true)
                        .toolbar {
                            ToolbarItem(placement:.cancellationAction) {
                                Button("Close") { showingFeedback = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented:$showModeHelp) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        Text("Try using a Mac").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("1.circle.fill","Connect your \(deviceName)","Connect by cable to a trusted Mac with Xcode installed. Tap Trust if prompted.")
                        item("2.circle.fill","Start pairing in Xcode","Choose Xcode → Open Developer Tool → Device Hub. Select your \(deviceName) and click Pair if shown.")
                        item("3.circle.fill","Check Settings again","On your \(deviceName), reopen Settings → Privacy & Security and look for Developer Mode.")
                        Link("Apple’s Developer Mode guide",destination:URL(string:"https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device")!)
                            .font(.subheadline.weight(.semibold)).frame(minHeight:44)
                        Divider()
                        Text("No Mac?").font(.headline).accessibilityAddTraits(.isHeader)
                        item("wifi","Check Wi-Fi","In Settings → Wi-Fi, turn on Wi-Fi and join a network.")
                        item("network","Allow Local Network access","In Settings → Privacy & Security → Local Network, turn on \(appName).")
                        primary("Try again on this \(deviceName)") {
                            journey.record(.recovery(.retryAfterHelp))
                            showModeHelp = false
                            reveal()
                        }
                    }.padding(24)
                }
                .navigationTitle("Developer Mode missing?").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showModeHelp = false } }
            }.presentationDetents([.large])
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
            developerModeInstructions
        case .welcome, .starting:
            VStack(spacing:18) {
                item("network","Local network","Tap Allow so SkyPhone can find this iPhone.")
                item("shield","VPN configuration","Tap Allow for local phone control. SkyPhone can replace your current VPN. If you need it for ChatGPT, live sessions may fail. Use a network where ChatGPT works without another VPN. Other internet traffic stays outside SkyPhone.")
            }.card()
        case .reveal:
            developerModeInstructions
        case .expired:
            VStack(alignment:.leading,spacing:14) {
                item("1.circle.fill","Get a new code","Tap the button below and wait for your new six-digit code.")
                item("2.circle.fill","Return to Settings","In Developer Mode, select “Pair with SkyPhone” again and enter the new code.")
            }.card()
        case .pair, .pairing:
            if let code = model.pairingCode, stage == .pairing {
                VStack(spacing:8) {
                    Text(verbatim:code)
                        .font(.system(size:40,weight:.bold,design:.monospaced))
                        .tracking(4).minimumScaleFactor(0.65).lineLimit(1)
                        .foregroundStyle(.blue)
                    if refreshedCode {
                        Text("In Settings, select “Pair with SkyPhone” again and enter the new code.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }.card()
            }
            if stage == .pair || model.pairingCode != nil {
                VStack(alignment:.leading,spacing:12) {
                    item("1.circle.fill","Open Settings","Go to Privacy & Security → Developer Mode.")
                    Button("Developer Mode missing?", action:retryDiscovery)
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight:44).padding(.leading,38)
                        .accessibilityHint("Tries to make Developer Mode appear in Settings.")
                    Divider()
                    item("2.circle.fill","Select SkyPhone","Under Other Devices, tap “Pair with SkyPhone”. Enter your device passcode if prompted.")
                    item("3.circle.fill","Enter the six-digit pairing code","Return to \(appName) when you’re done.")
                }.card()
            }
            if stage == .pair {
                primary("Start pairing") { pair() }
            } else if model.pairingCode != nil {
                Button("Restart pairing") {
                    journey.record(.recovery(.restartPairing))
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
                item("checkmark.circle.fill","Screen connected","SkyPhone can see this iPhone locally.")
                item("hand.tap.fill","Touch controls ready","Return to SkyPhone during a live session to stop it.")
            }.card()
        default: EmptyView()
        }
    }

    private var developerModeInstructions: some View {
        VStack(alignment:.leading,spacing:12) {
            if retriedDiscovery {
                item("1.circle.fill","Check Settings again","Reopen Settings → Privacy & Security → Developer Mode. If it appears, turn it on.")
            } else {
                item("1.circle.fill","Open Settings","Go to Privacy & Security → Developer Mode. Turn it on and follow the prompts.")
            }
            if !modeDisabled {
                if retriedDiscovery, let discoveryIssue {
                    Text(discoveryIssue).font(.footnote).foregroundStyle(.secondary).padding(.leading,38)
                }
                VStack(spacing:2) {
                    Button(action:retryDiscovery) {
                        Label {
                            Text("Try showing Developer Mode again")
                                .multilineTextAlignment(.center)
                        } icon: {
                            Image(systemName:"arrow.clockwise")
                                .symbolEffect(.rotate,value:revealRetries)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth:.infinity,minHeight:36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red:0.14,green:0.35,blue:0.88))
                    Button("Still missing?") {
                        journey.record(.recovery(.macHelp))
                        showModeHelp = true
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight:44)
                    .accessibilityHint("Shows Mac pairing steps and network settings.")
                }
            }
            Divider()
            item("2.circle.fill","Return to \(appName)", needsReplacementCode
                 ? "Your previous code expired. Once Developer Mode is on, tap Get a new code."
                 : "Tap Continue once Developer Mode is on.")
            if modeDisabled || retriedDiscovery || discoveryIssue != nil { reportButton }
        }.card()
    }

    private func retryDiscovery() {
        if stage == .pairing {
            guard model.pairing, !model.pairedNow, model.pairingCode != nil,
                  model.pairingAttempt?.canRetryDeveloperMode == true else { return }
            // A fresh pairing host owns a different challenge. Do not count
            // deliberate Developer Mode recovery as abandoning setup.
            model.pairingFailed(.developerModeRetry)
            needsReplacementCode = true
        }
        journey.record(.recovery(.discoveryRetry))
        retriedDiscovery = true
        revealRetries += 1
        reveal()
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
            primary("Continue") { journey.record(.step(.continued)); continueAfterModeCheck() }
        case .reveal:
            primary(needsReplacementCode ? "Get a new code" : "Continue") {
                journey.record(.step(.continued))
                if needsReplacementCode { journey.record(.recovery(.newCodeRequested)) }
                endDiscovery(continueSetup:true)
            }
        case .welcome:
            primary(returning ? "Reconnect" : "Continue") { begin() }
        case .expired:
            primary("Get a new code") {
                guard stage == .expired, !model.pairedNow else { return }
                journey.record(.recovery(.newCodeRequested))
                pair(refreshed:true)
            }
        case .ready:
            if offerNotifications, let continueToNotifications {
                primary("Continue", action:continueToNotifications)
            } else {
                primary("Done") { dismiss() }
            }
        case .failed:
            if let phone = missingImage {
                primary(preparationStep == nil ? "Prepare iPhone" : "Retry preparation") {
                    journey.record(.recovery(.preparePhone))
                    work = Task { await find(phone, prepareImage:true) }
                }
                Button("Check again without downloading") { journey.record(.recovery(.checkWithoutDownload)); begin() }
            } else {
                if openSettings { Button("Open SkyPhone settings") { journey.record(.recovery(.openSettings)); UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) } }
                if phoneCheck == .discovery && connectionSource == .saved && !retryPair {
                    Button("Pair again") {
                        journey.record(.recovery(.pairAgain))
                        begin(forcePair:true)
                    }.frame(minHeight:44)
                }
                primary(retryPair ? (connectionSource == .saved ? "Pair again" : "Get a new code") : "Try again") {
                    journey.record(.recovery(retryPair ? .pairAgain : .retry))
                    begin(forcePair:retryPair)
                }
            }
            reportButton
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
        let previous = work
        previous?.cancel()
        discoveryIssue = nil
        journey.record(.step(.mode))
        stage = .reveal
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            await model.prepare()
            guard !Task.isCancelled else { return }
            // Saved devices can load asynchronously during first preparation.
            if !retriedDiscovery && !needsModeCheck {
                stage = .welcome
                return
            }
            guard model.canStart, let name = try? await model.pairingServiceName(),
                  !Task.isCancelled, model.canStart else {
                if !Task.isCancelled { journey.record(.blocked(.discoveryUnavailable)); discoveryIssue = "Couldn’t start discovery. Check your connection and try again." }
                return
            }
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type:"_remotepairing-pairable-host._tcp", domain:"local."), using:parameters)
            browser.start(queue:.main)
            defer { browser.cancel() }
            model.startPairing(discoveryOnly:true)
            var visibleLocally = false
            let start = ContinuousClock.now
            while model.pairing && !Task.isCancelled {
                if !visibleLocally && model.advertising && browser.browseResults.contains(where: {
                    guard case let .service(found, _, _, _) = $0.endpoint else { return false }
                    return found == name
                }) {
                    visibleLocally = true
                    journey.record(.step(.visible))
                }
                if start.duration(to:.now) > .seconds(visibleLocally ? 120 : 20) { break }
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await model.cancelPairing()
            if !Task.isCancelled && !visibleLocally {
                journey.record(.blocked(.discoveryNotVisible))
                discoveryIssue = "Couldn’t find this device. Check Wi-Fi and Local Network access."
            }
        }
    }

    private func continueAfterModeCheck() {
        retriedDiscovery = false
        if needsReplacementCode {
            needsReplacementCode = false
            begin(forcePair:true, refreshed:true)
        } else if modeDisabled {
            modeDisabled = false
            begin()
        } else if needsModeCheck {
            completedModeStep = true
            stage = .welcome
        } else {
            begin()
        }
    }

    private func endDiscovery(continueSetup:Bool = false) {
        let previous = work
        previous?.cancel()
        stage = .starting
        work = Task {
            await previous?.value
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if continueSetup { continueAfterModeCheck() } else { stage = .welcome }
        }
    }

    private func disconnect() {
        work?.cancel()
        model.clearVPNWarning()
        model.localConnection.disconnect()
        stage = .welcome
        work = Task { await model.stop() }
    }

    private func begin(forcePair:Bool = false, refreshed:Bool = false) {
        phoneCheck = nil
        connectionSource = nil
        preparationStep = nil
        missingImage = nil
        stage = .starting
        openSettings = false
        retryPair = false
        // A timeout is shown immediately. Serialize a subsequent retry with
        // the previous transport shutdown, even when disconnect takes time.
        let previous = work
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            if model.hasSession || model.agentRun != nil || model.initialized { await model.stop() }
            guard !Task.isCancelled else { return }
            journey.record(.step(.vpn))
            do { try await model.connectLocalVPN() }
            catch {
                if !Task.isCancelled { journey.record(.blocked(.vpnFailed)); fail("Allow SkyPhone to add a VPN configuration. If another VPN is active, pause it first.") }
                return
            }
            guard !Task.isCancelled else { return }
            journey.record(.step(.connected))
            await model.prepare()
            guard !Task.isCancelled else { return }
            guard model.initialized else { journey.record(.blocked(.networkUnavailable)); fail("Turn on Wi-Fi and allow Local Network in SkyPhone’s settings.",settings:true); return }
            model.startDiscovery()
            if forcePair { pair(refreshed:refreshed) }
            else if model.devices.isEmpty { journey.record(.step(.pair)); stage = .pair }
            else if model.devices.count == 1 { await find(model.devices[0]) }
            else { journey.record(.step(.choose)); stage = .choose }
        }
    }

    private func pair(refreshed: Bool = false) {
        refreshedCode = refreshed
        journey.record(.step(.pairing))
        stage = .pairing
        guard model.canStart else { journey.record(.blocked(.busy)); fail("Please wait a moment and try again.",pair:true); return }
        model.startPairing(journey:journey)
        work = Task {
            while model.pairing {
                guard !Task.isCancelled else { return }
                if model.pairingAttempt?.expired() == true {
                    model.pairingFailed(.timedOut)
                    await model.cancelPairing()
                    break
                }
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard model.pairedNow, let selected = model.justPairedDevice else {
                switch model.pairingAttempt?.failure {
                case .backgroundExpired:
                    journey.record(.blocked(.backgroundExpired))
                    // Only replace an issued challenge, never a pending keychain write.
                    guard model.pairingAttempt?.canRefreshCode == true else {
                        fail("Pairing was interrupted. Try pairing again.",pair:true)
                        return
                    }
                    stage = .expired
                case .timedOut:
                    journey.record(.blocked(model.pairingAttempt?.phase == .starting ? .codeTimeout : .pairingTimeout))
                    if model.pairingAttempt?.canRefreshCode == true { stage = .expired; return }
                    fail(model.pairingAttempt?.phase == .starting
                         ? "SkyPhone couldn’t start pairing. Check Wi-Fi and Local Network access, then try again."
                         : "Pairing timed out. Get a new code, then select SkyPhone again in Developer Mode.",pair:true)
                case .connectionLost, .secureConnectionFailed:
                    journey.record(.blocked(model.pairingAttempt?.failure == .connectionLost ? .connectionLost : .secureConnectionFailed))
                    fail("The connection closed before pairing finished. Keep Wi-Fi on and select SkyPhone again with a new code.",pair:true)
                case .incorrectCode:
                    journey.record(.blocked(.incorrectCode))
                    fail("That code didn’t match. Select SkyPhone again and enter the new six-digit code.",pair:true)
                default:
                    explain("Pairing didn’t finish. Get a new code and select SkyPhone again in Developer Mode.",pair:true)
                }
                return
            }
            await find(selected, justPaired:true)
        }
    }

    private func find(_ selected: DeviceSummary, prepareImage: Bool = false, justPaired: Bool = false) async {
        preparationStep = nil
        missingImage = nil
        phoneCheck = nil
        let source: SetupJourney.ConnectionSource = prepareImage ? .preparation : (justPaired ? .newPairing : .saved)
        connectionSource = source
        preparingImage = prepareImage
        defer {
            preparingImage = false
        }
        journey.record(.step(.finding))
        if prepareImage { journey.record(.step(.prepare)) }
        while model.backgrounded {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        stage = .finding
        do {
            try Task.checkCancellation()
            try await model.waitForPhone(selected, preparingImage:prepareImage, check: { check in
                phoneCheck = check
                journey.record(.step(check.diagnosticStep))
            }) { step in
                phoneCheck = nil
                preparationStep = step
                journey.record(.step(step.diagnosticStep))
            }
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingAdvanced(.ready) }
            journey.record(.step(.ready))
            returning = true
            stage = .ready
            return
        } catch let issue as DiscoveryIssue {
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingFailed(.connectionFailed) }
            let reason: SetupJourney.Reason = switch issue {
            case .localNetworkDenied: .localNetworkDenied
            case .vpnDisconnected: .vpnFailed
            case .verificationRejected: .authenticationFailed
            case .verificationFailed: .secureConnectionFailed
            case .browserStopped: .discoveryUnavailable
            case .noResponse: source.discoveryFailure
            }
            journey.record(.blocked(reason))
            fail(issue.guidance, settings:issue == .localNetworkDenied || issue == .noResponse,
                 pair:issue == .verificationRejected)
            return
        } catch GlideReconnectError.busy {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(.busy))
            // The active preparation owns its connection and consent.
            fail("Phone control is busy. Wait for preparation to finish and try again.")
            return
        } catch {
            guard !Task.isCancelled else { return }
        }
        let failure = model.lastFailure
        if failure == nil, let check = phoneCheck, check != .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(check.failure))
            fail(check.rawValue + " timed out. " + check.recovery, settings:true)
            if model.hasSession || model.connecting { await model.stop() }
            return
        }
        if model.hasSession || model.connecting { await model.stop() }
        guard !Task.isCancelled else { return }
        let disclosure = "SkyPhone downloads Apple’s developer image (21 MB) from GitHub or jsDelivr, verifies it, and sends device identifiers to Apple for signing."
        // Discovery precedes connect(), which resets lastFailure. An earlier
        // attempt's transport error cannot explain this discovery timeout.
        if phoneCheck == .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(source.discoveryFailure))
            let hint = source == .saved ? "If you removed SkyPhone in Developer Mode, tap Pair again for a new code. Otherwise, check Wi-Fi and Local Network access and try again." : PhoneCheck.discovery.recovery
            fail("SkyPhone couldn’t find your paired iPhone. " + hint, settings:true)
            return
        }
        if let step = preparationStep,
           failure == .developerImageUnavailable || failure == .developerImageIncompatible ||
           failure == .connectionLost || failure == .deviceOffline || failure == nil {
            missingImage = selected
            journey.record(.blocked(step.diagnosticFailure))
            fail(step.activity + "\n" + step.recovery + "\n\n" + disclosure)
            return
        }
        if failure == .developerImageUnavailable {
            if justPaired { model.pairingFailed(.developerImage) }
            journey.record(.blocked(.imageRequired))
            missingImage = selected
            fail("Prepare “" + selected.name + "” for screen and touch control. " + disclosure + " You can also use Xcode on a Mac.")
            return
        }
        if justPaired { model.pairingFailed(.connectionFailed) }
        explain("SkyPhone couldn’t reach this iPhone. Keep Wi-Fi on, unlock your phone and check Local Network in SkyPhone’s settings.",settings:true)
    }

    private func fail(_ text:String,settings:Bool = false,pair:Bool = false) {
        issue = text; openSettings = settings; retryPair = pair; stage = .failed
    }

    private func explain(_ fallback:String,settings:Bool = false,pair:Bool = false) {
        let reason: SetupJourney.Reason = switch model.lastFailure {
        case .localNetworkDenied: .localNetworkDenied
        case .developerModeDisabled: .developerModeDisabled
        case .connectionLost: .connectionLost
        case .secureConnectionFailed: .secureConnectionFailed
        case .deviceOffline: .deviceOffline
        case .deviceLocked: .deviceLocked
        case .deviceBusy: .busy
        case .developerImageUnavailable: .imageRequired
        case .developerImageIncompatible: .imageIncompatible
        case .needsPairing: .needsPairing
        case .pairingTimedOut: .pairingTimeout
        case .pairingRejected: .pairingRejected
        case .incorrectPairingCode: .incorrectCode
        case .corruptPairingRecord: .corruptRecord
        case .peerAuthenticationFailed: .authenticationFailed
        case .decoderFailed, .mediaStalled: .mediaFailed
        default: pair ? .pairingFailed : .phoneUnreachable
        }
        journey.record(.blocked(reason))
        switch model.lastFailure {
        case .localNetworkDenied: fail("Turn on Local Network for SkyPhone, then come back and try again.",settings:true)
        case .developerModeDisabled:
            modeDisabled = true
            stage = .welcome
        case .deviceLocked: fail("Unlock this iPhone and try again.")
        case .deviceBusy: fail("End any other phone control session, then try again.")
        case .developerImageUnavailable,.developerImageIncompatible:
            fail("Reconnect your iPhone to Xcode on your Mac once to prepare it for control, then try again.")
        case .needsPairing,.pairingTimedOut,.pairingRejected,.incorrectPairingCode,.corruptPairingRecord,.peerAuthenticationFailed:
            fail("Start pairing again. Select SkyPhone in Developer Mode and enter the latest code.",pair:true)
        case .decoderFailed,.mediaStalled: fail("Hold this iPhone upright, unlock it and try again.")
        default: fail(fallback,settings:settings,pair:pair)
        }
    }
}

private extension View {
    func card() -> some View {
        padding(20).frame(maxWidth:.infinity).background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.07),radius:16,y:6)
    }
}

private extension PreparationStep {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .connecting: .connectingImage
        case .checking: .checkingImage
        case .download: .download
        case .verify: .verify
        case .identifiers: .identifiers
        case .signing: .signing
        case .transfer: .transfer
        case .confirm: .confirm
        case .controls: .controls
        }
    }

    // The last observed phase localizes the failure, not necessarily its root cause.
    var diagnosticFailure: SetupJourney.Reason {
        switch self {
        case .connecting: .phoneUnreachable
        case .checking: .imageCheckFailed
        case .download: .downloadFailed
        case .verify: .verificationFailed
        case .identifiers: .deviceCheckFailed
        case .signing: .signingFailed
        case .transfer: .transferFailed
        case .confirm: .confirmationFailed
        case .controls: .controlsFailed
        }
    }
}

private extension PhoneCheck {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .discovery: .locating
        case .connection: .opening
        case .firstFrame: .firstFrame
        case .freshFrame: .freshFrame
        case .touch: .touch
        case .controls: .controlGate
        }
    }

    var failure: SetupJourney.Reason {
        switch self {
        case .discovery: .discoveryStalled
        case .connection: .connectionStalled
        case .firstFrame: .firstFrameStalled
        case .freshFrame: .staleFrame
        case .touch: .touchStalled
        case .controls: .controlsStalled
        }
    }
}
