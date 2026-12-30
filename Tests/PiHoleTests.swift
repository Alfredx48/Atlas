// Run with App/PiHoleClient.swift concatenated before this file as a Swift script.
final class FilterFixture: URLProtocol, @unchecked Sendable {
    static var paused = false
    static var allowed = false
    static var writes = 0
    static var logouts = 0
    static var deny = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.host == "pi.example.ts.net" && url.scheme == "https")
        precondition(!url.absoluteString.contains("secret"))
        let key = request.httpMethod! + " " + url.path
        if key != "POST /api/auth" {
            precondition(request.value(forHTTPHeaderField:"X-FTL-SID") == "session-secret")
        }
        var status = 200
        var text = "{}"
        switch key {
        case "POST /api/auth":
            if Self.deny { status = 401 }
            else { text = #"{"session":{"valid":true,"sid":"session-secret"}}"# }
        case "DELETE /api/auth": Self.logouts += 1; status = 204
        case "GET /api/stats/summary":
            text = #"{"queries":{"total":0,"blocked":0},"gravity":{"domains_being_blocked":42}}"#
        case "GET /api/history": text = #"{"history":[]}"#
        case "GET /api/stats/top_domains":
            precondition(url.query == "blocked=true&count=10")
            text = #"{"domains":[{"domain":"ads.example.org","count":3}]}"#
        case "GET /api/queries":
            precondition(url.query == "upstream=blocklist&length=20")
            text = #"{"queries":[]}"#
        case "GET /api/domains/allow/exact":
            text = Self.allowed ? #"{"domains":[{"domain":"ads.example.org","enabled":true}]}"# : #"{"domains":[]}"#
        case "GET /api/dns/blocking":
            text = Self.paused ? #"{"blocking":"disabled","timer":299.1}"# : #"{"blocking":"enabled","timer":null}"#
        case "POST /api/dns/blocking":
            Self.writes += 1
            Self.paused.toggle()
        case "POST /api/domains/allow/exact": Self.writes += 1; Self.allowed = true; status = 201
        case "DELETE /api/domains/allow/exact/ads.example.org": Self.writes += 1; Self.allowed = false; status = 204
        default: fatalError("Unexpected request")
        }
        client!.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        if status != 204 { client!.urlProtocol(self,didLoad:Data(text.utf8)) }
        client!.urlProtocolDidFinishLoading(self)
    }
}

let settings = DNSConnection(host:"https://pi.example.ts.net/admin/",password:"sample-secret")
for host in ["http://pi.example.ts.net","pi.example.ts.net.evil.org","a@pi.example.ts.net","pi.example.ts.net:8088","pi.example.ts.net/path"] {
    precondition((try? DNSConnection(host:host,password:"").base()) == nil)
}
for name in ["*.foo.net","a..org","bad.org/../admin","1.2.3.4","a.org?x","-foo.net"] {
    precondition((try? DNSChange.remove(name).request) == nil)
}
let pause = try DNSChange.pause.request
let resume = try DNSChange.resume.request
precondition(pause.2?["timer"] as? Int == 300 && pause.2?["blocking"] as? Bool == false)
precondition(resume.2?["timer"] is NSNull && resume.2?["blocking"] as? Bool == true)
let config = URLSessionConfiguration.ephemeral
config.protocolClasses = [FilterFixture.self]
let mock = URLSession(configuration:config)
func testRead(_ change: DNSChange? = nil) async throws -> DNSSnapshot {
    try await PiHoleClient.read(settings,applying:change,transport:mock)
}
let initial = try await testRead()
precondition(initial.summary.queries.total == 0 && initial.top.count == 1)
_ = try await testRead(.pause)
do { _ = try await testRead(.pause); fatalError("Repeated pause") } catch DNSProblem.rejected {}
_ = try await testRead(.resume)
_ = try await testRead(.allow("ads.example.org"))
_ = try await testRead(.remove("ads.example.org"))
FilterFixture.deny = true
do { _ = try await testRead(); fatalError("Denied login") } catch DNSProblem.access {}
precondition(FilterFixture.logouts == 6 && FilterFixture.writes == 4)
print("Pi-hole dashboard tests passed")
