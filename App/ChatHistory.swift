import Foundation

enum Brain: String, Codable, CaseIterable, Identifiable {
    case phone = "iPhone"
    case tiny = "Pi · SmolLM2 360M"
    case small = "Pi · Qwen 2.5 0.5B"
    case medium = "Pi · Qwen 2.5 1.5B"
    var isPi:Bool { self == .tiny || self == .small || self == .medium }
    case quick = "Desktop · Qwen 3.5 2B"
    case desktop = "Desktop · Qwen 3.5 4B"
    case detailed = "Desktop · Qwen 3.5 9B"
    var id: String { rawValue }
    var tag: String? {
        switch self {
        case .phone, .tiny, .small, .medium: return nil
        case .quick: return "qwen3.5:2b"
        case .desktop: return "qwen3.5:4b"
        case .detailed: return "qwen3.5:9b"
        }
    }
    var role: String {
        switch self {
        case .tiny, .small, .medium: return "Short answers on Atlas Core"
        case .phone: return "Apple Intelligence · On this iPhone"
        case .quick: return "Quick · Short answers and summaries"
        case .desktop: return "Balanced · Everyday questions and writing"
        case .detailed: return "Detailed · Code and complex questions"
        }
    }
}

struct ChatTurn: Identifiable, Codable {
    var id = UUID()
    var thread = UUID()
    var created = Date()
    let question: String
    var answer: String
    // Missing status means a completed turn, including pre-streaming history.
    enum Status: String, Codable { case pending, failed, stopped }
    var status: Status?
    var failure: String?
    var previous: String?
    let model: Brain
    var expires: Date { created.addingTimeInterval(86400) }
    var transcript: String { question + "\n\n" + model.rawValue + "\n" + (previous.map { $0 + "\n\nRetry\n" } ?? "") + answer }
}

struct ChatHistory {
    var turns: [ChatTurn] = []
    let folder: URL
    private var file: URL { folder.appendingPathComponent("history.json") }

    func messages(_ thread: UUID, model: Brain) -> [ChatTurn] {
        turns.filter { $0.thread == thread && $0.model == model }
    }

    // Use only messages that preceded this question, including on a retry.
    func prompt(for turn: ChatTurn, fits: (String) throws -> Bool) rethrows -> (text:String, limited:Bool) {
        var text = turn.question
        var included = false
        for earlier in turns.prefix(while:{ $0.id != turn.id }).reversed()
            where earlier.thread == turn.thread && earlier.model == turn.model &&
                earlier.expires > Date() && earlier.status == nil {
            let start = "User: " + earlier.question + "\nAssistant: "
            let end = (included ? "\n" : "\nUser: ") + text
            let expanded = start + earlier.answer + end
            if try fits(expanded) {
                text = expanded
                included = true
                continue
            }
            // A single long reply shouldn't erase all context for the next question.
            if !included {
                var low = 0
                var high = min(4000,earlier.answer.count)
                while low < high {
                    let n = (low + high + 1) / 2
                    let shortened = start + String(earlier.answer.prefix(n)) + "…" + end
                    if try fits(shortened) {
                        low = n
                        text = shortened
                    } else { high = n - 1 }
                }
            }
            return (text,true)
        }
        return (text,false)
    }

    var recent: [ChatTurn] {
        var seen = Set<UUID>()
        return turns.reversed().filter { seen.insert($0.thread).inserted }
    }

    mutating func load(now: Date = Date()) throws {
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        turns = try JSONDecoder().decode([ChatTurn].self,from:Data(contentsOf:file))
        var changed = prune(now:now)
        for i in turns.indices where turns[i].status == .pending {
            turns[i].status = .failed
            turns[i].failure = "Reply interrupted when Atlas closed."
            changed = true
        }
        if changed { try save() }
    }

    mutating func prune(now: Date = Date()) -> Bool {
        let count = turns.count
        turns.removeAll { $0.expires <= now }
        return turns.count != count
    }

    func save() throws {
        if turns.isEmpty {
            if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
            return
        }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        #if os(iOS)
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #endif
        try JSONEncoder().encode(turns).write(to:file,options:[.atomic,.completeFileProtection])
    }
}
