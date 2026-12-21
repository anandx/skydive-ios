import Testing
import PhoneProbeCore

@Test(arguments: [10, 20, 25, 45, 60, 119])
func codeEntryDoesNotCancelSaving(seconds: Int) {
    let start = ContinuousClock.now
    var attempt = PairingAttempt(now: start)
    let shown = start + .seconds(18)
    #expect(attempt.advance(to: .codeShown, now: shown) == true)
    let connected = shown + .seconds(seconds)
    #expect(!attempt.expired(at: connected))
    #expect(attempt.advance(to: .peerConnected, now: connected) == true)
    let saving = connected + .seconds(seconds)
    #expect(!attempt.expired(at: saving))
    #expect(attempt.advance(to: .saving, now: saving) == true)
    #expect(!attempt.expired(at: saving + .seconds(30)))
    #expect(attempt.advance(to: .saved, now: saving + .seconds(30)) == true)
    #expect(attempt.advance(to: .ready, now: saving + .seconds(31)) == true)
    #expect(attempt.fail(.backgroundExpired) == false)
}

@Test func deadlinesAreBoundedAndRetriesStartFresh() {
    let start = ContinuousClock.now
    var attempt = PairingAttempt(now: start)
    #expect(attempt.expired(at: start + .seconds(20)))
    #expect(attempt.fail(.timedOut) == true)
    #expect(attempt.advance(to: .codeShown) == false)
    attempt = PairingAttempt(now: start)
    #expect(attempt.advance(to: .codeShown, now: start) == true)
    #expect(attempt.expired(at: start + .seconds(120)))
    #expect(attempt.advance(to: .peerConnected, now: start + .seconds(5)) == true)
    #expect(attempt.advance(to: .peerConnected, now: start + .seconds(100)) == false)
    #expect(attempt.expired(at: start + .seconds(125)))
    #expect(attempt.fail(.backgroundExpired) == true)
    #expect(attempt.fail(.transport) == false)
    #expect(attempt.failure == .backgroundExpired)
    #expect(attempt.advance(to: .saving) == false)
    #expect(!attempt.expired(at: start + .seconds(130)))
}

@Test func savingWithoutSecondCallbackDoesNotReuseStartupTimeout() {
    let start = ContinuousClock.now
    var attempt = PairingAttempt(now: start)
    #expect(attempt.advance(to: .codeShown, now: start + .seconds(1)) == true)
    #expect(attempt.advance(to: .saving, now: start + .seconds(25)) == true)
    #expect(!attempt.expired(at: start + .milliseconds(25_250)))
    #expect(attempt.advance(to: .saved, now: start + .seconds(26)) == true)
    #expect(attempt.fail(.connectionFailed) == true)
    #expect(attempt.phase == .saved)
    #expect(attempt.advance(to: .ready) == false)
}

@Test func refreshOnlyAfterAnIssuedCodeExpires() {
    for phase in [PairingAttempt.Phase.starting, .codeShown, .peerConnected, .saving, .saved] {
        for reason in [PairingAttempt.Failure.cancelled, .developerModeRetry, .backgroundExpired, .rejected, .timedOut] {
            var attempt = PairingAttempt()
            for step in [PairingAttempt.Phase.codeShown, .peerConnected, .saving, .saved] {
                if attempt.phase == phase { break }
                #expect(attempt.advance(to: step) == true)
            }
            let waiting = phase == .codeShown || phase == .peerConnected
            #expect(attempt.canRetryDeveloperMode == waiting)
            #expect(!attempt.canRefreshCode)
            #expect(attempt.fail(reason) == true)
            #expect(!attempt.canRetryDeveloperMode)
            let eligible = (reason == .backgroundExpired || reason == .timedOut) && (phase == .codeShown || phase == .peerConnected)
            #expect(attempt.canRefreshCode == eligible)
        }
    }
}
