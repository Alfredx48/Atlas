import AVFoundation
import Security
import SwiftUI
import VisionKit

// Keep one verified destination and its key together. Replacing a speaker
// must never alter a light controller or copy its credentials.
enum SpeakerKeychain {
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Atlas.Speaker",
         kSecAttrAccount as String: "owner"]
    }

    static func read() -> SpeakerOwner? {
        var query = item
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess,
              let bytes = data as? Data,
              let owner = try? JSONDecoder().decode(SpeakerOwner.self, from: bytes),
              NetworkLight.privateAddress(owner.host), owner.key.count == 16 else { return nil }
        return owner
    }

    static func save(_ owner: SpeakerOwner) throws {
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(owner),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let result = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            let query = item.merging(values) { _, new in new }
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw LinkError.auth }
        } else if result != errSecSuccess {
            throw LinkError.auth
        }
    }

    static func forget() throws {
        let result = SecItemDelete(item as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw LinkError.auth }
    }
}

// Bonjour is only a hint. Verify the encrypted response before saving a Pi
// or accepting a new address after a DHCP change.
final class NearbySpeakers: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    struct Pi: Identifiable, Equatable {
        let name, address: String
        let speakerID: String?
        var id: String { address }
    }

    @Published private(set) var found: [Pi] = []
    @Published private(set) var unavailable = false
    private var browser: NetServiceBrowser?
    private var services: [NetService] = []

    func active(_ enabled: Bool) {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        for service in services { service.delegate = nil; service.stop() }
        services.removeAll()
        found = []
        guard enabled else { return }
        unavailable = false
        let next = NetServiceBrowser()
        browser = next
        next.delegate = self
        next.searchForServices(ofType: "_atlas-speaker._tcp.", inDomain: "local.")
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        unavailable = true
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard services.count < 12 else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeAll { $0.name == service.name && $0.domain == service.domain }
        update()
    }

    func netServiceDidResolveAddress(_ sender: NetService) { update() }

    func addresses(for owner: SpeakerOwner) -> [String] {
        found.filter { owner.speakerID == nil || $0.speakerID == nil || $0.speakerID == owner.speakerID }.map(\.address)
    }

    private func update() {
        var next: [Pi] = []
        for service in services where service.port == 47821 {
            let id = service.txtRecordData().flatMap { NetService.dictionary(fromTXTRecord: $0)["id"] }
                .flatMap { String(data: $0, encoding: .utf8) }
            for data in service.addresses ?? [] where data.count >= MemoryLayout<sockaddr_in>.size {
                let address = data.withUnsafeBytes { raw -> String? in
                    var ipv4 = raw.loadUnaligned(as: sockaddr_in.self)
                    guard Int32(ipv4.sin_family) == AF_INET else { return nil }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    guard inet_ntop(AF_INET, &ipv4.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
                    return String(cString: buffer)
                }
                if let address, NetworkLight.privateAddress(address), !next.contains(where: { $0.address == address }) {
                    next.append(Pi(name: service.name, address: address, speakerID: id))
                }
            }
        }
        found = next.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct SpeakerPairing: View {
    @ObservedObject var nearby: NearbySpeakers
    let onConnected: (SpeakerOwner, DesktopState) -> Void
    @State private var host = ""
    @State private var code = ""
    @State private var manual = false
    @State private var scanning = false
    @State private var warning: String?
    @State private var pairing: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Pair a Pi", systemImage: "hifispeaker.2.fill")
                .font(.title2.bold()).foregroundStyle(Color.amber)
            Text("Join your Pi’s home Wi-Fi. Scan the QR code shown at the end of setup.")
            Button { scan() } label: {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }.buttonStyle(.borderedProminent)
            if pairing != nil { ProgressView("Checking your speaker…") }
            if let warning { Text(warning).foregroundStyle(.orange) }
            if !nearby.found.isEmpty {
                Text("Nearby speakers").font(.headline)
                ForEach(nearby.found) { pi in
                    Button {
                        host = pi.address
                        manual = true
                    } label: {
                        HStack {
                            Text(verbatim: pi.name).lineLimit(1)
                            Spacer()
                            Text(pi.address).monospacedDigit()
                            Image(systemName: host == pi.address ? "checkmark.circle.fill" : "chevron.right")
                        }.frame(minHeight: 44)
                    }
                }
            } else if nearby.unavailable {
                Text("Allow Local Network in Settings → Apps → Atlas to find your Pi.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            DisclosureGroup("Enter a pairing code", isExpanded: $manual) {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Pi address", text: $host)
                        .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                    SecureField("32-character owner code", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Pair speaker") {
                        if let owner = manualOwner { verify(owner) }
                    }.buttonStyle(.bordered).disabled(manualOwner == nil)
                }.padding(.top, 8).textFieldStyle(.roundedBorder)
            }
            Text("Need the code again? Run this on the Pi and keep the code private.").font(.footnote)
            Text("sudo atlas-speaker pair").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }
        .disabled(pairing != nil)
        .onDisappear { pairing?.cancel(); pairing = nil; code = "" }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                SpeakerQRScanner { payload in
                    scanning = false
                    guard let payload, let owner = SpeakerOwner.scan(payload, isLocal: NetworkLight.privateAddress) else {
                        warning = "Couldn’t scan an Atlas Speaker code. Try again or enter the code below."
                        return
                    }
                    verify(owner)
                }
                .navigationTitle("Scan your Pi’s code").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { scanning = false } }
            }
        }
    }

    private var manualOwner: SpeakerOwner? {
        SpeakerOwner.parse(host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                           code: code.trimmingCharacters(in: .whitespacesAndNewlines),
                           isLocal: NetworkLight.privateAddress)
    }

    private func scan() {
        warning = nil
        Task {
            guard DataScannerViewController.isSupported,
                  await AVCaptureDevice.requestAccess(for: .video),
                  DataScannerViewController.isAvailable else {
                warning = "Camera unavailable. Allow Camera in Settings → Apps → Atlas or enter the code below."
                manual = true
                return
            }
            scanning = true
        }
    }

    private func verify(_ owner: SpeakerOwner) {
        guard pairing == nil else { return }
        warning = nil
        pairing = Task {
            defer { pairing = nil }
            do {
                let (reply, verified) = try await DesktopClient.speaker(nil, owner: owner, nearby: nearby.found.map(\.address))
                try Task.checkCancellation()
                do { try SpeakerKeychain.save(verified) }
                catch {
                    warning = "Couldn’t save this speaker in Keychain. Unlock your phone and try again."
                    return
                }
                code = ""
                onConnected(verified, reply)
            } catch {
                guard !Task.isCancelled else { return }
                warning = "Couldn’t verify this Pi. Check the code, home Wi-Fi and Local Network access, then retry."
            }
        }
    }
}

private struct SpeakerQRScanner: UIViewControllerRepresentable {
    let finish: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        let coordinator = context.coordinator
        DispatchQueue.main.async { [weak scanner] in
            guard let scanner, scanner.delegate != nil else { return }
            do { try scanner.startScanning() }
            catch { coordinator.complete(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.delegate = nil
        controller.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private var finish: ((String?) -> Void)?
        init(finish: @escaping (String?) -> Void) { self.finish = finish }
        func complete(_ value: String?) {
            let callback = finish
            finish = nil
            callback?(value)
        }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    complete(value)
                    break
                }
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            complete(nil)
        }
    }
}
