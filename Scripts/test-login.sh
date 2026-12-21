#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/check.swift" <<'SWIFT'
import Foundation
@main struct Check {
    @MainActor static func main() async throws {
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
