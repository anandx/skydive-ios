#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/check.swift" <<'SWIFT'
import Foundation
final class FixtureVault: SessionStorage {
    var saved: GlideSession?
    var writes: [GlideSession] = []
    func read() -> GlideSession? { saved }
    func write(_ session: GlideSession) throws {
        if session.accountID == "writeFailure" { throw GlideError("fixture") }
        writes.append(session)
        saved = session
    }
    func clear() throws { saved = nil }
}

final class AvailabilityStub: URLProtocol, @unchecked Sendable {
    static let resumeCheck = DispatchSemaphore(value:0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.url?.path == "/oauth/token" {
            if request.value(forHTTPHeaderField:"X-Reject-Fixture") == "yes" {
                respond(400,"")
                return
            }
            respond(200,#"{"access_token":"renewed"}"#)
            return
        }
        if request.url?.path == "/realtime/sd" {
            let key = request.value(forHTTPHeaderField:"ChatGPT-Account-Id")!
            precondition(request.timeoutInterval == 40)
            if key.hasPrefix("retry") {
                if request.value(forHTTPHeaderField:"Authorization") == "Bearer fixture" {
                    respond(401,"")
                    return
                }
                precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer renewed")
                switch key {
                case "retryOK": respond(200,#"{"transport":{"sdp":"answer"}}"#)
                case "retryDenied": respond(403,#"{"error":{}}"#)
                default: respond(401,"")
                }
                return
            }
            switch key {
            case "slowAnswer":
                client?.urlProtocol(self,didFailWithError:URLError(.timedOut))
                return
            case "yes", "404", "writeFailure": respond(403,#"{"error":{"message":"private"}} "#)
            case "detail": respond(403,#"{"detail":"private"}"#)
            case "other": respond(403,#"{"message":"private"}"#)
            case "html": respond(403,"  <!DOCTYPE HTML><html>private")
            case "expired":
                precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer renewed")
                respond(403,"<HTML>private")
            case "success": respond(200,#"{"transport":{"sdp":"answer"}}"#)
            case "limited": respond(429,#"{"error":{}}"#)
            default: respond(403,"private")
            }
            return
        }
        precondition(request.url?.absoluteString == "https://chatgpt.com/backend-api/tbo/primary")
        precondition(request.httpMethod == "GET" && request.httpBody == nil)
        let accountID = request.value(forHTTPHeaderField:"ChatGPT-Account-Id")!
        if accountID.hasPrefix("recover") {
            if request.value(forHTTPHeaderField:"Authorization") != "Bearer renewed" {
                precondition(accountID == "recover401", "Expired credential sent to access check")
                respond(401,"")
            } else {
                respond(accountID == "recover404" ? 404 : 200,#"{"selection":{"available":true}}"#)
            }
            return
        }
        let refreshed = accountID == "expired"
        if accountID == "401", request.value(forHTTPHeaderField:"Authorization") == "Bearer renewed" {
            respond(401,"")
            return
        }
        precondition(request.value(forHTTPHeaderField:"Authorization") == (refreshed ? "Bearer renewed" : "Bearer fixture"))
        precondition(request.value(forHTTPHeaderField:"X-OpenAI-Product-Sku") == "aeon")
        let key = request.value(forHTTPHeaderField:"ChatGPT-Account-Id")!
        if key == "held" {
            precondition(Self.resumeCheck.wait(timeout:.now()+5) == .success)
            respond(200,#"{"selection":{"available":true}}"#)
            return
        }
        if key == "blockedPage" {
            respond(403,"<html>private@example.com</html>")
            return
        }
        if key == "offline" {
            client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet))
            return
        }
        if key == "timeout" {
            client?.urlProtocol(self,didFailWithError:URLError(.timedOut))
            return
        }
        let body: String = switch key {
        case "yes", "plain", "success", "writeFailure": #"{"selection":{"available":true}}"#
        case "no": #"{"selection":{"available":false}}"#
        case "missing": #"{"selection":{}}"#
        case "wrongType": #"{"selection":{"available":1}}"#
        case "html": "<html>Proxy</html>"
        default: #"{"selection":{"available":false}}"#
        }
        respond(Int(key) ?? 200,body)
    }
    private func respond(_ status: Int, _ body: String) {
        let response = HTTPURLResponse(url:request.url!,statusCode:status,
                                       httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor final class FakeBrowser: LoginBrowser {
    enum Mode { case cancel, interrupt, unavailable, success }
    let mode: Mode
    var closed = 0
    var opened = 0
    var onClose: (@MainActor (Bool) -> Void)?
    var deliver: ((URL) -> Void)?
    init(_ mode: Mode) { self.mode = mode }
    func open(_ url: URL, onClose: @escaping @MainActor (Bool) -> Void) -> Bool {
        opened += 1
        self.onClose = onClose
        switch mode {
        case .cancel: onClose(true)
        case .interrupt: onClose(false)
        case .unavailable: return false
        case .success: deliver?(url)
        }
        return true
    }
    func close() {
        closed += 1
        // Model the cancellation emitted when dismissing a successful session.
        onClose?(true)
    }
}

@main struct Check {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AvailabilityStub.self]
        let http = URLSession(configuration:config)
        let cases: [String:SkydiveAvailability] = [
            "yes":.available, "no":.unavailable, "missing":.unknown, "wrongType":.unknown,
            "html":.unknown, "timeout":.unknown, "401":.unknown, "403":.unknown,
            "429":.unknown, "503":.unknown, "blockedPage":.unknown, "offline":.unknown,
            "302":.unknown, "400":.unknown, "404":.unknown, "409":.unknown, "422":.unknown, "418":.unknown
        ]
        let probeFailures: [String:SkydiveAvailability.Failure] = [
            "429":.rateLimited, "503":.server, "401":.unauthorized, "403":.forbidden,
            "blockedPage":.forbiddenHTML, "offline":.offline, "html":.html, "timeout":.timeout,
            "missing":.malformed, "wrongType":.malformed, "302":.redirect, "400":.badRequest, "404":.notFound, "409":.conflict, "422":.unprocessable, "418":.otherHTTP
        ]
        for (key, expected) in cases {
            let credentials = GlideSession(access:"fixture",refresh:nil,accountID:key,expires:nil)
            let account = GlideAccount(session:credentials,http:http)
            precondition(account.needsInitialCheck(returning:false))
            precondition(!account.needsInitialCheck(returning:true))
            let actual = await account.checkAccess()
            precondition(account.accessFailure == probeFailures[key],key)
            precondition(actual == expected, "Unexpected availability for " + key)
            precondition(!account.needsInitialCheck(returning:false) && !account.checkingAccess)
            precondition(account.needsAccessDecision == (expected != .available))
            account.continueWithoutCheck()
            precondition(account.needsAccessDecision == (expected == .unavailable))
            precondition(!account.skydiveAccessDenied)
            if expected == .unknown {
                let retried = await account.checkAccess()
                precondition(retried == .unknown && account.needsAccessDecision)
            }
        }
        // A restored sign-in can expire before the first ordinary Home check.
        for expiry: Date? in [nil, .distantPast, .distantFuture] {
            let vault = FixtureVault()
            vault.saved = GlideSession(access:"fixture",refresh:"refresh",accountID:"recover401",expires:expiry)
            let account = GlideAccount(session:vault.read(),http:http,vault:vault)
            let identity = account.signInID
            let result = await account.checkAccess()
            precondition(result == .available, "Normal access check failed to renew after 401")
            precondition(account.signInID == identity && !account.needsAccessDecision)
            precondition(vault.writes.count == 1 && vault.saved?.accountID == "recover401")
            precondition(vault.saved?.access == "renewed" && vault.saved?.refresh == "refresh")
        }
        for key in ["401","403","404","timeout"] {
            let vault = FixtureVault()
            vault.saved = GlideSession(access:"fixture",refresh:"refresh",accountID:key,expires:nil)
            let account = GlideAccount(session:vault.read(),http:http,vault:vault)
            let result = await account.checkAccess()
            precondition(result == .unknown && account.accessFailure == probeFailures[key])
            precondition(vault.writes.count == (key == "401" ? 1 : 0))
        }
        do {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [AvailabilityStub.self]
            config.httpAdditionalHeaders = ["X-Reject-Fixture":"yes"]
            let vault = FixtureVault()
            vault.saved = GlideSession(access:"fixture",refresh:"refresh",accountID:"recover401",expires:nil)
            let account = GlideAccount(session:vault.read(),http:URLSession(configuration:config),vault:vault)
            let result = await account.checkAccess()
            precondition(result == .unknown && account.accessFailure == .unauthorized)
            precondition(account.signedIn && vault.saved?.access == "fixture" && vault.writes.isEmpty)
        }
        for (key,status) in [("retryOK",200), ("retryDenied",403), ("retryUnauthorized",401)] {
            let vault = FixtureVault()
            let credentials = GlideSession(access:"fixture",refresh:"refresh",accountID:key,expires:nil)
            let account = GlideAccount(session:credentials,http:http,vault:vault)
            let trace = SessionConnection()
            do {
                let answer = try await account.answer("offer",width:1,height:1,pairedLaunchAvailable:false,trace:trace)
                precondition(status == 200 && answer == "answer")
            } catch {
                precondition(status != 200 && (error is SkydiveAccessDenied) == (status == 403))
            }
            precondition(trace.requestCount == 2 && trace.httpStatus == status && trace.refreshed)
            precondition(vault.writes.count == (status == 403 ? 2 : 1))
            precondition(vault.saved?.access == "renewed" && account.skydiveAccessDenied == (status == 403))
        }
        let expiredVault = FixtureVault()
        expiredVault.saved = GlideSession(access:"fixture",refresh:nil,accountID:"yes",expires:.distantPast,skydiveAccessDenied:true)
        let expired = GlideAccount(session:expiredVault.read(),http:http,vault:expiredVault)
        let expiredResult = await expired.recheckDeniedAccess()
        precondition(expiredResult == .unknown && expired.accessFailure == .unauthorized)
        precondition(expired.skydiveAccessDenied && expiredVault.saved?.skydiveAccessDenied == true)

        let refusedVault = FixtureVault()
        let refused = GlideAccount(session:GlideSession(access:"fixture",refresh:"refresh",accountID:"404",expires:nil),
                                   http:http,vault:refusedVault)
        let first = SessionConnection()
        do {
            _ = try await refused.answer("offer",width:1,height:1,pairedLaunchAvailable:false,trace:first)
            fatalError("Expected denial")
        } catch is SkydiveAccessDenied {}
        let inconclusive = await refused.recheckDeniedAccess()
        precondition(first.requestCount == 1 && first.httpStatus == 403)
        precondition(inconclusive == .unknown && refused.accessFailure == .notFound)
        precondition(refused.showSessionHelp && refused.skydiveAccessDenied && refusedVault.writes.count == 1)
        for key in ["recover404", "recover401", "recoverOK"] {
            let vault = FixtureVault()
            vault.saved = GlideSession(access:"fixture",refresh:"refresh",accountID:key,
                                       expires:key == "recover401" ? nil : .distantPast,skydiveAccessDenied:true)
            let account = GlideAccount(session:vault.read(),http:http,vault:vault)
            let result = await account.recheckDeniedAccess()
            precondition(vault.writes.first?.skydiveAccessDenied == true && vault.saved?.access == "renewed")
            precondition(vault.saved?.accountID == key)
            if key == "recover404" {
                precondition(result == .unknown && account.accessFailure == .notFound)
                precondition(account.skydiveAccessDenied && vault.writes.count == 1)
            } else {
                precondition(result == .available && !account.skydiveAccessDenied && vault.writes.count == 2)
            }
        }
        let denied = GlideAccount(session:GlideSession(access:"fixture",refresh:nil,accountID:"yes",
                                                       expires:nil,skydiveAccessDenied:true),http:http)
        let blocked = await denied.checkAccess()
        precondition(blocked == nil && denied.skydiveAccessDenied)
        // A saved 106 denial must survive failed checks. Only a manual, positive
        // check and a successful Keychain update allow a fresh session request.
        for (key, expected) in [("success",GlideAccount.DenialCheck.available), ("yes",.available),
                                ("timeout",.unknown), ("blockedPage",.unknown), ("401",.unknown), ("no",.unavailable), ("writeFailure",.saveFailed)] {
            let vault = FixtureVault()
            vault.saved = GlideSession(access:"fixture",refresh:"refresh",accountID:key,expires:nil,skydiveAccessDenied:true)
            let account = GlideAccount(session:vault.read(),http:http,vault:vault)
            precondition(!account.showSessionHelp)
            let result = await account.recheckDeniedAccess()
            precondition(result == expected)
            precondition(account.accessFailure == probeFailures[key],key)
            if key == "401" { precondition(vault.writes.count == 1 && vault.saved?.access == "renewed") }
            let allowed = expected == .available
            precondition(account.skydiveAccessDenied == !allowed && !account.checkingAccess)
            precondition((vault.saved?.skydiveAccessDenied == true) == !allowed)
            precondition(vault.saved?.refresh == "refresh" && vault.saved?.accountID == key)
            account.continueWithoutCheck()
            let trace = SessionConnection()
            do {
                let answer = try await account.answer("offer",width:1,height:1,pairedLaunchAvailable:false,trace:trace)
                precondition(key == "success" && answer == "answer")
                precondition(!account.showSessionHelp)
                let repeated = await account.recheckDeniedAccess()
                precondition(repeated == nil)
            } catch {
                precondition(error is SkydiveAccessDenied && account.skydiveAccessDenied)
                precondition(trace.httpStatus == (key == "yes" ? 403 : nil))
                precondition(account.showSessionHelp == (key == "yes"))
                precondition(trace.requestCount == (key == "yes" ? 1 : 0))
                if key == "yes" {
                    let deniedAgain = GlideAccount(session:vault.read(),http:http,vault:vault)
                    precondition(deniedAgain.skydiveAccessDenied && !deniedAgain.showSessionHelp)
                    let cleared = await account.recheckDeniedAccess()
                    precondition(cleared == .available && !account.showSessionHelp)
                    continue
                }
                precondition(vault.saved?.skydiveAccessDenied == true)
            }
        }
        // A concurrent tap cannot start a second check. Signing out during the
        // request must never resurrect the old credentials or clear a new denial.
        let staleVault = FixtureVault()
        staleVault.saved = GlideSession(access:"fixture",refresh:nil,accountID:"held",expires:nil,skydiveAccessDenied:true)
        let stale = GlideAccount(session:staleVault.read(),http:http,vault:staleVault)
        let pending = Task { @MainActor in await stale.recheckDeniedAccess() }
        let deadline = ContinuousClock.now.advanced(by:.seconds(4))
        while !stale.checkingAccess && ContinuousClock.now < deadline { await Task.yield() }
        precondition(stale.checkingAccess)
        let duplicate = await stale.recheckDeniedAccess()
        precondition(duplicate == nil)
        try stale.logout()
        AvailabilityStub.resumeCheck.signal()
        let staleResult = await pending.value
        precondition(staleResult == nil && staleVault.saved == nil && !stale.signedIn)
        for (code, category) in [("permission_denied","permission_denied"),("private@example.com","other")] {
            let trace = SessionConnection()
            trace.stage = .sessionAnswer
            trace.httpStatus = 403
            let body = Data(#"{"error":{"code":"\#(code)","message":"private"}}"#.utf8)
            _ = try? GlideAccount.sessionAnswer(from:body,status:403,trace:trace)
            precondition(trace.forbiddenProperties["session_403_code"] == category)
            precondition(!trace.forbiddenProperties.values.contains { $0.contains("private") })
        }
        for (key, shape, write) in [
            ("yes","jsonErrorObject","saved"), ("detail","jsonDetailString","saved"),
            ("writeFailure","jsonErrorObject","failed"), ("other","otherJSON","notAttempted"),
            ("html","html","notAttempted"),
            ("expired","html","notAttempted"), ("plain","unknown","notAttempted"),
            ("success","",""), ("limited","",""), ("slowAnswer","","")
        ] {
            let vault = FixtureVault()
            let credentials = GlideSession(access:"fixture",refresh:"fixture",accountID:key,
                                           expires:key == "expired" ? .distantPast : nil)
            let account = GlideAccount(session:credentials,http:http,vault:vault)
            if key == "yes" || key == "html" {
                _ = await account.checkAccess()
                account.continueWithoutCheck()
            }
            let attempt = SessionConnection()
            let locks = write == "saved" || write == "failed"
            do {
                let result = try await account.answer("offer",width:1,height:1,pairedLaunchAvailable:false,trace:attempt)
                precondition(key == "success" && result == "answer")
            } catch {
                attempt.record(error)
                precondition(key != "success" && (error is SkydiveAccessDenied) == locks)
            }
            if key == "slowAnswer" {
                precondition(attempt.answerTimedOut && attempt.requestCount == 1 && attempt.requestSeconds != nil)
            }

            precondition(account.skydiveAccessDenied == locks)
            precondition(!account.showSessionHelp)
            let recheck = !shape.isEmpty && !locks
            precondition(account.requiresAccessRecheck == recheck)
            if recheck {
                account.continueWithoutCheck()
                precondition(account.needsAccessDecision && account.availability == .unknown)
                let retryTrace = SessionConnection()
                do {
                    _ = try await account.answer("offer",width:1,height:1,pairedLaunchAvailable:false,trace:retryTrace)
                    fatalError("Unexpected retry")
                } catch {
                    precondition(retryTrace.stage == .authentication && retryTrace.httpStatus == nil)
                }
                _ = await account.checkAccess()
                precondition(account.requiresAccessRecheck == (key != "plain") && !account.skydiveAccessDenied)
                account.continueWithoutCheck()
                precondition(account.needsAccessDecision == (key != "plain"), key)
                if key == "html" {
                    precondition(account.accessFailure == .html)
                    let again = await account.checkAccess()
                    precondition(again == .unknown && account.requiresAccessRecheck)
                    let blockedTrace = SessionConnection()
                    do {
                        _ = try await account.answer("offer",width:1,height:1,pairedLaunchAvailable:false,trace:blockedTrace)
                        fatalError("Inconclusive recheck allowed a session")
                    } catch {
                        precondition(blockedTrace.httpStatus == nil)
                    }
                }
            }
            precondition((vault.saved?.skydiveAccessDenied == true) == (write == "saved"))
            if shape.isEmpty {
                precondition(attempt.forbiddenProperties.isEmpty)
                continue
            }
            precondition(attempt.forbiddenProperties == [
                "session_403_code":"missing", "session_403_body":shape, "session_403_denial_write":write,
                "session_403_availability":key == "yes" ? "available" : key == "html" ? "unknown" : "notChecked",
                "session_403_auth":key == "expired" ? "refreshed" : "original"
            ],key)
            attempt.stage = .authentication
            precondition(attempt.forbiddenProperties.isEmpty)
        }
        print("Session 403 diagnostics and manual recheck checks passed")
        http.invalidateAndCancel()
        print("Skydive availability request and response checks passed")
        let trace = SessionConnection()
        trace.stage = .realtimeRequest
        trace.record(URLError(.timedOut))
        precondition(trace.networkCode == -1001 && trace.audioCode == nil)
        let audio = SessionConnection()
        audio.stage = .audioSession
        audio.record(NSError(domain:NSOSStatusErrorDomain,code:-50))
        precondition(audio.audioCode == -50 && audio.networkCode == nil)
        precondition(ChatGPTReachability.isNetworkFailure(URLError(.cannotFindHost)))
        precondition(!ChatGPTReachability.isNetworkFailure(URLError(.cancelled)))
        precondition(!ChatGPTReachability.isNetworkFailure(SkydiveAccessDenied()))
        precondition(ChatGPTReachability.possibleConflict(before:.reachable,after:.unreachable))
        precondition(!ChatGPTReachability.possibleConflict(before:.unknown,after:.unreachable))
        precondition(!ChatGPTReachability.possibleConflict(before:.reachable,after:.reachable))
        precondition(!ChatGPTReachability.possibleConflict(before:.reachable,after:.unknown))
        for mode in [FakeBrowser.Mode.cancel, .interrupt, .unavailable] {
            let presenter = FakeBrowser(mode)
            let attempt = try BrowserLogin()
            let fallback = AsyncStream<Void>.makeStream()
            var fallbackCount = 0
            let job = Task {
                try await attempt.authorize(client:"fixture", browser:presenter) { url in
                    precondition(url.host == "auth.openai.com")
                    fallbackCount += 1
                    fallback.continuation.yield(())
                }
            }
            let deadline = Task {
                try await Task.sleep(for: .seconds(8))
                fatalError("Login lifecycle timed out")
            }
            if mode == .unavailable {
                for await _ in fallback.stream { job.cancel(); break }
            }
            defer { deadline.cancel(); fallback.continuation.finish() }
            do {
                _ = try await job.value
                fatalError("Unexpected login")
            } catch is CancellationError {
                precondition(mode != .interrupt)
            } catch {
                precondition(mode == .interrupt && error is GlideError)
            }
            precondition(fallbackCount == (mode == .unavailable ? 1 : 0))
            precondition(presenter.opened == 1 && presenter.closed == 1)
            try await Task.sleep(for:.milliseconds(100))
        }

        let session = try BrowserLogin()
        let url = session.authorizeURL(client:"fixture")
        let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
        func value(_ key:String) -> String { fields.first { $0.name == key }!.value! }
        precondition(url.host == "auth.openai.com")
        precondition(value("code_challenge_method") == "S256" && value("code_challenge").count == 43)
        precondition(value("redirect_uri") == BrowserLogin.redirect)
        let state = value("state")
        let watchdog = Task {
            try await Task.sleep(for:.seconds(8))
            fatalError("Loopback timed out")
        }
        let presenter = FakeBrowser(.success)
        presenter.deliver = { opened in
            precondition(URLComponents(url:opened,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="state"})?.value == state)
            Task {
                for (token,code) in [("unrelated","wrong"),(state,"fixture")] {
                    let callback = URL(string:BrowserLogin.redirect+"?state="+token+"&code="+code)!
                    _ = try? await URLSession.shared.data(from:callback)
                }
            }
        }
        let grant = try await session.authorize(client:"fixture", browser:presenter) { _ in
            fatalError("Unexpected second browser")
        }
        watchdog.cancel()
        precondition(presenter.closed == 1 && presenter.opened == 1)
        precondition(grant == "fixture")
        print("Browser sign-in loopback and state checks passed")

        let offerResponse = Data(#"{"transport":{"sdp":"fixture-answer"}}"#.utf8)
        for status in [200, 201] {
            let answer = try GlideAccount.sessionAnswer(from:offerResponse,status:status)
            precondition(answer == "fixture-answer")
        }

        let errorResponse = #"{"error":{"message":"Forbidden"}}"#
        let failures: [(Int, String, String)] = [
            (403, errorResponse, "ChatGPT declined this session (HTTP 403)."),
            (403, #"{"detail":"Forbidden"}"#, "ChatGPT declined this session (HTTP 403)."),
            (403, "<html>Forbidden</html>", "ChatGPT couldn’t verify this connection (HTTP 403)."),
            (401, errorResponse, "SkyPhone couldn’t verify your ChatGPT sign-in."),
            (429, #"{"error":{"code":"insufficient_quota","type":"rate_limit_error"}}"#, "ChatGPT reported a usage limit."),
            (429, #"{"error":{"code":"rate_limit_exceeded"}}"#, "ChatGPT is rate limiting session starts."),
            (429, errorResponse, "ChatGPT is rate limiting session starts."),
            (503, errorResponse, "SkyPhone couldn’t start the session (HTTP 503)."),
            (200, "invalid JSON", "SkyPhone couldn’t start the session (HTTP 200)."),
        ]
        for (status, body, message) in failures {
            do {
                _ = try GlideAccount.sessionAnswer(from:Data(body.utf8),status:status)
                fatalError("Expected session response HTTP \(status) to fail")
            } catch {
                precondition(error.localizedDescription.hasPrefix(message))
                precondition((error is SkydiveAccessDenied) == (status == 403 && body.hasPrefix("{")))
            }
        }
        let legacy = Data(#"{"access":"fixture"}"#.utf8)
        var stored = try JSONDecoder().decode(GlideSession.self,from:legacy)
        precondition(stored.skydiveAccessDenied == nil)
        stored.skydiveAccessDenied = true
        let roundTrip = try JSONDecoder().decode(GlideSession.self,from:JSONEncoder().encode(stored))
        precondition(roundTrip.skydiveAccessDenied == true)
        print("SkyPhone session access response checks passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/{SessionConnection,GlideAccount,AccountUsage,BrowserLogin}.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
