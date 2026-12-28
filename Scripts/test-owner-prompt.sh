#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

let command = ["title":"Pay courier?", "prompt":"  Pay\n$12  ", "body":"Pay courier?"]
var request = OwnerPrompt(command,now:10)!
precondition(request.text == "Pay courier?\nPay $12")
precondition(OwnerPrompt([:],now:0) == nil)
precondition(OwnerPrompt(["prompt":"    "],now:0) == nil)
precondition(OwnerPrompt(["message":String(repeating:"x",count:513)],now:0) == nil)
request.answer(UUID(),allow:true,at:12)
precondition(request.choice == nil)
request.answer(request.id,allow:false,at:13)
request.answer(request.id,allow:true,at:14)
precondition(request.choice == false)
var next = OwnerPrompt(command,now:100)!
next.answer(request.id,allow:true,at:101)
next.answer(next.id,allow:true,at:190)
precondition(next.choice == nil)
var valid = OwnerPrompt(command,now:100)!
valid.answer(valid.id,allow:true,at:189)
precondition(valid.choice == true)
for type in ["computer.confirm.cancel","computer.stop","computer.hangup","error","closed","session.closed","computer.safety.started"] {
    precondition(OwnerPrompt.withdraws(try! JSONSerialization.data(withJSONObject:["type":type])))
    let nested = ["updates":[["command":["type":type]]]]
    precondition(OwnerPrompt.withdraws(try! JSONSerialization.data(withJSONObject:nested)))
}
precondition(!OwnerPrompt.withdraws(Data(#"{"type":"computer.commands","updates":[{"command":{"type":"computer.confirm","text":"closed"}}]}"#.utf8)))
precondition(OwnerPrompt.typedReply("  ") == nil)
precondition(OwnerPrompt.typedReply(String(repeating:"é",count:2001)) == nil)
precondition(OwnerPrompt.typedReply(String(repeating:"é",count:2000)) != nil)
let reply = try JSONSerialization.jsonObject(with:OwnerPrompt.typedReply("  東京 🌃  ")!) as! [String:String]
precondition(reply["text"] == "東京 🌃" && reply["source"] == "typed" && reply["type"] == "input.text.append")
precondition(reply["event_id"] != reply["submission_id"])
print("Owner request, deadline, stale and duplicate choices, withdrawal and typed reply checks passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/OwnerPrompt.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
