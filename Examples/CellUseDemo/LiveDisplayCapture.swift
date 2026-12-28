import UIKit
import os
import CoreImage
@preconcurrency import ScreenCaptureKit

// Preserve the paired feed for geometry, foreground checks and still-image confirmation.
@MainActor final class LiveDisplayCapture: NSObject, SCContentSharingPickerObserver {
    private var source: SCStream?
    private var output: LiveDisplayOutput?
    private var attempt = SharingAttempt(now: ProcessInfo.processInfo.systemUptime)
    private var closed: Bool { attempt.phase == .ended }
    private var observing = false
    private var fail: ((GlideReport.End) -> Void)?
    private var onGap: (() -> Void)?
    private var deliver: ((CapturedPixels, Date) -> Void)?
    private var watcher: Task<Void, Never>?
    private var interrupted = false
    var usable: Bool { attempt.ready(active: true, capturing: source?.isCapturing == true) }

    func open(foreground: @escaping () -> Bool, pickerWaiting: (Bool) -> Void, deliver: @escaping (CapturedPixels, Date) -> Void, onGap: @escaping () -> Void, fail: @escaping (GlideReport.End) -> Void) async throws {
        self.fail = fail
        self.onGap = onGap
        self.deliver = deliver
        let picker = SCContentSharingPicker.shared
        guard picker.isAvailable else { abort(.sharingUnavailable); throw CancellationError() }
        observing = true
        picker.add(self)
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = false
        picker.defaultConfiguration = config
        picker.isActive = true
        picker.present(using: .display)
        var connected = false
        defer {
            pickerWaiting(false)
            if !connected { close() }
        }
        while true {
            try Task.checkCancellation()
            if closed { throw CancellationError() }
            let state = UIApplication.shared.applicationState
            switch attempt.startup(now: ProcessInfo.processInfo.systemUptime,
                                   active: state == .active && foreground(),
                                   backgrounded: state == .background,
                                   capturing: source?.isCapturing == true) {
            case .connect:
                connected = true
                return
            case .finish(let reason):
                abort(reason)
                throw CancellationError()
            case .wait:
                // No remote input is accepted while the system picker is up.
                // Slow only the redundant polling. Keep orientation and health checks.
                pickerWaiting(!attempt.sawFrame)
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    private func abort(_ reason: GlideReport.End) {
        guard !closed else { return }
        let callback = fail
        close()
        callback?(reason)
    }
    func close() {
        guard attempt.end() else { return }
        watcher?.cancel()
        watcher = nil
        deliver = nil
        fail = nil
        onGap = nil
        let picker = SCContentSharingPicker.shared
        if observing {
            picker.remove(self)
            picker.isActive = false
            observing = false
        }
        if let source { Task { try? await source.stopCapture() } }
        source = nil
        output = nil
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in abort(.sharingUnavailable) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in abort(.sharingCancelled) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor [self] in
            guard !closed else { return }
            guard filter.style == .display else { abort(.sharingUnavailable); return }
            guard attempt.select(now: ProcessInfo.processInfo.systemUptime) else { return }
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            let scale = CGFloat(filter.pointPixelScale)
            let target = StreamSize.requested(CGSize(width: (filter.contentRect.width * scale).rounded(),
                                                     height: (filter.contentRect.height * scale).rounded()))
            config.width = Int(target.width)
            config.height = Int(target.height)
            let sink = LiveDisplayOutput { [weak self] image, date, terminal in
                guard let self, !self.closed else { return }
                if terminal { self.abort(.sharingStopped); return }
                switch self.attempt.observe(complete: image != nil, at: date.timeIntervalSinceReferenceDate) {
                case .ignored: return
                case .interrupted:
                    self.interrupted = true
                    self.onGap?()
                    return
                case .waiting: self.interrupted = true; return
                case .complete: self.interrupted = false
                }
                guard let image else { return }
                if self.usable { self.deliver?(image,date) }
            }
            let stream = SCStream(filter:filter, configuration:config, delegate:sink)
            output = sink
            source = stream
            do {
                try stream.addStreamOutput(sink, type:.screen, sampleHandlerQueue:sink.samples)
                try await stream.startCapture()
                guard attempt.start() else { try? await stream.stopCapture(); return }
                watcher = Task { [weak self] in
                    var gaps = 0
                    while !Task.isCancelled {
                        try? await Task.sleep(for:.milliseconds(100))
                        guard let self, !self.closed else { return }
                        gaps = self.interrupted ? gaps + 1 : 0
                        if !stream.isCapturing { self.abort(.sharingStopped); return }
                        if self.attempt.sawFrame && gaps > 100 { self.abort(.sharingInterrupted); return }
                    }
                }
            } catch { abort(.sharingUnavailable) }
        }
    }
}

private final class LiveDisplayOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let samples = DispatchQueue(label:"live.sck", qos:.userInitiated)
    private var burst = FrameBurst<CapturedPixels>()
    private func flushBurst() {
        if let (image, stamp) = burst.take(now: ProcessInfo.processInfo.systemUptime) {
            submit(image, at: stamp)
        }
    }
    private var needsProof = true
    private let receive: @MainActor @Sendable (CapturedPixels?,Date,Bool) -> Void
    private let pending = OSAllocatedUnfairLock(initialState: SharingMailbox<CapturedPixels>())
    init(_ receive: @escaping @MainActor @Sendable (CapturedPixels?,Date,Bool) -> Void) { self.receive = receive }

    private func submit(_ image: CapturedPixels?, at stamp: Date, stopped: Bool = false) {
        guard pending.withLock({ $0.offer(image, at: stamp, stopped: stopped) }) else { return }
        Task { @MainActor in
            let batch = pending.withLock { $0.take() }
            if batch.stopped { receive(nil, Date(), true); return }
            if let gap = batch.gap { receive(nil, gap, false) }
            if let (image, date) = batch.frame { receive(image, date, false) }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        submit(nil, at: Date(), stopped: true)
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let stamp = Date()
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary:false) as? [[SCStreamFrameInfo:Any]])?.first
        guard let raw = info?[.status] as? NSNumber, let status = SCFrameStatus(rawValue:raw.intValue) else { return }
        if status == .idle { return }
        guard status == .complete, let pixels = sample.imageBuffer else {
            burst.invalidate()
            needsProof = true
            submit(nil, at: stamp, stopped: status == .stopped)
            return
        }
        // Verify startup and recovery synchronously. For subsequent complete
        // frames keep only the newest source until the renderer requests it.
        let source = CapturedPixels.buffer(CIImage(cvPixelBuffer:pixels))
        if needsProof {
            guard let image = source.materialize() else { return }
            needsProof = false
            submit(.ready(image), at: stamp)
        } else if let delay = burst.offer(source, stamp: stamp, now: ProcessInfo.processInfo.systemUptime) {
            if delay == 0 { flushBurst() }
            else { samples.asyncAfter(deadline: .now() + delay) { [weak self] in self?.flushBurst() } }
        }
    }
}
