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

struct OwnerReplyButton: View {
    let live: GlideLive
    @State private var composing = false
    @State private var draft = ""
    @State private var failed = false

    var body: some View {
        Button { composing = true } label: {
            Image(systemName:"arrowshape.turn.up.left")
                .frame(width:46,height:46).background(Color.accentColor.opacity(0.08),in:Circle())
        }
        .accessibilityLabel("Reply to SkyPhone")
        .alert("Reply to SkyPhone",isPresented:$composing) {
            TextField("Your reply",text:$draft)
            Button("Cancel",role:.cancel) { draft = "" }
            Button("Send") {
                failed = !live.sendOwnerReply(draft)
                if !failed { draft = "" }
            }.disabled(OwnerPrompt.words(draft) == nil)
        } message: {
            Text("Your reply goes to OpenAI. Your screen is still shared.")
        }
        .alert("Reply wasn’t sent",isPresented:$failed) {
            Button("Try again") { composing = true }
            Button("Cancel",role:.cancel) { draft = "" }
        }
    }
}
