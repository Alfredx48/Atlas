import Foundation

@main struct CommandTests {
    static func main() throws {
        let link = try CommandLink("https://atlas.example.ts.net:8443/")
        for name in ["atlas.local", "a.b.ts.net@evil.example", "http://atlas.example.ts.net",
                     "atlas.example.ts.net:9999", "atlas.example.ts.net/path", "a..ts.net"] {
            precondition((try? CommandLink(name)) == nil)
        }
        let status = try link.request("status")
        precondition(status.url?.absoluteString == "https://atlas.example.ts.net:8443/status")
        precondition(status.httpMethod == "GET")
        let post = try link.request("pin")
        precondition(post.httpMethod == "POST")
        precondition(post.value(forHTTPHeaderField: "Origin") == "https://atlas.example.ts.net:8443")
        precondition(post.value(forHTTPHeaderField: "X-Atlas") == "1")
        precondition((try? link.request("do/other")) == nil)
        precondition((try? link.request("voice", audio: Data(count: 3211))) == nil)
        precondition((try? link.request("listen", audio: Data(count: 320002))) == nil)
        let voice = try link.request("voice", audio: Data(count: 32000))
        precondition(voice.httpBody?.count == 32000)
        let json = #"{"free":104,"load":"0.12","uptime":300,"temperature":42.5,"voice":false,"air":true,"history":[{"at":10,"ms":25,"down":501.2,"up":42},{"at":100000,"ms":null,"down":null,"up":null}]}"#
        let state = try JSONDecoder().decode(CommandReport.self, from: Data(json.utf8))
        precondition(state.samples(days: 1, now: Date(timeIntervalSince1970: 100100)).count == 1)
        precondition(state.history.last?.down == nil && state.desktop == nil)
        if CommandLine.arguments.count == 2 {
            let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let live = try JSONDecoder().decode(CommandReport.self, from: data)
            print("Live dashboard decoded", live.history.count, "samples, desktop", live.desktop as Any)
        }
        print("Command Center checks passed")
    }
}
