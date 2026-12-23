#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/Checks.swift" <<'SWIFT'
import Foundation

final class Vault: SessionStorage {
    func read() -> GlideSession? { nil }
    func write(_ session: GlideSession) throws {}
    func clear() throws {}
}

final class Answer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.url?.path == "/realtime/sd")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating:0,count:4096)
            while true {
                let count = stream.read(&bytes,maxLength:bytes.count)
                precondition(count >= 0)
                if count == 0 { break }
                data.append(contentsOf:bytes.prefix(count))
            }
        }
        let body = try! JSONSerialization.jsonObject(with:data) as! [String:Any]
        let session = body["session"] as! [String:Any]
        let context = session["context"] as! String
        let offer = (body["transport"] as! [String:Any])["sdp"] as! String
        precondition(context.contains("[[skydive:open:Safari]]") == (offer == "first"))
        precondition(context.contains("Direct launch is unavailable") == (offer == "rejoin"))
        precondition(context.contains("Never use a key press for Return"))
        precondition(context.contains("If Go is absent") && context.contains("verified exact domain"))
        precondition(context.contains("recent-answer") == (offer == "rejoin"))
        precondition(context.contains("You start inside SkyPhone") == (offer == "first"))
        precondition(!context.contains("expired-answer"))
        let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(#"{"transport":{"sdp":"answer"}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct Checks {
    @MainActor static func main() async throws {
        var state = CallRedial()
        state.connected(at:0)
        precondition(state.nextDelay(now:3,accepted:false,allowed:true) == nil)
        precondition(state.nextDelay(now:3,accepted:true,allowed:false) == nil)
        precondition(state.nextDelay(now:4,accepted:true,allowed:true) == .milliseconds(500))
        precondition(state.nextDelay(now:5,accepted:false,allowed:false) == nil)
        precondition(state.nextDelay(now:6,accepted:false,allowed:true) == .seconds(2))
        state.connected(at:8)
        precondition(state.nextDelay(now:68,accepted:true,allowed:true) == .milliseconds(4500))
        precondition(state.nextDelay(now:75,accepted:false,allowed:true) == nil)
        state.connected(at:76)
        precondition(state.nextDelay(now:137,accepted:true,allowed:true) == .milliseconds(500))
        for code: URLError.Code in [.timedOut,.networkConnectionLost,.cancelled,.userAuthenticationRequired,.badServerResponse] {
            precondition(!CallRedial.beforeDelivery(URLError(code)))
        }
        precondition(CallRedial.beforeDelivery(URLError(.cannotFindHost)))
        state.remember("expired-answer")
        state.remember("recent-answer\n\"😀" + String(repeating:"a",count:600) + "end-marker")
        precondition(state.context.contains(#"recent-answer\n\""#))
        precondition(!state.context.contains("end-marker"))
        precondition(!CallRedial().context.contains("recent-answer"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Answer.self]
        let account = GlideAccount(session:GlideSession(access:"fixture",refresh:nil,accountID:nil,expires:nil),
                                   http:URLSession(configuration:config),vault:Vault())
        let identity = account.signInID
        for offer in ["first","rejoin"] {
            let answer = try await account.answer(offer,width:720,height:1560,pairedLaunchAvailable:offer == "first",
                trace:SessionConnection(),redialContext:offer == "first" ? nil : state.context)
            precondition(answer == "answer")
        }
        try account.logout()
        precondition(!account.signedIn && account.signInID != identity)
        print("Redial admission, consecutive limit, safe transport retries, context handoff and logout passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/{CallRedial,SessionConnection,GlideAccount,AccountUsage,BrowserLogin}.swift "$tmp/Checks.swift" -o "$tmp/check"
"$tmp/check"
