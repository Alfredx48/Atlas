import Foundation

func testChatHistory() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:folder) }
    let start = Date(timeIntervalSince1970: 100)
    let thread = UUID()
    let first = ChatTurn(thread:thread,created:start,question:"First",answer:"One",model:.phone)
    let second = ChatTurn(thread:thread,created:start.addingTimeInterval(60),question:"Second",answer:"Two",model:.phone)
    let other = ChatTurn(created:start.addingTimeInterval(70),question:"Third",answer:"Three",model:.quick)
    var store = ChatHistory(folder:folder)
    store.turns = [first,second,other]
    try store.save()
    var restored = ChatHistory(folder:folder)
    try restored.load(now:first.expires.addingTimeInterval(-1))
    precondition(restored.recent.map(\.id) == [other.id,second.id])
    precondition(restored.messages(thread,model:.quick).isEmpty)
    precondition(restored.messages(thread,model:.phone).count == 2)
    let copy = first.transcript
    try restored.load(now:first.expires)
    precondition(restored.turns.map(\.id) == [second.id,other.id])
    try store.load(now:other.expires)
    precondition(store.turns.isEmpty && copy.contains("First"))
    let files = try FileManager.default.contentsOfDirectory(atPath:folder.path)
    precondition(files.isEmpty)
    precondition(Brain.allCases.compactMap(\.tag) == ["qwen3.5:2b","qwen3.5:4b","qwen3.5:9b"])
    var pending = first
    pending.status = .pending
    pending.answer = "Partial"
    store.turns = [pending]
    try store.save()
    try restored.load(now:start)
    precondition(restored.turns[0].status == .failed && restored.turns[0].failure != nil)
    precondition(restored.turns[0].id == first.id && restored.turns[0].answer == "Partial")
    precondition(restored.turns[0].expires == first.expires)
    try restored.load(now:first.expires)
    precondition(restored.turns.isEmpty)
    let long = ChatTurn(thread:thread,question:"Topic",answer:String(repeating:"A",count:8000),model:.phone)
    let follow = ChatTurn(thread:thread,question:"Why?",answer:"",model:.phone)
    let later = ChatTurn(thread:thread,question:"Future",answer:"Later",model:.phone)
    store.turns = [long,pending,other,follow,later]
    let prompt = store.prompt(for:follow) { $0.utf8.count <= 200 }
    precondition(prompt.limited && prompt.text.utf8.count == 200)
    precondition(prompt.text.hasPrefix("User: Topic") && prompt.text.hasSuffix("…\nUser: Why?"))
    precondition(!prompt.text.contains("Future"))
    var stream = DesktopChatStream()
    let firstFrame = Data(#"{"chatSequence":0,"chatDelta":"Hello 👋"}"#.utf8)
    let part = try stream.consume(firstFrame)
    precondition(part == nil && stream.text == "Hello 👋")
    let legacy = Data(#"{"message":"Private chat","lamps":[],"scenes":[],"recipes":[],"chatText":"Whole"}"#.utf8)
    for invalid in [firstFrame,legacy,Data(#"{"chatSequence":2,"chatDone":true}"#.utf8)] {
        do { _ = try stream.consume(invalid); preconditionFailure("Accepted invalid sequence") }
        catch LinkError.response {}
    }
    var lost = stream
    do {
        _ = try lost.consume(Data(#"{"chatSequence":1,"chatDone":true,"chatError":"Offline"}"#.utf8))
        preconditionFailure("Missed server failure")
    } catch let failure as DesktopChatStream.Failure {
        precondition(failure.errorDescription == "Offline" && lost.text == "Hello 👋")
    }
    let final = try stream.consume(Data(#"{"chatSequence":1,"chatDone":true}"#.utf8))
    precondition(final?.chatText == "Hello 👋")
    var old = DesktopChatStream()
    let whole = try old.consume(legacy)
    precondition(whole?.chatText == "Whole")
    print("Private history expiry and isolation tests passed")
}
