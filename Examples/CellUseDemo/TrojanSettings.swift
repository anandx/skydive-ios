import SwiftUI

struct TrojanSettings: View {
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var profile = TrojanProfile()
    @State private var port = "443"
    @State private var hasSavedNode = false
    @State private var loadFailed = false
    @State private var didLoad = false
    @State private var confirmingRemoval = false
    @State private var testing: Task<Void, Never>?
    @State private var feedback = ""

    private func draft() throws -> TrojanProfile {
        var node = profile
        node.host = node.host.trimmingCharacters(in: .whitespacesAndNewlines)
        node.sni = node.sni.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = UInt16(port) else { throw TrojanFailure.invalid }
        node.port = number
        try node.validate()
        return node
    }

    private func load() {
        do {
            let stored = try TrojanVault.read()
            profile = stored ?? TrojanProfile()
            profile.enabled = UserDefaults.standard.bool(forKey: TrojanVault.enabledKey)
            if profile.enabled && stored?.enabled != true { throw TrojanFailure.vault }
            port = String(profile.port)
            hasSavedNode = stored != nil
            loadFailed = false
            feedback = ""
        } catch {
            loadFailed = true
            feedback = TrojanFailure.vault.localizedDescription
        }
    }

    private func save() {
        do {
            if profile.enabled {
                try TrojanVault.save(draft())
            }
            UserDefaults.standard.set(profile.enabled, forKey: TrojanVault.enabledKey)
            saved()
            dismiss()
        } catch { feedback = error.localizedDescription }
    }

    private func test() {
        testing = Task { @MainActor in
            defer { testing = nil }
            do {
                let node = try draft()
                var results: [String] = []
                for host in ["chatgpt.com", "auth.openai.com"] {
                    try Task.checkCancellation()
                    feedback = (results + ["Testing " + host + "…"]).joined(separator: "\n")
                    do {
                        let status = try await TrojanRoute.test(node, host: host)
                        results.append("\(host) · HTTP \(status)")
                    } catch {
                        try Task.checkCancellation()
                        results.append(host + " · " + error.localizedDescription)
                    }
                }
                feedback = results.joined(separator: "\n")
            } catch is CancellationError {
                feedback = ""
            } catch { feedback = error.localizedDescription }
        }
    }

    var body: some View {
        Form {
            if loadFailed {
                if UserDefaults.standard.bool(forKey: TrojanVault.enabledKey) {
                    Button("Turn off Automatic proxy") {
                        UserDefaults.standard.set(false, forKey: TrojanVault.enabledKey)
                        saved()
                        dismiss()
                    }
                }
                Button("Retry loading settings") { load() }
            } else {
                Section {
                    Toggle("Automatic proxy", isOn: $profile.enabled)
                } footer: {
                    Text("When enabled, SkyPhone connects on demand for ChatGPT account requests and session setup. Phone control stays local. WebRTC media and the browser sign-in page use their own network paths.")
                }
                .disabled(testing != nil)

                if profile.enabled {
                    Section {
                        TextField("Server hostname or IP", text: $profile.host)
                            .keyboardType(.URL)
                        TextField("Port", text: $port).keyboardType(.numberPad)
                        SecureField("Trojan password", text: $profile.password)
                            .textContentType(nil)
                        TextField("TLS server name (optional)", text: $profile.sni)
                            .keyboardType(.URL)
                    } header: {
                        Text("Trojan · TCP over TLS")
                    } footer: {
                        Text("Enter a single node, not a subscription URL. Use the certificate name for SNI if different from the server. Settings are saved in this iPhone’s Keychain. Turning off the proxy keeps the saved node.")
                    }
                    .privacySensitive()
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(testing != nil)
                    Section {
                        if let testing {
                            HStack {
                                ProgressView()
                                Button("Cancel test") { testing.cancel() }
                            }
                        } else {
                            Button("Test connection") { test() }
                        }
                    } footer: {
                        Text("Tests the entered settings without saving or sending account credentials. Any HTTP status indicates an HTTPS response, not account access or a working voice session.")
                    }
                }
            }
            if !feedback.isEmpty { Section { Text(feedback).font(.footnote) } }
            if hasSavedNode || loadFailed {
                Button("Remove saved node", role: .destructive) { confirmingRemoval = true }
                    .disabled(testing != nil)
            }
        }
        .navigationTitle("Automatic proxy")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(!didLoad || loadFailed || testing != nil)
            }
        }
        .confirmationDialog("Remove the saved Trojan node and return to system networking?",
                            isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("Remove node", role: .destructive) {
                do {
                    try TrojanVault.clear()
                    UserDefaults.standard.set(false, forKey: TrojanVault.enabledKey)
                    saved()
                    dismiss()
                } catch { feedback = error.localizedDescription }
            }
        }
        .onAppear {
            if !didLoad { didLoad = true; load() }
        }
        .onDisappear { testing?.cancel() }
        .onChange(of: profile.host) { feedback = "" }
        .onChange(of: profile.password) { feedback = "" }
        .onChange(of: port) { feedback = "" }
        .onChange(of: profile.sni) { feedback = "" }
    }
}
