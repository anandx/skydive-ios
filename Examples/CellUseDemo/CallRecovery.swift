import Foundation

struct CallRecovery {
    var accepted = false
    private(set) var consecutive = 0

    mutating func actionSucceeded() { consecutive = 0 }

    mutating func recover(_ event: [String:Any], checkingSafety: Bool) -> Bool {
        guard accepted, !checkingSafety else { return false }
        let detail = event["error"] as? [String:Any]
        let codes = [detail?["code"], event["code"], detail?["type"], event["error"] as? String]
            .compactMap { $0 as? String }
        // A more specific refusal must never be masked by a generic server error.
        let transient = ["server_error", "internal_error", "rate_limit_exceeded", "rate_limit_error"]
        guard !codes.isEmpty, codes.allSatisfy(transient.contains) else { return false }
        consecutive += 1
        return consecutive < 12
    }
}

// Both command and ink handlers use one ordered channel. Never block the
// next safety event while waiting for the minimum inter-message interval.
@MainActor final class CommandReplies {
    typealias Result = [String:Any]
    private var pending = [Result]()
    // A rejection must never carry coordinates into a new view. Keep only
    // receipts, ordered behind the first stale failure. The command reader
    // stays free to process cancellation, safety and transport events.
    private var held = [Result]()
    private var deadline: Task<Void,Never>?
    private var drain: Task<Void,Never>?
    private var earliest = ContinuousClock.now
    private let send: ([Result]) -> Bool
    private let failed: () -> Void

    init(send: @escaping ([Result]) -> Bool, failed: @escaping () -> Void) {
        self.send = send
        self.failed = failed
    }

    func cancel() {
        deadline?.cancel()
        deadline = nil
        held.removeAll()
        drain?.cancel()
        drain = nil
        pending.removeAll()
    }

    func releaseReceipts() {
        guard !held.isEmpty else { return }
        deadline?.cancel()
        deadline = nil
        pending.append(contentsOf:held)
        held.removeAll(keepingCapacity:true)
        schedule()
    }

    func append(_ result: Result, afterFrame: Bool = false) {
        guard pending.count + held.count < 1024 else { cancel(); failed(); return }
        if afterFrame || deadline != nil {
            held.append(result)
            if deadline == nil {
                deadline = Task { [weak self] in
                    // Do not keep extending this deadline on queued failures.
                    do { try await Task.sleep(for:.milliseconds(350)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.releaseReceipts()
                }
            }
            return
        }
        pending.append(result)
        schedule()
    }

    private func schedule() {
        guard drain == nil else { return }
        drain = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { drain = nil }
            while !pending.isEmpty {
                if earliest > .now {
                    do { try await Task.sleep(until: earliest, clock: .continuous) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                let batch = Array(pending.prefix(16))
                pending.removeFirst(batch.count)
                guard send(batch) else { cancel(); failed(); return }
                earliest = .now.advanced(by: .milliseconds(25))
            }
        }
    }
}
