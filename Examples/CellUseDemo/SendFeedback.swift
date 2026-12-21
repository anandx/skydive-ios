import SwiftUI

struct SendFeedback: View {
    let endpoint: URL
    let pairingSummary: String?
    @State private var includePairing = false

    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var email = ""
    @State private var submissionID = UUID()
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?

    static var endpoint: URL? {
        guard Bundle.main.object(forInfoDictionaryKey: "SkyPhoneFeedbackEnabled") as? String == "YES" else { return nil }
        return URL(string: "https://skyphone.anandxyz.chatgpt.site/api/feedback")
    }

    private var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var report: String {
        guard includePairing, let pairingSummary else { return trimmedMessage }
        return trimmedMessage + "\n\n" + pairingSummary
    }

    var body: some View {
        Form {
            Section("Feedback") {
                TextEditor(text: $message)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Feedback")
            }
            if let pairingSummary {
                Section {
                    Toggle("Include last pairing details", isOn: $includePairing)
                } footer: {
                    Text(pairingSummary)
                }
            }
            Section {
                TextField("Email for a reply (optional)", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("Leave your email if you’d like us to follow up.")
            }
            Section {
                Button {
                    sending = true
                    Task { await submit() }
                } label: {
                    if sending {
                        ProgressView("Sending…")
                    } else {
                        Text("Send Feedback")
                    }
                }
                .disabled(trimmedMessage.isEmpty)
                if let error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(sending)
        .navigationBarBackButtonHidden(sending)
        .navigationTitle("Send Feedback")
        .onChange(of: message) { submissionID = UUID() }
        .onChange(of: includePairing) { submissionID = UUID() }
        .onChange(of: email) { submissionID = UUID() }
        .alert("Feedback sent", isPresented: $sent) {
            Button("Done") { dismiss() }
        }
    }

    private func submit() async {
        defer { sending = false }
        error = nil
        guard report.utf16.count <= 4000 else {
            error = "Keep your feedback under 4,000 characters."
            return
        }
        let payload = Submission(
            id: submissionID.uuidString,
            message: report,
            email: trimmedEmail,
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        )
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard response is HTTPURLResponse else {
                error = "Couldn’t send feedback. Please try again."
                return
            }
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.ok {
                sent = true
            } else {
                error = switch result.error {
                case "invalid_email": "Enter a valid email address or leave it blank."
                case "rate_limited": "Feedback is temporarily busy. Please try again later."
                default: "Couldn’t send feedback. Please try again."
                }
            }
        } catch {
            self.error = "Couldn’t send feedback. Please try again."
        }
    }

    private struct Submission: Encodable {
        let id: String
        let message: String
        let email: String
        let version: String
        let build: String
    }

    private struct Receipt: Decodable {
        let ok: Bool
        let error: String?
    }
}
