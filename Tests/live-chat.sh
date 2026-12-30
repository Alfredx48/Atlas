#!/bin/bash
# Run from the project root using Swift 6.2. Exercise the real conversation
# store with an isolated folder and a scripted model, without device access.
set -eu
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
{
cat App/ChatHistory.swift Tests/ChatHistoryTests.swift
sed -n '/^struct DesktopState:/,/^}/p; /^struct DesktopChatStream {/,/^}/p' App/DesktopClient.swift
cat <<'SWIFT'
import Foundation
typealias AssistantProposal = String
typealias ScheduleReply = String
typealias NoteSyncReply = String
typealias SyncSettings = String
typealias LightLook = String
enum HueStatus { static func capture(level:UInt8,tone:Data)->String? { nil } }
@propertyWrapper struct Published<T> { var wrappedValue:T }
protocol ObservableObject {}
struct Memo { let text:String; let fromChat:Bool; func save() throws {} }
enum AccessibilityNotification { struct Announcement { init(_ text:String) {}; func post() {} } }
struct DesktopRequest:Encodable {var scene:String}
enum LinkError:Error {case response}
enum WritingError:LocalizedError {case pi(String)}
var prompts:[String] = []
extension Brain {
    func chatRequest(_ text:String)->DesktopRequest { DesktopRequest(scene:text) }
    @MainActor func answer(_ text:String, onSnapshot: (@Sendable (String) async -> Void)? = nil) async throws -> String {
        prompts.append(text)
        await onSnapshot?("partial")
        try? await Task.sleep(for:.milliseconds(80))
        if text.hasSuffix("fail") {throw LinkError.response}
        await onSnapshot?("late")
        return text.hasSuffix("long") ? String(repeating:"x",count:8000) : "ok"
    }
}
SWIFT
sed -n '/@MainActor final class Conversation/,/private func wakeDesktop/{ /private func wakeDesktop/d; p; }' App/Intelligence.swift |
    sed 's/URL.applicationSupportDirectory.appending(path:"PrivateChats",directoryHint:.isDirectory)/FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)/'
cat <<'SWIFT'
    private func wakeDesktop() async throws {}
}
@MainActor func checkLive() async throws {
    let chat = Conversation()
    defer {try? FileManager.default.removeItem(at:chat.history.folder)}
    chat.draft="slow"
    chat.send()
    precondition(chat.busy && chat.turns.count == 1 && chat.draft.isEmpty)
    chat.draft="next"
    chat.send()
    try await Task.sleep(for:.milliseconds(30))
    precondition(chat.turns[0].answer == "partial" && prompts.count == 1)
    var recovered = ChatHistory(folder:chat.history.folder)
    try recovered.load()
    precondition(recovered.turns[0].status == .failed && recovered.turns[0].answer == "partial")
    chat.stop()
    let original = chat.thread
    chat.open(.quick,thread:UUID())
    chat.draft="long"
    chat.send()
    chat.open(.phone,thread:original)
    try await Task.sleep(for:.milliseconds(150))
    precondition(chat.draft == "next" && chat.turns[0].answer == "partial" && chat.turns[0].status == .stopped)
    precondition(chat.history.turns.last?.answer.count == 8000)
    chat.send(retry:chat.turns[0])
    try await Task.sleep(for:.milliseconds(150))
    precondition(chat.turns.count == 1 && chat.turns[0].answer == "ok" && chat.draft == "next")
    chat.draft="fail"
    chat.send()
    try await Task.sleep(for:.milliseconds(150))
    precondition(prompts.last == "User: slow\nAssistant: ok\nUser: fail")
    precondition(chat.turns.last?.status == .failed && chat.turns.last?.answer == "partial")
    chat.send(retry:chat.turns.last)
    chat.remove(original)
    try await Task.sleep(for:.milliseconds(150))
    precondition(chat.turns.isEmpty && chat.history.turns.count == 1)
    print("Live chat tests passed")
}
try testChatHistory()
try await checkLive()
SWIFT
} > "$folder/live.swift"
# Fail closed if the fixture didn't replace the app's history location.
if grep -q 'applicationSupportDirectory' "$folder/live.swift"; then exit 1; fi
swift "$folder/live.swift"
