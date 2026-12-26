#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/check.swift" <<'SWIFT'
import Foundation

final class TagFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(url.absoluteString == "https://api.github.com/repos/anandx/skydive-ios/git/matching-refs/tags/testflight/")
        precondition(!request.httpShouldHandleCookies)
        let status = Int(request.value(forHTTPHeaderField: "Fixture") ?? "200")!
        if status == 0 {
            client!.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let tags = """
        [
          {"ref":"refs/tags/testflight/0.31.0-120","object":{"type":"tag"}},
          {"ref":"refs/tags/testflight/0.30.0-99","object":{"type":"tag"}},
          {"ref":"refs/tags/testflight/0.31.0-999","object":{"type":"commit"}},
          {"ref":"refs/tags/testflight/0.31.0-122-preview","object":{"type":"tag"}},
          {"ref":"refs/tags/testflight/0.30.0-118","object":{"type":"tag"}}
        ]
        """
        client!.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(tags.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct Check {
    static func main() async throws {
        precondition(TestFlightUpdate.invitation.absoluteString == "https://testflight.apple.com/join/wYbNqWHp")
        for (installed, dismissed, status, expected) in [
            ("118", 0, 200, 120 as Int?), ("120", 0, 200, nil), ("121", 0, 200, nil),
            ("118", 120, 200, nil), ("118", 119, 200, 120), ("?", 0, 200, nil),
            ("118", 0, 403, nil), ("118", 0, 0, nil), ("120", 0, 0, nil), ("120", 0, 403, nil)
        ] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [TagFixture.self]
            config.httpAdditionalHeaders = ["Fixture": String(status)]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let checked = try? await TestFlightUpdate.check(installed: installed, session: session)
            let expectedStatus: TestFlightUpdate.Status?
            switch (installed, status) {
            case ("118", 200): expectedStatus = .update(120)
            case ("120", 200): expectedStatus = .latest
            default: expectedStatus = nil
            }
            precondition(checked == expectedStatus)
            let result = checked?.bannerBuild(dismissed: dismissed)
            precondition(result == expected, "Unexpected result for \\(installed), \\(dismissed), \\(status)")
        }
        for text in ["[]", "bad response"] {
            let value = try? TestFlightUpdate.latestBuild(in: Data(text.utf8))
            precondition(value == nil)
        }
        if CommandLine.arguments.contains("--live") {
            let latest = try await TestFlightUpdate.check(installed: "1")
            guard case .update(let latest) = latest else { fatalError("No TestFlight releases") }
            print("Latest public build", latest)
        }
        print("TestFlight update checks passed")
    }
}
SWIFT
xcrun swiftc -swift-version 6 Examples/CellUseDemo/TestFlightUpdate.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check" "$@"
