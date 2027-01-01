import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct DNSConnection: Codable {
    let host: String
    let password: String

    static func domain(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 253, parts.count >= 2,
              parts.last?.contains(where: { $0.isLetter }) == true,
              parts.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                  label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { throw DNSProblem.domain }
        return value.lowercased()
    }

    func base() throws -> URL {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("https://") { value.removeFirst(8) }
        if value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix("/admin") { value.removeLast(6) }
        guard let name = try? Self.domain(value), name.hasSuffix(".ts.net"),
              name.split(separator: ".").count == 4,
              let url = URL(string: "https://" + name + "/api/") else { throw DNSProblem.host }
        return url
    }
}

enum DNSProblem: LocalizedError {
    case host, domain, access, unavailable, rejected, storage
    var errorDescription: String? {
        switch self {
        case .host: return "Enter your Pi’s full Tailscale address, like atlas.example.ts.net."
        case .domain: return "Enter an exact domain like ads.example.org without a URL, path or wildcard."
        case .access: return "Pi-hole denied access. Check the app password and permissions."
        case .unavailable: return "Couldn’t read Pi-hole. Check Tailscale and try again."
        case .rejected: return "Couldn’t confirm the change. Refresh before trying again."
        case .storage: return "Couldn’t access the iPhone Keychain."
        }
    }
}

struct DNSSnapshot {
    struct Summary: Decodable {
        struct Queries: Decodable { let total, blocked: Int }
        struct Gravity: Decodable { let domains_being_blocked: Int }
        let queries: Queries
        let gravity: Gravity
    }
    struct Filter: Decodable {
        enum Mode: String, Decodable { case enabled, disabled }
        let blocking: Mode
        let timer: Double?
    }
    struct Sample: Decodable { let timestamp: Double; let total, blocked: Int }
    struct Top: Decodable { let domain: String; let count: Int }
    struct Entry: Decodable { let domain: String; let enabled: Bool; let groups: [Int]? }
    struct Event: Decodable { let id: Int; let time: Double; let domain: String }
    let summary: Summary
    let filter: Filter
    let history: [Sample]
    let top: [Top]
    let allowed: [Entry]
    let recent: [Event]
    let updated = Date()
}

enum DNSChange {
    case pause, resume, allow(String), remove(String)

    var request: (String, String, [String:Any]?) {
        get throws {
            switch self {
            case .pause: return ("POST","dns/blocking",["blocking":false,"timer":300])
            case .resume: return ("POST","dns/blocking",["blocking":true,"timer":NSNull()])
            case .allow(let name):
                return ("POST","domains/allow/exact",["domain":try DNSConnection.domain(name),"comment":"Atlas"])
            case .remove(let name):
                return ("DELETE","domains/allow/exact/" + (try DNSConnection.domain(name)),nil)
            }
        }
    }
}

private final class DNSNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum PiHoleClient {
    private struct Login: Decodable {
        struct Session: Decodable { let valid: Bool; let sid: String? }
        let session: Session
    }
    private struct History: Decodable { let history: [DNSSnapshot.Sample] }
    private struct Ranking: Decodable { let domains: [DNSSnapshot.Top] }
    private struct Rules: Decodable { let domains: [DNSSnapshot.Entry] }
    private struct Log: Decodable { let queries: [DNSSnapshot.Event] }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration: config, delegate: DNSNoRedirect(), delegateQueue: nil)
    }()

    static func read(_ connection: DNSConnection, applying change: DNSChange? = nil,
                     transport: URLSession = session) async throws -> DNSSnapshot {
        let base = try connection.base()
        let operation = try change?.request
        let decoder = JSONDecoder()
        var sid: String?
        func send(_ method: String, _ path: String, _ body: [String:Any]? = nil) async throws -> Data {
            guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw DNSProblem.host }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue(sid, forHTTPHeaderField:"X-FTL-SID")
            if let body {
                req.setValue("application/json", forHTTPHeaderField:"Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject:body)
            }
            let (data,response) = try await transport.data(for:req)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200,201,204: return data
            case 401,403: throw DNSProblem.access
            default: throw DNSProblem.unavailable
            }
        }
        func get<T: Decodable>(_ path: String) async throws -> T {
            try decoder.decode(T.self, from: await send("GET",path))
        }
        let login = try decoder.decode(Login.self, from: await send("POST","auth",["password":connection.password]))
        guard login.session.valid, let token = login.session.sid, !token.isEmpty else { throw DNSProblem.access }
        sid = token
        do {
            if case .pause = change {
                let current: DNSSnapshot.Filter = try await get("dns/blocking")
                guard current.blocking == .enabled, current.timer == nil else { throw DNSProblem.rejected }
            }
            if let operation { _ = try await send(operation.0,operation.1,operation.2) }
            let summary: DNSSnapshot.Summary = try await get("stats/summary")
            let history: History = try await get("history")
            let ranking: Ranking = try await get("stats/top_domains?blocked=true&count=10")
            let log: Log = try await get("queries?upstream=blocklist&length=20")
            let rules: Rules = try await get("domains/allow/exact")
            let filter: DNSSnapshot.Filter = try await get("dns/blocking")
            switch change {
            case .allow(let name): guard rules.domains.contains(where: { $0.domain == name && $0.enabled }) else { throw DNSProblem.rejected }
            case .remove(let name): guard !rules.domains.contains(where: { $0.domain == name }) else { throw DNSProblem.rejected }
            case .pause: guard filter.blocking == .disabled, let remaining = filter.timer, remaining > 0, remaining <= 301 else { throw DNSProblem.rejected }
            case .resume: guard filter.blocking == .enabled, filter.timer == nil else { throw DNSProblem.rejected }
            case nil: break
            }
            _ = try? await send("DELETE","auth")
            return DNSSnapshot(summary:summary,filter:filter,history:history.history,top:ranking.domains,
                               allowed:rules.domains,recent:log.queries)
        } catch {
            _ = try? await send("DELETE","auth")
            throw error
        }
    }
}
