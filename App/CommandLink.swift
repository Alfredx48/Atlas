import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CommandReport: Decodable {
    struct Sample: Decodable, Identifiable {
        let at: Double
        let down, up, ms: Double?
        var id: Double { at }
        var date: Date { Date(timeIntervalSince1970: at) }
    }
    let history: [Sample]
    let free, uptime: Int
    let load: String
    let temperature: Double
    let desktop: Bool?
    let voice, air: Bool
    let playing, muted, connected: Bool?
    let on, lamps: Int?
    let eq: String?

    func samples(days: Int, now: Date = Date()) -> [Sample] {
        history.filter { $0.date >= now.addingTimeInterval(-86400 * Double(days)) }
    }
}

private final class CommandRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CommandLink {
    let host: String
    init(_ input: String) throws {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasPrefix("https://") { name.removeFirst(8) }
        if name.hasSuffix("/") { name.removeLast() }
        if name.hasSuffix(":8443") { name.removeLast(5) }
        guard name.split(separator: ".", omittingEmptySubsequences: false).count == 4,
              name.hasSuffix(".ts.net"), (try? DNSConnection.domain(name)) == name else { throw DNSProblem.host }
        host = name
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: CommandRedirectGuard(), delegateQueue: nil)
    }()

    func request(_ path: String, audio: Data? = nil) throws -> URLRequest {
        let origin = "https://\(host):8443"
        guard ["status","pin","do/test","do/wake","do/on","do/off","do/mute","do/unmute","voice","listen"].contains(path),
              let url = URL(string: origin + "/" + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: path == "do/test" ? 90 : 25)
        if path != "status" {
            req.httpMethod = "POST"
            req.setValue(origin, forHTTPHeaderField: "Origin")
            req.setValue("1", forHTTPHeaderField: "X-Atlas")
        }
        if path == "voice" || path == "listen" {
            guard let audio, (3200...320000).contains(audio.count), audio.count.isMultiple(of: 2) else {
                throw URLError(.cannotDecodeContentData)
            }
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = audio
        }
        return req
    }

    func fetch<T: Decodable>(_ path: String, audio: Data? = nil) async throws -> T {
        let req = try request(path, audio: audio)
        let (data, response) = try await Self.session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.url == req.url,
              http.statusCode == 200, data.count <= 1_048_576 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
