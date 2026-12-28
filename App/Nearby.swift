import Foundation
import Network
import CryptoKit
import Security
import SwiftUI

// Discovery supplies candidates only. An authenticated read establishes identity.
final class NearbyControllers: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let shared = NearbyControllers()
    struct Candidate: Identifiable, Equatable {
        let address: String
        let core: Bool
        var id: String { (core ? "core-" : "pc-") + address }
        var title: String { core ? "Atlas Core" : "Atlas Desktop" }
    }
    @Published private(set) var found: [Candidate] = []
    @Published private(set) var unavailable = false
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    private var refresh: Timer?

    func active(_ enabled: Bool) {
        refresh?.invalidate()
        refresh = nil
        for browser in browsers { browser.delegate = nil; browser.stop() }
        browsers = []
        for service in services { service.delegate = nil; service.stop() }
        services = []
        if !enabled { found = []; return }
        unavailable = false
        for type in ["_atlas-pair._tcp.", "_atlas-core._tcp."] {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browsers.append(browser)
            browser.searchForServices(ofType:type, inDomain:"local.")
        }
        refresh = Timer.scheduledTimer(withTimeInterval:45,repeats:true) { [weak self] _ in
            self?.active(true)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+6) { [weak self] in self?.update() }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String:NSNumber]) {
        unavailable = true
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard services.count < 12 else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout:5)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeAll { $0.name == service.name && $0.type == service.type }
        update()
    }
    func netServiceDidResolveAddress(_ sender: NetService) { update() }
    private func update() {
        var next = [Candidate]()
        for service in services {
            let core = service.type.hasPrefix("_atlas-core.")
            guard service.port == (core ? 43821 : 43822) else { continue }
            for data in service.addresses ?? [] where data.count >= MemoryLayout<sockaddr_in>.size {
                let ip = data.withUnsafeBytes { raw -> String? in
                    var addr = raw.loadUnaligned(as:sockaddr_in.self)
                    guard Int32(addr.sin_family) == AF_INET else { return nil }
                    var buffer = [CChar](repeating:0,count:Int(INET_ADDRSTRLEN))
                    guard inet_ntop(AF_INET,&addr.sin_addr,&buffer,socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
                    return String(cString:buffer)
                }
                guard let ip, NetworkLight.privateAddress(ip) else { continue }
                let item = Candidate(address:ip,core:core)
                if !next.contains(item) { next.append(item) }
            }
        }
        found = next
        for core in [true,false] {
            UserDefaults.standard.set(next.filter { $0.core == core }.map(\.address),forKey: core ? "nearbyCore" : "nearbyDesktop")
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970,forKey:"nearbyUpdated")
    }
}

// Only a fresh public key crosses the network before the user approves on Windows.
struct DesktopInvitation {
    let secret: SecKey
    let bytes: Data
    let number: String
    init() throws {
        let options: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeySizeInBits:2048]
        guard let key = SecKeyCreateRandomKey(options as CFDictionary,nil),
              let publicKey = SecKeyCopyPublicKey(key),
              let data = SecKeyCopyExternalRepresentation(publicKey,nil) as Data?, data.count == 270
        else { throw LinkError.auth }
        secret = key
        bytes = data
        let hex = SHA256.hash(data:data).prefix(5).map { String(format:"%02X",$0) }.joined()
        number = String(hex.prefix(5)) + " " + String(hex.suffix(5))
    }

    func request(_ address:String) async throws -> (Data,String?) {
        guard NetworkLight.privateAddress(address) else { throw LinkError.address }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let connection = NWConnection(host:NWEndpoint.Host(address),port:43822,using:params)
        let queue = DispatchQueue(label:"Atlas.Approval")
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            connection.start(queue:queue)
            let timeout = DispatchWorkItem { connection.cancel() }
            queue.asyncAfter(deadline:.now()+65,execute:timeout)
            defer { connection.cancel(); timeout.cancel() }
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void,Error>) in
                connection.send(content:bytes,completion:.contentProcessed { error in
                    if let error { c.resume(throwing:error) } else { c.resume() }
                })
            }
            let box: Data = try await withCheckedThrowingContinuation { c in
                connection.receive(minimumIncompleteLength:256,maximumLength:256) { data,_,_,error in
                    guard error == nil, let data, data.count == 256 else { c.resume(throwing:LinkError.auth); return }
                    c.resume(returning:data)
                }
            }
            try Task.checkCancellation()
            return try unpack(box)
        } onCancel: { connection.cancel() }
    }

    func unpack(_ box:Data) throws -> (Data,String?) {
        guard let plain = SecKeyCreateDecryptedData(secret,.rsaEncryptionOAEPSHA256,box as CFData,nil) as Data?,
              plain.count == 20 else { throw LinkError.auth }
        let tunnel = plain.suffix(4).map { String($0) }.joined(separator:".")
        return (Data(plain.prefix(16)),NetworkLight.tailscaleAddress(tunnel) ? tunnel : nil)
    }
}
