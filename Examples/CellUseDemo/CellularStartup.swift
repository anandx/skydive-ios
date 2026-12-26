import Network
import SwiftUI

// Only an explicit user retry can start local control. Path changes never
// start sharing, reconnect, or alter the owner's radio settings.
enum CellularStartup: Equatable {
    case pause, resume

    static let pauseTitle = "Turn on Airplane Mode"
    static let pauseSteps = "In Control Center, turn on Airplane Mode and keep Wi-Fi off. Come back and tap Retry connection while still offline."
    static let pauseNote = "Airplane Mode interrupts calls. You can turn off Cellular Data instead, or join Wi-Fi."
    static let restoreHint = "If you’re still offline, turn off Airplane Mode or turn Cellular Data back on."

    func guidance(wifi: Bool) -> (title: String, steps: String, note: String?) {
        switch self {
        case .pause where wifi:
            return ("Retry on Wi-Fi", "Tap Retry connection to check phone control over Wi-Fi.", nil)
        case .pause:
            return (CellularStartup.pauseTitle, CellularStartup.pauseSteps, CellularStartup.pauseNote)
        case .resume:
            let steps = wifi ? "Tap Start sharing when you’re ready."
                : "If you’re offline, turn off Airplane Mode or turn Cellular Data back on. Once online, tap Start sharing."
            return ("Phone control is ready", steps, "Starting a session shares your microphone and entire screen, including visible notifications, with OpenAI.")
        }
    }

    enum Path: Equatable {
        case wifi, cellular, offline, unknown

        init(wifi: Bool?, cellular: Bool?) {
            if wifi == true { self = .wifi }
            else if wifi == false, let cellular { self = cellular ? .cellular : .offline }
            else { self = .unknown }
        }

        // A default path can be the local tunnel even without internet.
        // Probe the two underlying interfaces only on the recovery path.
        static func sample() async -> Self {
            let wifi = NWPathMonitor(requiredInterfaceType: .wifi)
            let cell = NWPathMonitor(requiredInterfaceType: .cellular)
            let (stream, sink) = AsyncStream<(Bool, NWPath.Status)>.makeStream()
            wifi.pathUpdateHandler = { sink.yield((true, $0.status)) }
            cell.pathUpdateHandler = { sink.yield((false, $0.status)) }
            let queue = DispatchQueue(label: "skyphone.startup.interfaces")
            wifi.start(queue: queue)
            cell.start(queue: queue)
            let limit = Task {
                try await Task.sleep(for: .seconds(2))
                sink.finish()
            }
            defer { limit.cancel(); wifi.cancel(); cell.cancel(); sink.finish() }
            var w: NWPath.Status?, c: NWPath.Status?
            for await (isWiFi, status) in stream {
                if isWiFi { w = status } else { c = status }
                if let w, let c {
                    func available(_ value: NWPath.Status) -> Bool? {
                        value == .satisfied ? true : value == .unsatisfied ? false : nil
                    }
                    return Self(wifi: available(w), cellular: available(c))
                }
            }
            return .unknown
        }
    }

    static func eligible(_ status: String?) -> Bool {
        status == "unreachable" || status == "transport" || status == "timeout"
    }

    func accepts(_ path: Path) -> Bool {
        switch self {
        case .pause: path == .offline || path == .wifi
        case .resume: path == .cellular || path == .wifi
        }
    }
}

struct CellularStartupView: View {
    let step: CellularStartup
    let working: Bool
    let message: String
    let cancel: () -> Void
    let proceed: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var wifi = false
    private var ready: Bool { step == .resume }

    var body: some View {
        let guidance = step.guidance(wifi: wifi)
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 16) {
                        Spacer(minLength: 16)
                        Image("LaunchBloom").resizable().frame(width:126,height:126)
                            .overlay(alignment:.bottomTrailing) {
                                Image(systemName:ready ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                                    .font(.title2.bold()).foregroundStyle(ready ? Color.green : Color.blue)
                                    .padding(9).background(.white,in:Circle())
                            }.accessibilityHidden(true)
                        Text(guidance.title)
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(guidance.steps)
                        if !message.isEmpty && !(wifi && !ready) {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:16)
                        if let note = guidance.note {
                            Text(note).font(.footnote).foregroundStyle(.secondary)
                        }
                        Button(action:proceed) {
                            Text(working ? "Checking…" : ready ? "Start sharing" : "Retry connection")
                                .font(.headline).frame(maxWidth:.infinity,minHeight:44)
                        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(working)
                    }.multilineTextAlignment(.center).padding(22)
                        .frame(maxWidth:420).frame(maxWidth:.infinity,minHeight:geo.size.height)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .background(LinearGradient(colors:[Color(red:0.87,green:0.93,blue:1),.white],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
            // Observe only the underlying Wi-Fi interface for copy. The button
            // still rechecks both paths before taking any action.
            .task(id: phase) {
                guard phase == .active else { return }
                let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
                let (updates, sink) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
                monitor.pathUpdateHandler = { sink.yield($0.status == .satisfied) }
                monitor.start(queue: .main)
                defer { monitor.cancel(); sink.finish() }
                for await connected in updates {
                    guard !Task.isCancelled else { return }
                    wifi = connected
                }
            }
            .navigationTitle("Phone control").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel",action:cancel) } }
        }
    }
}
