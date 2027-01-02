import Foundation

struct VoiceLighting {
    enum Action: Equatable { case run, surprise, undo, review }
    let mode: String
    let prompt: String
    let action: Action

    // A successful direct command must never be sent to the assistant again.
    static func unhandled(_ parts: [String], continuous: Bool) -> Self? {
        guard parts.count == 2, parts[1].hasPrefix("I didn’t match that command.") else { return nil }
        return parse(parts[0], continuous: continuous)
    }

    static func parse(_ transcript: String, continuous: Bool) -> Self? {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var prompt = transcript.trimmingCharacters(in: edges)
        func remove(_ prefix: String) -> Bool {
            let lower = prompt.lowercased()
            guard lower == prefix || lower.hasPrefix(prefix + " ") || lower.hasPrefix(prefix + ",")
                    || lower.hasPrefix(prefix + ":") else { return false }
            prompt = String(prompt.dropFirst(prefix.count)).trimmingCharacters(in: edges)
            return true
        }
        let woke = ["hey atlas","hi atlas","okay atlas","atlas"].contains(where: remove)
        guard !continuous || woke else { return nil }
        _ = remove("please")
        let explicit = ["lighting ai","lighting a.i.","lighting assistant"].contains(where: remove)
        let text = prompt.lowercased()
        if ["surprise me","surprise me with lighting"].contains(text) {
            return Self(mode: "Scene", prompt: "", action: .surprise)
        }
        if ["undo last assistant change","undo the last assistant change","undo my last lighting change","undo lighting"].contains(text) {
            return Self(mode: "Command", prompt: "", action: .undo)
        }
        let words = Set(text.split { !$0.isLetter }.map(String.init))
        let mood = !words.isDisjoint(with: ["vibe","mood","ambiance","ambience","lighting","atmosphere"])
        let scene = words.contains("scene") || words.contains("palette")
        let suggest = text.hasPrefix("suggest ") || text.hasPrefix("recommend ") || text == "suggest"
        let design = ["give me ","make ","create ","design ","set ","paint "].contains { text.hasPrefix($0) }
        let mode = suggest ? "Recommend" : (scene ? "Scene" : (mood ? "Recommend" : "Command"))
        let review = Self(mode: mode, prompt: prompt, action: .review)
        guard !text.isEmpty, prompt.utf16.count <= 400,
              words.isDisjoint(with: ["not","don","never","unless","except","without","cancel","instead","if","why","how","what","which","mute","unmute","wake","restart","delete","speaker","volume","sync","tv","spotify","settings","disable","enable","then","stop","save"]),
              !text.contains("don't"), !text.contains("don’t"), !text.contains("dont"),
              !transcript.contains("?"), !text.contains("−"),
              transcript.range(of: #"[-−]\s*\d|\d[.,]\d"#, options: .regularExpression) == nil else { return review }
        let lampCommand = ["set ","turn ","dim ","change ","make "].contains { text.hasPrefix($0) }
            && !words.isDisjoint(with: ["lamp","lamps","light","lights","bulb","bulbs"])
        guard explicit || (design && (mood || scene)) || (suggest && (mood || scene)) || lampCommand else { return review }
        return Self(mode: mode, prompt: prompt, action: .run)
    }
}
