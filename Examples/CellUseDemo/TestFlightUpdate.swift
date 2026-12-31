import Foundation

enum TestFlightUpdate {
    static let invitation = URL(string: "https://testflight.apple.com/join/wYbNqWHp")!
    // Release coordination creates annotated tags only after external Testing is verified.
    private static let releases = URL(string: "https://api.github.com/repos/anandx/skydive-ios/git/matching-refs/tags/testflight/")!

    private struct Reference: Decodable {
        struct Object: Decodable { let type: String }
        let ref: String
        let object: Object
    }

    static func latestBuild(in data: Data) throws -> Int? {
        let refs = try JSONDecoder().decode([Reference].self, from: data)
        return refs.compactMap { reference -> Int? in
            guard reference.object.type == "tag",
                  let match = reference.ref.wholeMatch(of: #/refs/tags/testflight/[0-9]+\.[0-9]+\.[0-9]+-([0-9]+)/#)
            else { return nil }
            return Int(match.1)
        }.max()
    }

    enum Status: Equatable {
        case latest
        case update(Int)

        func bannerBuild(dismissed: Int) -> Int? {
            guard case .update(let build) = self, build > dismissed else { return nil }
            return build
        }
    }

    static func check(installed: String?, session: URLSession = .shared) async throws -> Status? {
        guard let installed, let current = Int(installed), current > 0 else { return nil }
        var request = URLRequest(url: releases, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpShouldHandleCookies = false
        request.setValue("SkyPhone", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let latest = try latestBuild(in: data), latest >= current
        else { return nil }
        return latest == current ? .latest : .update(latest)
    }
}
