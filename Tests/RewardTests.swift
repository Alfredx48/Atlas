import Foundation

@main
enum RewardTests {
    static func main() throws {
        let code = String(repeating: "a", count: 64)
        let api = RewardAccess(host: "pi.example.ts.net", token: code)
        for (action, method) in [(RewardAccess.Action.status,"GET"), (.start,"POST"), (.stop,"DELETE")] {
            let req = try api.request(action)
            precondition(req.httpMethod == method && req.url?.absoluteString == "https://pi.example.ts.net:8443/v1/reward")
            precondition(req.value(forHTTPHeaderField: "Authorization") == "Bearer " + code)
        }
        for host in ["example.net", "a.b.ts.net/evil", "a@b.c.ts.net", "a.b.ts.net.evil.net"] {
            precondition((try? RewardAccess(host: host, token: code).request(.start)) == nil)
        }
        precondition((try? RewardAccess(host: api.host, token: "bad").request(.start)) == nil)
        print("Reward requests passed")
    }
}
