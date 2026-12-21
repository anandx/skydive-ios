import Foundation
import DeviceHubFFI
import DeviceHubCore
import DeviceHubMedia
import NetworkExtension

struct DDIDownloadFailure: Decodable {
    let file, mirror, error: String
    let attempt, duration_ms: Int
    let http_status: Int?
}

enum GlideReconnectError: Error {
    case tunnel, unavailable, choose, pairing, network, busy
}

enum DiscoveryIssue: String, Error {
    case vpnDisconnected, localNetworkDenied, verificationRejected, verificationFailed, browserStopped, noResponse

    var guidance: String {
        switch self {
        case .vpnDisconnected: "SkyPhone’s VPN disconnected. Pause any other VPN, then try again to reconnect SkyPhone."
        case .localNetworkDenied: "Allow Local Network for SkyPhone in Settings, then return and try again."
        case .verificationRejected: "Your iPhone rejected the saved pairing. In Phone control, pair again with a new code."
        case .verificationFailed: "SkyPhone found your iPhone but couldn’t verify the connection. Keep it unlocked with Wi-Fi on and try again."
        case .browserStopped: "Device discovery stopped. Keep SkyPhone open and try again to restart discovery."
        case .noResponse: "Your paired iPhone didn’t respond to discovery. Check Wi-Fi and Developer Mode, then try again. If you removed SkyPhone in Developer Mode, pair again."
        }
    }
}

enum PhoneCheck: String {
    case discovery = "Finding your paired iPhone"
    case connection = "Connecting to your paired iPhone"
    case firstFrame = "Waiting for the first screen image"
    case freshFrame = "Waiting for a fresh screen image"
    case touch = "Waiting for touch controls"
    case controls = "Checking screen layout and controls"

    var recovery: String {
        switch self {
        case .discovery, .connection:
            "Keep Wi-Fi on, check Local Network access in Settings and make sure SkyPhone’s VPN is connected."
        case .firstFrame, .freshFrame:
            "Unlock your iPhone and keep SkyPhone open. If the screen still doesn’t update, restart your iPhone."
        case .touch, .controls:
            "Unlock your iPhone and check that Developer Mode is on. If controls still don’t respond, restart your iPhone."
        }
    }
}

// These values match phone_ddi::Stage. Only the phase crosses the bridge.
enum PreparationStep: UInt8 {
    case connecting = 0, checking, download, verify, identifiers, signing, transfer, confirm, controls

    var activity: String {
        switch self {
        case .connecting: "Connecting to your iPhone"
        case .checking: "Checking the developer image"
        case .download: "Downloading the developer image"
        case .verify: "Verifying the download"
        case .identifiers: "Reading device information"
        case .signing: "Requesting Apple’s signature"
        case .transfer: "Installing the signed image"
        case .confirm: "Confirming installation"
        case .controls: "Checking screen and touch controls"
        }
    }

    var recovery: String {
        switch self {
        case .connecting:
            "Keep Wi-Fi on and this iPhone unlocked. Allow Local Network access for SkyPhone in Settings, then retry."
        case .checking, .identifiers:
            "Keep this iPhone unlocked with Wi-Fi on. Check that Developer Mode is still on, then retry."
        case .download:
            "SkyPhone couldn’t download all the files. Try another Wi-Fi network or a hotspot."
        case .verify:
            "SkyPhone couldn’t verify the files and stopped before installation. Try another network or check for a SkyPhone update."
        case .signing:
            "SkyPhone couldn’t get a signature from Apple. Try another network or retry later."
        case .transfer, .confirm:
            "Keep this iPhone unlocked and SkyPhone open. Retry to check whether the image installed before downloading again."
        case .controls:
            "Keep this iPhone unlocked and retry. If controls still don’t respond, restart your iPhone and try again."
        }
    }
}

@MainActor extension ProbeModel {
    var pendingPhoneCheck: PhoneCheck? {
        guard hasSession else { return .connection }
        guard let frame = latestFrame else { return .firstFrame }
        guard (0...1.5).contains(-frame.metadata.receivedAt.timeIntervalSinceNow) else { return .freshFrame }
        guard inputReady else { return .touch }
        return phoneReady ? nil : .controls
    }

    var readyToStream: Bool {
        guard phoneReady, let frame = latestFrame else { return false }
        return (0...1.5).contains(-frame.metadata.receivedAt.timeIntervalSinceNow)
    }

    // Called only following an explicit Start. Never start pairing here.
    func restorePhone() async throws {
        try Task.checkCancellation()
        if readyToStream { return }
        guard agentRun?.active != true, !pairing else { throw GlideReconnectError.busy }
        // Allow a returning foreground session to deliver its next frame.
        for _ in 0..<10 where closing || hasSession || connecting {
            try await Task.sleep(for:.milliseconds(150))
            if readyToStream { return }
        }
        guard !closing else { throw GlideReconnectError.busy }
        // Stop already closed the transport. Keep the idle paired client.
        if hasSession || connecting || discoveryActive { await stop() }
        try Task.checkCancellation()
        do { try await connectLocalVPN() }
        catch { try Task.checkCancellation(); throw GlideReconnectError.tunnel }
        try Task.checkCancellation()
        await prepare()
        try Task.checkCancellation()
        guard initialized else { throw GlideReconnectError.network }
        startDiscovery()
        let saved = UserDefaults.standard.string(forKey:"glide.lastPhone")
        for _ in 0..<60 where devices.isEmpty {
            try await Task.sleep(for:.milliseconds(40))
        }
        try Task.checkCancellation()
        guard !devices.isEmpty else { throw GlideReconnectError.pairing }
        let selected: DeviceSummary
        if let saved, let match = devices.first(where:{ $0.id.rawValue == saved }) {
            selected = match
        } else if saved == nil && devices.count == 1 {
            // Upgrade from builds that saved only the connected-once flag.
            selected = devices[0]
        } else {
            throw GlideReconnectError.choose
        }
        do {
            try await waitForPhone(selected)
        } catch {
            if !closing && (hasSession || connecting) { await stop() }
            throw error
        }
    }

    func waitForPhone(_ selected: DeviceSummary, preparingImage: Bool = false,
                      check: (PhoneCheck) -> Void = { _ in },
                      progress: (PreparationStep) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        var token: UInt64 = 0
        if preparingImage {
            token = selected.id.rawValue.withCString { skyphone_prepare_ddi($0) }
            guard token != 0 else { throw GlideReconnectError.busy }
            progress(.connecting)
            startDiscovery()
        }
        var lastCheck: PhoneCheck?
        func report(_ stage: PhoneCheck?) {
            guard let stage, stage != lastCheck else { return }
            lastCheck = stage
            check(stage)
        }
        report(.discovery)
        let probe = phoneNetworkProbe()
        defer { probe.stop() }
        let id = selected.id.rawValue
        let baseline = await verification(for: id)?.0 ?? 0
        let started = ContinuousClock.now
        var restarted = false
        var verifiedAttempt = false
        var nextCheck = started
        func blocked(_ issue: DiscoveryIssue) -> DiscoveryIssue {
            SkyPhoneAnalytics.discovery(issue.rawValue, restarted: restarted)
            return issue
        }
        var requested = false
        var previous: PreparationStep?
        var buffer = [UInt8]()
        func updateProgress() {
            guard requested, token != 0 else { return }
            if buffer.isEmpty { buffer = [UInt8](repeating:0, count:512) }
            while true {
                let count = buffer.withUnsafeMutableBufferPointer {
                    skyphone_ddi_failure(token, $0.baseAddress, $0.count)
                }
                guard count > 0 else { break }
                if let failure = try? JSONDecoder().decode(DDIDownloadFailure.self, from:Data(buffer.prefix(count))) {
                    SkyPhoneAnalytics.downloadFailed(failure)
                }
            }
            guard let step = PreparationStep(rawValue: skyphone_ddi_stage(token)),
                  step != previous else { return }
            previous = step
            progress(step)
        }
        defer {
            if token != 0 {
                // A failure may arrive between polls. Read it before releasing ownership.
                if !Task.isCancelled { updateProgress() }
                skyphone_finish_ddi(token)
            }
        }
        var deadline = started.advanced(by: .seconds(25))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if requested {
                updateProgress()
                if !preparingImage || hasSession { report(pendingPhoneCheck) }
            }
            if requested && readyToStream {
                UserDefaults.standard.set(selected.id.rawValue,forKey:"glide.lastPhone")
                UserDefaults.standard.set(true,forKey:"glide.connectedOnce")
                return
            }
            if !requested, !backgrounded, canStart, discoveryActive,
               let target = devices.first(where:{ $0.id == selected.id && $0.reachability == .reachable }) {
                if preparingImage && !skyphone_arm_ddi(token) { throw GlideReconnectError.busy }
                report(.connection)
                connect(to:target)
                requested = true
                probe.stop()
                // A late discovery still gets the full connection budget.
                deadline = ContinuousClock.now.advanced(by: .seconds(preparingImage ? 270 : 25))
                if restarted { SkyPhoneAnalytics.discovery("rediscovered", restarted: true) }
            }
            if !requested, !backgrounded, ContinuousClock.now >= nextCheck {
                nextCheck = ContinuousClock.now.advanced(by: .milliseconds(250))
                let result = await verification(for: id)
                try Task.checkCancellation()
                if probe.denied { throw blocked(.localNetworkDenied) }
                if let (sequence, outcome) = result, sequence > baseline {
                    if outcome == "rejected" { throw blocked(.verificationRejected) }
                    verifiedAttempt = outcome == "failed"
                }
                if !restarted, canStart, !discoveryActive || ContinuousClock.now >= started.advanced(by: .seconds(8)) {
                    restarted = true
                    SkyPhoneAnalytics.discovery("restart", restarted: true)
                    try await restartPhoneDiscovery()
                }
            }
            if requested && !connecting && !hasSession { break }
            if requested && readyToStream { continue }
            try await Task.sleep(for:.milliseconds(40))
        }
        if !requested {
            if probe.denied { throw blocked(.localNetworkDenied) }
            if localConnection.status != .connected { throw blocked(.vpnDisconnected) }
            if verifiedAttempt { throw blocked(.verificationFailed) }
            throw blocked(discoveryActive ? .noResponse : .browserStopped)
        }
        throw GlideReconnectError.unavailable
    }
}
