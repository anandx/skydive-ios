import SwiftUI
import UserNotifications

struct SessionNotifications: View {
    static let preference = "skyphone.alwaysNotify"
    static var preferred: Bool { UserDefaults.standard.object(forKey:preference) as? Bool ?? true }
    @AppStorage(Self.preference) private var enabled = true
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var blocked = false
    @State private var requestID: UUID?
    @State private var message = ""

    var body: some View {
        List {
            Section {
                Toggle("Session notifications", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        if value { request(test:false) }
                        else { enabled = false }
                    }
                ))
                Button("Send test notification") { request(test:true) }
                if !message.isEmpty { Text(message).font(.subheadline) }
            } footer: {
                Text("Only the latest reply or help request stays in Notification Center. It clears when you return to SkyPhone or the session ends. Previews may appear on your Lock Screen. Turn this off for Live Activity alerts only.")
            }
            .disabled(requestID != nil)
            .task(id:requestID) {
                guard let id = requestID else { return }
                do { try await Task.sleep(for:.seconds(15)) } catch { return }
                guard requestID == id else { return }
                requestID = nil
                message = "Still waiting for iOS. Check notification permissions in Settings, then try again."
                blocked = true
            }
            if blocked {
                Section {
                    Button("Open notification settings") {
                        if let url = URL(string:UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                } header: {
                    Text("Allow notifications and turn on Banners in Settings.")
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:phase) {
            guard phase == .active else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            blocked = settings.authorizationStatus != .notDetermined && settings.alertSetting != .enabled
        }
    }

    private func request(test: Bool) {
        let id = UUID()
        requestID = id
        message = ""
        Task {
            defer { if requestID == id { requestID = nil } }
            let center = UNUserNotificationCenter.current()
            do {
                let allowed = try await center.requestAuthorization(options:[.alert,.sound])
                let settings = await center.notificationSettings()
                guard requestID == id else { return }
                blocked = !allowed || settings.alertSetting != .enabled
                guard !blocked else { return }
                guard test else { enabled = true; return }
                let content = UNMutableNotificationContent()
                content.title = "SkyPhone"
                content.body = "Your test notification arrived."
                content.sound = .default
                try await center.add(UNNotificationRequest(
                    identifier:"skyphone-test", content:content,
                    trigger:UNTimeIntervalNotificationTrigger(timeInterval:5,repeats:false)
                ))
                guard requestID == id else { return }
                message = "Switch to another app now. The test is scheduled for 5 seconds from now."
            } catch {
                guard requestID == id else { return }
                message = "Couldn’t set up notifications. Try again."
            }
        }
    }
}
