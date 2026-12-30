import Testing
@testable import CellUseTunnel

@Suite @MainActor
struct ManualTunnelCleanupTests {
    @MainActor final class Fixture {
        var generation = 1
        var disconnected = false
        var connecting = true
        var pauses = 0
        var stops: [Int] = []

        func run(cancel: Bool = true, onPause: @escaping @MainActor () -> Void = {}) async {
            let task = Task { @MainActor in
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                await ManualTunnelCleanup.stop(
                    ownsStart: { !self.disconnected && self.generation == 1 },
                    connecting: { self.connecting },
                    pause: {
                        #expect(!Task.isCancelled)
                        self.pauses += 1
                        onPause()
                    },
                    stop: { self.stops.append(self.generation) }
                )
                #expect(Task.isCancelled == cancel)
            }
            await task.value
        }
    }

    @Test func stopsOnceWhenSettled() async {
        let f = Fixture()
        await f.run { if f.pauses == 2 { f.connecting = false } }
        #expect(f.pauses == 2 && f.stops == [1])
    }

    @Test func stalledStartHasBoundedWait() async {
        let f = Fixture()
        await f.run()
        #expect(f.pauses == 12 && f.stops == [1])
    }

    @Test func disconnectAndReplacementRevokeCleanup() async {
        let f = Fixture()
        await f.run { f.disconnected = true }
        #expect(f.pauses == 1 && f.stops.isEmpty)
        let g = Fixture()
        await g.run { g.generation += 1 }
        #expect(g.pauses == 1 && g.stops.isEmpty)
    }

    @Test func ordinaryErrorsAndSettledProfilesStopImmediately() async {
        let f = Fixture()
        await f.run(cancel: false)
        #expect(f.pauses == 0 && f.stops == [1])
        let g = Fixture()
        g.connecting = false
        await g.run()
        #expect(g.pauses == 0 && g.stops == [1])
    }
}
