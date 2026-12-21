#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/check.swift" <<'SWIFT'
import Foundation
final class FixtureVault: SessionStorage {
    var saved: GlideSession?
    func read() -> GlideSession? { saved }
    func write(_ session: GlideSession) throws {
        if session.accountID == "writeFailure" { throw GlideError("fixture") }
        saved = session
    }
    func clear() throws { saved = nil }
}

final class AvailabilityStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.url?.path == "/oauth/token" {
            respond(200,#"{"access_token":"renewed"}"#)
            return
        }
        if request.url?.path == "/realtime/sd" {
            let key = request.value(forHTTPHeaderField:"ChatGPT-Account-Id")!
            switch key {
            case "yes", "writeFailure": respond(403,#"{"error":{"message":"private"}} "#)
            case "detail": respond(403,#"{"detail":"private"}"#)
            case "other": respond(403,#"{"message":"private"}"#)
            case "html": respond(403,"  <!DOCTYPE HTML><html>private")
            case "retry" where request.value(forHTTPHeaderField:"Authorization") == "Bearer fixture":
                respond(401,"")
            case "retry", "expired":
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
        precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer fixture")
        precondition(request.value(forHTTPHeaderField:"X-OpenAI-Product-Sku") == "aeon")
        let key = request.value(forHTTPHeaderField:"ChatGPT-Account-Id")!
        if key == "timeout" {
            client?.urlProtocol(self,didFailWithError:URLError(.timedOut))
            return
        }
        let body: String = switch key {
        case "yes": #"{"selection":{"available":true}}"#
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

@main struct Check {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AvailabilityStub.self]
        let http = URLSession(configuration:config)
        let cases: [String:SkydiveAvailability] = [
            "yes":.available, "no":.unavailable, "missing":.unknown, "wrongType":.unknown,
            "html":.unknown, "timeout":.unknown, "401":.unknown, "403":.unknown,
            "429":.unknown, "503":.unknown
        ]
        for (key, expected) in cases {
            let credentials = GlideSession(access:"fixture",refresh:nil,accountID:key,expires:nil)
            let account = GlideAccount(session:credentials,http:http)
            precondition(account.needsInitialCheck(returning:false))
            precondition(!account.needsInitialCheck(returning:true))
            let actual = await account.checkAccess()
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
        let denied = GlideAccount(session:GlideSession(access:"fixture",refresh:nil,accountID:"yes",
                                                       expires:nil,skydiveAccessDenied:true),http:http)
        let blocked = await denied.checkAccess()
        precondition(blocked == nil && denied.skydiveAccessDenied)
        for (key, shape, write) in [
            ("yes","jsonErrorObject","saved"), ("detail","jsonDetailString","saved"),
            ("writeFailure","jsonErrorObject","failed"), ("other","otherJSON","notAttempted"),
            ("html","html","notAttempted"), ("retry","html","notAttempted"),
            ("expired","html","notAttempted"), ("plain","unknown","notAttempted"),
            ("success","",""), ("limited","","")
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
                precondition(key != "success" && (error is SkydiveAccessDenied) == locks)
            }
            precondition(account.skydiveAccessDenied == locks)
            precondition((vault.saved?.skydiveAccessDenied == true) == (write == "saved"))
            if shape.isEmpty {
                precondition(attempt.forbiddenProperties.isEmpty)
                continue
            }
            precondition(attempt.forbiddenProperties == [
                "session_403_body":shape, "session_403_denial_write":write,
                "session_403_availability":key == "yes" ? "available" : key == "html" ? "unknown" : "notChecked",
                "session_403_auth":["retry","expired"].contains(key) ? "refreshed" : "original"
            ],key)
            attempt.stage = .authentication
            precondition(attempt.forbiddenProperties.isEmpty)
        }
        print("Session 403 diagnostics and unchanged lockout checks passed")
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
        let grant = try await session.wait {
            Task {
                for (token,code) in [("unrelated","wrong"),(state,"fixture")] {
                    let callback = URL(string:BrowserLogin.redirect+"?state="+token+"&code="+code)!
                    _ = try? await URLSession.shared.data(from:callback)
                }
            }
        }
        watchdog.cancel()
        precondition(grant == "fixture")
        print("Browser sign-in loopback and state checks passed")

        let offerResponse = Data(#"{"transport":{"sdp":"fixture-answer"}}"#.utf8)
        for status in [200, 201] {
            let answer = try GlideAccount.sessionAnswer(from:offerResponse,status:status)
            precondition(answer == "fixture-answer")
        }

        let errorResponse = #"{"error":{"message":"Forbidden"}}"#
        let failures: [(Int, String, String)] = [
            (403, errorResponse, "SkyPhone denied access for this ChatGPT account."),
            (403, #"{"detail":"Forbidden"}"#, "SkyPhone denied access for this ChatGPT account."),
            (403, "<html>Forbidden</html>", "SkyPhone couldn’t start the session (HTTP 403)."),
            (401, errorResponse, "SkyPhone couldn’t verify your ChatGPT sign-in."),
            (429, errorResponse, "SkyPhone is limiting session starts."),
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
