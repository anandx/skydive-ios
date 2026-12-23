// Adapted from Mobile Dive 8fcd2f3 OwnerAsk and PhoneSession (Apache-2.0).
// Copyright 2026 PallavAg. Modified for SkyPhone's receipt and lifecycle gates.
import Foundation

struct OwnerPrompt: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let deadline: Double
    private(set) var choice: Bool?

    init?(_ command: [String:Any], now: Double) {
        var parts = [String]()
        for key in ["title", "prompt", "text", "message", "description", "action", "body", "detail", "reason"] {
            guard let value = command[key] as? String else { continue }
            let words = value.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
            let part = String(words).split(whereSeparator: \.isWhitespace).joined(separator:" ")
            if !part.isEmpty && !parts.contains(part) { parts.append(part) }
        }
        let detail = parts.joined(separator:"\n")
        // Never offer approval for an unspecified or silently truncated action.
        guard !detail.isEmpty, detail.utf8.count <= 512 else { return nil }
        text = detail
        deadline = now + 90
    }

    mutating func answer(_ token: UUID, allow: Bool, at now: Double) {
        guard choice == nil, token == id, now < deadline else { return }
        choice = allow
    }

    // The serial command reader is waiting for the user. Check withdrawals
    // before queueing, including a cancellation in the same command batch.
    static func withdraws(_ data: Data) -> Bool {
        guard let event = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return true }
        let stops = ["computer.confirm.cancel", "computer.stop", "computer.hangup",
                     "session.closed", "closed", "error", "computer.safety.started"]
        if let type = event["type"] as? String, stops.contains(type) { return true }
        return (event["updates"] as? [[String:Any]] ?? []).contains {
            guard let kind = ($0["command"] as? [String:Any])?["type"] as? String else { return false }
            return stops.contains(kind)
        }
    }

    static func words(_ text: String) -> String? {
        let words = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !words.isEmpty, words.utf8.count <= 4000 else { return nil }
        return words
    }

    static func typedReply(_ text: String) -> Data? {
        guard let words = words(text) else { return nil }
        return try? JSONSerialization.data(withJSONObject:[
            "type":"input.text.append", "event_id":UUID().uuidString,
            "submission_id":UUID().uuidString, "source":"typed", "text":words
        ])
    }
}
