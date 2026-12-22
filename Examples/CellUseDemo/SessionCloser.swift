import Foundation
@preconcurrency import WebRTC

// Closing WebRTC alone doesn't tell OpenAI that the session is over. Send the
// Live API's close event, then keep the connection until the service confirms.
final class SessionCloser: NSObject, RTCDataChannelDelegate {
    private let peer: RTCPeerConnection
    private let channel: RTCDataChannel?
    private let closed: AsyncStream<Void>
    private let sink: AsyncStream<Void>.Continuation

    init(_ peer: RTCPeerConnection, _ channel: RTCDataChannel?) {
        self.peer = peer
        self.channel = channel
        (closed,sink) = AsyncStream.makeStream(of:Void.self)
        super.init()
        channel?.delegate = self
        let request = RTCDataBuffer(data:Data(#"{"type":"session.close"}"#.utf8),isBinary:false)
        guard let channel, channel.readyState == .open, channel.sendData(request) else { sink.finish(); return }
    }

    // Never leave the connection open if the service doesn't answer.
    @MainActor func finish(timeout: Duration = .seconds(3)) async {
        let limit = Task { [sink] in
            try? await Task.sleep(for:timeout,clock:.continuous)
            sink.finish()
        }
        for await _ in closed {}
        limit.cancel()
        channel?.delegate = nil
        channel?.close()
        peer.close()
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed { sink.finish() }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let event = try? JSONSerialization.jsonObject(with:buffer.data) as? [String:Any]
        if event?["type"] as? String == "session.closed" { sink.finish() }
    }
}
