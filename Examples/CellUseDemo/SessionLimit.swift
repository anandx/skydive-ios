import Foundation

// Only a bounded reason and a time are kept locally. Never persist a service payload.
enum SessionLimit: String {
    case rate, usage, rateAfterAction, usageAfterAction

    static func classify(service: String?, answerStatus: Int?, acted: Bool) -> Self? {
        switch service {
        case "usage_limit_reached", "insufficient_quota": return acted ? .usageAfterAction : .usage
        case "rate_limit_exceeded", "rate_limit_error": return acted ? .rateAfterAction : .rate
        case nil where answerStatus == 429: return acted ? .rateAfterAction : .rate
        default: return nil
        }
    }

    var message: String {
        let intro = self == .usage || self == .usageAfterAction
            ? "ChatGPT reported a usage limit." : "ChatGPT temporarily limited your session."
        let next = self == .usageAfterAction || self == .rateAfterAction
            ? "Check the last action before trying again later." : "Try again later."
        return intro + " " + next
    }

    private static let key = "lastSessionLimit"
    static func save(_ value: Self?, in store: UserDefaults = .standard, now: Date = .now) {
        guard let value else { store.removeObject(forKey: key); return }
        store.set(["kind": value.rawValue, "date": now], forKey: key)
    }

    static func recent(in store: UserDefaults = .standard, now: Date = .now) -> Self? {
        guard let item = store.dictionary(forKey: key), let date = item["date"] as? Date,
              (0..<3600).contains(now.timeIntervalSince(date)), let kind = item["kind"] as? String
        else { return nil }
        return Self(rawValue: kind)
    }
}
