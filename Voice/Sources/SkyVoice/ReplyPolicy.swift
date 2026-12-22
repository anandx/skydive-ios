/// Transient, session-local output policy. Don't narrate every display update.
public struct ReplyPolicy: Sendable {
    private var last: (text: String, time: Double)?
    public init() {}
    public mutating func next(_ input: String, now: Double) -> String? {
        let text = String(input.prefix(500))
        guard !text.isEmpty else { return nil }
        if let last, last.text == text, now - last.time < 5 { return nil }
        last = (text, now)
        return text
    }
}
