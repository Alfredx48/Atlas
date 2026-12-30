import SwiftUI

/// Parse blocks independently so an unfinished fence can render during streaming.
struct ChatMarkdown: View, Equatable {
    let source: String

    private enum Block {
        case prose(String, Int)
        case code(String)
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var fence: String?
        var code: [String] = []
        for line in source.components(separatedBy:"\n") {
            let trimmed = line.trimmingCharacters(in:.whitespaces)
            let run = trimmed.prefix(while:{ $0 == trimmed.first })
            if let marker = fence {
                if trimmed.hasPrefix(marker), run.count == trimmed.count {
                    result.append(.code(code.joined(separator:"\n")))
                    code = []
                    fence = nil
                } else { code.append(line) }
            } else if run.count >= 3, run.first == "~" ||
                        (run.first == "`" && !trimmed.dropFirst(run.count).contains("`")) {
                fence = String(run)
            } else if !trimmed.isEmpty {
                let level = trimmed.prefix(while:{ $0 == "#" }).count
                if (1...6).contains(level), trimmed.dropFirst(level).first == " " {
                    result.append(.prose(String(trimmed.dropFirst(level+1)),level))
                } else if ["- ","+ ","* "].contains(String(trimmed.prefix(2))) {
                    result.append(.prose(String(line.prefix(while:{ $0.isWhitespace })) + "• " + trimmed.dropFirst(2),0))
                } else { result.append(.prose(line,0)) }
            }
        }
        if fence != nil { result.append(.code(code.joined(separator:"\n"))) }
        return result
    }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(Array(blocks.enumerated()),id:\.offset) { _, block in
                switch block {
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(verbatim:code).font(.system(.callout,design:.monospaced)).padding(12)
                    }.background(.black.opacity(0.3),in:RoundedRectangle(cornerRadius:12))
                case .prose(let line,let level):
                    let value = try? AttributedString(markdown:line,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))
                    Text(value ?? AttributedString(line))
                        .font(level == 0 ? .body : level == 1 ? .title2.bold() : .headline)
                        .padding(.top,level == 0 ? 0 : 6)
                }
            }
        }.textSelection(.enabled)
        .environment(\.openURL,OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme) else { return .discarded }
            return .systemAction
        })
    }
}
