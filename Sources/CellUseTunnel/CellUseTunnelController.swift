#if os(iOS)
import Foundation
import Darwin
@preconcurrency import NetworkExtension

/// Host-app controller. Retain one instance per embedded provider identifier.
/// Starting the VPN does not establish pairing or a developer-service session.
@MainActor
public final class CellUseTunnelController {
    public let providerBundleIdentifier: String
    private var manager: NETunnelProviderManager?
    private var busy = false
    private var cancelled = false
    /// Changes only when an explicit connect starts our own tunnel. Reading
    /// the initial status alone misses profiles already running at cold launch.
    public private(set) var manualStartGeneration: UInt64 = 0

    public init(providerBundleIdentifier: String) {
        self.providerBundleIdentifier = providerBundleIdentifier
    }

    private var sharedRoute: ExistingLocalRoute.Route?
    public var usingExistingRoute: Bool { sharedRoute != nil }
    public var status: NEVPNStatus {
        if let sharedRoute { return ExistingLocalRoute.current() == sharedRoute ? .connected : .disconnected }
        return manager?.connection.status ?? .invalid
    }

    // Compare only a previously working local route. A random utun interface
    // doesn't identify a VPN, and an intentionally stopped profile is normal.
    private var previousRoute: ExistingLocalRoute.Route?

    /// Optional local QA sink. Only state labels, never interface or peer identifiers.
    public var routeDiagnostic: ((String) -> Void)?

    public func forgetRoute() {
        routeDiagnostic?("forget saved=\(previousRoute != nil)")
        previousRoute = nil
    }

    public func rememberRoute() {
        defer { routeDiagnostic?("remember saved=\(previousRoute != nil) status=\(status) busy=\(busy) cancelled=\(cancelled)") }
        // Keep an unresolved baseline across a second quick background trip.
        guard previousRoute == nil, !busy, !cancelled, status == .connected else { return }
        previousRoute = ExistingLocalRoute.current()
    }

    public func returnedToDifferentRoute() -> Bool {
        guard let previousRoute, !busy, !cancelled else { return false }
        let state = status
        let current = ExistingLocalRoute.current()
        routeDiagnostic?("sample status=\(state) present=\(current != nil) same=\(current == previousRoute)")
        guard state == .disconnected || current != previousRoute else { return false }
        forgetRoute()
        return true
    }

    /// iOS may retire a route several seconds after foregrounding. Only read
    /// local state, with no traffic, tunnel changes or unbounded polling.
    public func observeReturningRoute() async -> Bool {
        guard previousRoute != nil, !Task.isCancelled else { return false }
        routeDiagnostic?("observe")
        defer { routeDiagnostic?("end saved=\(previousRoute != nil) cancelled=\(Task.isCancelled)") }
        if returnedToDifferentRoute() { return true }
        for delay in [250, 750, 1000, 2000, 2000, 2000, 2000] {
            do { try await Task.sleep(for: .milliseconds(delay)) }
            catch { return false }
            guard previousRoute != nil, !Task.isCancelled else { return false }
            if returnedToDifferentRoute() { return true }
        }
        return false
    }

    /// Called only during an explicit retry, after the old phone client stops.
    /// Confirm a failed round trip on the same route before touching our VPN.
    public func repairLocalRoute(eligible: @MainActor () -> Bool) async throws {
        guard !busy, !cancelled, sharedRoute == nil, status == .connected, eligible(),
              let route = ExistingLocalRoute.current(),
              route.address == inet_addr(TunnelConfiguration.standard.interfaceAddress),
              try ExistingLocalRoute.activeTunnels() == [route.index],
              await ExistingLocalRoute.verify() == nil else { return }
        try Task.checkCancellation()
        guard eligible(), ExistingLocalRoute.current() == route else { return }
        _ = try await renewStalledRoute(until: .now.advanced(by: .seconds(8)), eligible: eligible)
    }

    /// Saves the profile (iOS can ask for consent), starts it, and waits for connected.
    /// The timeout covers tunnel startup, not time spent in the system consent dialog.
    public func connect(configuration: TunnelConfiguration = .standard,
                        displayName: String = "cell-use local connection",
                        confirmSwitch: @MainActor () async -> Bool = { false }) async throws {
        guard !busy else { throw TunnelError.operationInProgress }
        guard !providerBundleIdentifier.isEmpty else { throw TunnelError.invalidConfiguration }
        busy = true
        cancelled = false
        routeDiagnostic?("connect")
        forgetRoute()
        defer { busy = false }

        sharedRoute = nil
        let saved = try await NETunnelProviderManager.loadAllFromPreferences()
        try checkCancellation()
        let matches = saved.filter {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                == providerBundleIdentifier
        }
        guard matches.count <= 1 else { throw TunnelError.invalidConfiguration }
        let manager = matches.first ?? NETunnelProviderManager()
        self.manager = manager
        // A previous connection can still be stopping when the host retries.
        // Wait for that same profile rather than asking the user to retry again.
        if manager.connection.status == .disconnecting {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while manager.connection.status == .disconnecting {
                try checkCancellation()
                guard ContinuousClock.now < deadline else { throw TunnelError.connectionTimedOut }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        guard let approval = try await VPNRoutePolicy.resolve(
            candidates: ExistingLocalRoute.activeTunnels,
            reuse: {
                try self.checkCancellation()
                if try await self.reuseOwnProfile(manager, matching: configuration) { return true }
                guard configuration == .standard else { return false }
                let shared = await ExistingLocalRoute.verify()
                try self.checkCancellation()
                // Status can change while the round-trip probe is in flight.
                if try await self.reuseOwnProfile(manager, matching: configuration) { return true }
                guard let shared else { return false }
                self.sharedRoute = shared
                return true
            },
            resumeSelected: { observed in
                guard configuration == .standard, self.canResume(manager) else { return false }
                try await manager.loadFromPreferences()
                try self.checkCancellation()
                // iOS permits only one enabled enterprise VPN. A Personal VPN can
                // coexist, so also check that it does not route the only /32 we add.
                // Never re-enable a profile, save preferences or fall through to a
                // switch on a failed start. A new interface requires a fresh decision.
                guard self.canResume(manager), try ExistingLocalRoute.activeTunnels() == observed
                else { throw TunnelError.configurationInUse }
                guard ExistingLocalRoute.peerUsesPhysicalInterface() else { return false }
                try await self.startManualTunnel(manager)
                return true
            },
            confirm: confirmSwitch
        ) else { return }
        try checkCancellation()
        guard approval.permits(try ExistingLocalRoute.activeTunnels()) else { throw TunnelError.configurationInUse }
        let tunnel = NETunnelProviderProtocol()
        tunnel.providerBundleIdentifier = providerBundleIdentifier
        tunnel.serverAddress = configuration.deviceAddress
        tunnel.providerConfiguration = configuration.providerValues
        tunnel.disconnectOnSleep = false
        manager.protocolConfiguration = tunnel
        manager.localizedDescription = displayName
        manager.isEnabled = true
        manager.isOnDemandEnabled = false
        try await manager.saveToPreferences()
        try checkCancellation()
        // Reload the saved configuration before requesting its connection.
        try await manager.loadFromPreferences()
        try checkCancellation()
        // iOS can spend an arbitrary time in the profile permission dialog.
        guard approval.permits(try ExistingLocalRoute.activeTunnels()) else { throw TunnelError.configurationInUse }
        try await startManualTunnel(manager)
    }

    private func canResume(_ manager: NETunnelProviderManager) -> Bool {
        guard manager.connection.status == .disconnected, manager.isEnabled,
              !manager.isOnDemandEnabled,
              let tunnel = manager.protocolConfiguration as? NETunnelProviderProtocol,
              tunnel.providerBundleIdentifier == providerBundleIdentifier,
              tunnel.serverAddress == TunnelConfiguration.standard.deviceAddress,
              !tunnel.disconnectOnSleep, !tunnel.includeAllNetworks,
              (try? TunnelConfiguration(providerValues: tunnel.providerConfiguration)) == .standard
        else { return false }
        return true
    }

    private func startManualTunnel(_ manager: NETunnelProviderManager) async throws {
        try checkCancellation()
        try manager.connection.startVPNTunnel()
        manualStartGeneration &+= 1
        do {
            try await waitUntilConnected(manager)
        } catch {
            let generation = manualStartGeneration
            await ManualTunnelCleanup.stop(
                ownsStart: { !self.cancelled && self.manager === manager && self.manualStartGeneration == generation },
                connecting: { manager.connection.status == .connecting },
                stop: { manager.connection.stopVPNTunnel() }
            )
            throw error
        }
    }

    private func reuseOwnProfile(_ manager: NETunnelProviderManager,
                                 matching configuration: TunnelConfiguration) async throws -> Bool {
        switch manager.connection.status {
        case .connected, .connecting, .reasserting:
            let tunnel = manager.protocolConfiguration as? NETunnelProviderProtocol
            guard tunnel?.providerBundleIdentifier == providerBundleIdentifier,
                  (try? TunnelConfiguration(providerValues: tunnel?.providerConfiguration)) == configuration
            else { throw TunnelError.configurationInUse }
            try await waitUntilConnected(manager)
            return true
        case .disconnecting: throw TunnelError.operationInProgress
        default: return false
        }
    }

    /// Renew only our own still-connected, standard, manually started route.
    /// Never rewrite preferences, displace another VPN or restart after Stop.
    public func renewStalledRoute(until deadline: ContinuousClock.Instant,
                                  eligible: @MainActor () -> Bool) async throws -> Bool {
        try checkCancellation()
        guard sharedRoute == nil, !busy, let manager, manager.isEnabled, !manager.isOnDemandEnabled,
              let tunnel = manager.protocolConfiguration as? NETunnelProviderProtocol,
              tunnel.providerBundleIdentifier == providerBundleIdentifier,
              (try? TunnelConfiguration(providerValues:tunnel.providerConfiguration)) == .standard,
              manager.connection.status == .connected, eligible(),
              ContinuousClock.now.advanced(by:.seconds(2)) < deadline,
              let own = ExistingLocalRoute.current(),
              own.address == inet_addr(TunnelConfiguration.standard.interfaceAddress),
              try ExistingLocalRoute.activeTunnels() == [own.index] else { return false }
        busy = true
        defer { busy = false }
        manager.connection.stopVPNTunnel()
        while manager.connection.status != .disconnected {
            try checkCancellation()
            guard eligible(), ContinuousClock.now < deadline,
                  manager.connection.status != .invalid else { throw TunnelError.connectionStopped }
            try await Task.sleep(for:.milliseconds(100))
        }
        try checkCancellation()
        guard eligible(), ContinuousClock.now < deadline, try ExistingLocalRoute.activeTunnels().isEmpty
        else { throw TunnelError.connectionStopped }
        try manager.connection.startVPNTunnel()
        do {
            try await waitUntilConnected(manager, until:deadline, eligible:eligible)
            return true
        } catch {
            manager.connection.stopVPNTunnel()
            throw error
        }
    }

    /// Recover a tunnel lost during an active connection request. Never create,
    /// enable, or rewrite a profile, or reverse an explicit disconnect.
    public func recoverInterruptedStart(eligible: @MainActor () -> Bool) async throws -> Bool {
        try checkCancellation()
        guard sharedRoute == nil, !busy, eligible(), let manager else { return false }
        busy = true
        defer { busy = false }
        try await manager.loadFromPreferences()
        try checkCancellation()
        // The caller may have left setup while preferences were loading.
        guard eligible(), manager.isEnabled, !manager.isOnDemandEnabled,
              let tunnel = manager.protocolConfiguration as? NETunnelProviderProtocol,
              tunnel.providerBundleIdentifier == providerBundleIdentifier,
              (try? TunnelConfiguration(providerValues:tunnel.providerConfiguration)) == .standard
        else { return false }
        switch manager.connection.status {
        case .connected: return true
        case .disconnected:
            // Automatic recovery has no current user decision.
            guard try ExistingLocalRoute.activeTunnels().isEmpty else { return false }
            try manager.connection.startVPNTunnel()
        case .connecting, .reasserting: break
        default: return false
        }
        try await waitUntilConnected(manager)
        return true
    }

    /// Stops only the profile selected by this controller, including pending startup.
    public func disconnect() {
        cancelled = true
        routeDiagnostic?("disconnect")
        forgetRoute()
        if sharedRoute != nil { sharedRoute = nil; return }
        manager?.connection.stopVPNTunnel()
    }

    private func checkCancellation() throws {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
    }

    private func waitUntilConnected(_ manager: NETunnelProviderManager,
                                    until limit: ContinuousClock.Instant? = nil,
                                    eligible: @MainActor () -> Bool = { true }) async throws {
        let clock = ContinuousClock()
        let deadline = limit ?? clock.now.advanced(by: .seconds(15))
        var sawStarting = false
        while clock.now < deadline {
            try checkCancellation()
            guard eligible() else { throw CancellationError() }
            switch manager.connection.status {
            case .connected: return
            case .connecting, .reasserting: sawStarting = true
            case .invalid, .disconnecting: throw TunnelError.connectionStopped
            case .disconnected:
                if sawStarting { throw TunnelError.connectionStopped }
            @unknown default: throw TunnelError.connectionStopped
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw TunnelError.connectionTimedOut
    }
}
#endif

@MainActor
enum ManualTunnelCleanup {
    // An immediate stop during provider startup can leave the extension alive.
    // Only the cancelled manual start may settle. The controller stays busy,
    // and explicit Disconnect stops immediately and revokes ownership.
    static func stop(
        ownsStart: @escaping @MainActor () -> Bool,
        connecting: @escaping @MainActor () -> Bool,
        pause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(50)) },
        stop: () -> Void
    ) async {
        if Task.isCancelled && ownsStart() && connecting() {
            // An unstructured task lets cleanup sleep despite caller cancellation.
            // Await it here so no delayed stop can outlive the operation.
            await Task { @MainActor in
                for _ in 0..<12 {
                    guard ownsStart(), connecting() else { return }
                    await pause()
                }
            }.value
        }
        if ownsStart() { stop() }
    }
}
