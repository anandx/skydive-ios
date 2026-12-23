import SwiftUI

struct OwnerReview: View {
    let live: GlideLive
    let prompt: OwnerPrompt

    var body: some View {
        VStack(spacing:20) {
            Label("Allow this step?",systemImage:"hand.raised").font(.title2.bold())
            ScrollView {
                Text(verbatim:prompt.text).privacySensitive()
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:260)
            Text("Phone control is waiting. This request expires after 90 seconds.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Don’t Allow",role:.cancel) { live.answerOwnerPrompt(prompt.id,allow:false) }
                    .buttonStyle(.bordered)
                Button("Allow") { live.answerOwnerPrompt(prompt.id,allow:true) }
                    .buttonStyle(.borderedProminent)
            }.controlSize(.large)
            Button("Stop session",role:.destructive) { live.stop() }
        }
        .padding(24)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:24))
        .padding()
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color.black.opacity(0.45).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }
}

struct OwnerComposer: View {
    let live: GlideLive
    @Binding var composing: Bool
    @FocusState private var focused: Bool
    @State private var draft = ""
    @State private var failed = false

    private var valid: Bool { OwnerPrompt.words(draft) != nil }

    private func send() {
        guard composing, valid else { return }
        guard live.sendOwnerReply(draft) else { failed = true; return }
        draft = ""
        composing = false
    }

    var body: some View {
        VStack(spacing:4) {
            if composing {
                if draft.trimmingCharacters(in:.whitespacesAndNewlines).utf8.count > 4000 {
                    Text("Message too long. Shorten it to send.").font(.footnote)
                } else if failed {
                    Text("Message wasn’t sent. Try again.").font(.footnote)
                }
                HStack(spacing:8) {
                    TextField("Message SkyPhone…",text:$draft)
                        .multilineTextAlignment(.leading)
                        .focused($focused).submitLabel(.send).onSubmit(send)
                        .privacySensitive()
                        .onChange(of:draft) { failed = false }
                    Button(action:send) {
                        Image(systemName:"arrow.up.circle.fill")
                            .font(.system(size:34)).frame(width:44,height:44)
                    }
                    .buttonStyle(.borderless).disabled(!valid)
                    .accessibilityLabel("Send message")
                }
                .padding(.leading,16).padding(.trailing,4).padding(.vertical,3)
                .background(.white,in:Capsule())
                .overlay { Capsule().stroke(Color.accentColor.opacity(0.3)) }
                .padding(.horizontal,16).padding(.bottom,8)
                .onAppear { focused = true }
                .onChange(of:focused) { _, active in
                    if !active { composing = false }
                }
            }
        }
    }
}
