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
    print("Private history expiry and isolation tests passed")
}
