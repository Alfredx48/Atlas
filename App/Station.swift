import SwiftUI

struct Station: View {
    struct Snapshot: Decodable {
        let uptime: Int
        let scripts: [String]
    }
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: Snapshot?
    @State private var pending: String?
    @State private var message = ""
    @State private var busy = false
    @State private var preparing = false
    @State private var job: Task<Void,Never>?
    @State private var wakeOffer = false

    var body: some View {
        NavigationStack {
            List {
                OrbitBanner(caption: "Atlas Desktop", title: "Workstation", detail: snapshot.map { "Last check · Up for \($0.uptime / 60) h \($0.uptime % 60) min" } ?? "No current reading")
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if busy { ProgressView(preparing ? "Waiting for Windows…" : "Contacting controller…") }
                if !message.isEmpty { Text(message).accessibilityLabel("PC status. " + message) }
                Group {
                    Section("Session") {
                        Button { run("coding") } label: { Label("Start Coding", systemImage: "chevron.left.forwardslash.chevron.right") }
                        Button { run("status") } label: { Label("Check status", systemImage: "arrow.clockwise") }
                        Button { run("wake") } label: { Label("Wake PC", systemImage: "sunrise") }
                        Button { run("lock") } label: { Label("Lock", systemImage: "lock") }
                    }
                    if let snapshot {
                        Section("Approved scripts") {
                            if snapshot.scripts.isEmpty { Text("Approve scripts on your desktop to list them here.").foregroundStyle(.secondary) }
                            ForEach(snapshot.scripts.sorted(),id: \.self) { name in
                                Button(name) { pending = "script:" + name }
                            }
                        }
                    }
                    Section("Power") {
                        ForEach(["Sleep","Restart","Shut down"],id: \.self) { action in
                            Button(action,role: .destructive) { pending = action }
                        }
                    }
                }.disabled(busy)
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("PC controls").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog(pending ?? "",isPresented: Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),titleVisibility:.visible,presenting:pending) { action in
                Button("Confirm",role:.destructive) {
                    if action.hasPrefix("script:") { run("script",String(action.dropFirst(7))) }
                    else {
                        let name = action == "Shut down" ? "shutdown" : action.lowercased()
                        run(name,"confirm-" + name)
                    }
                }
            } message: { _ in Text("Run this action on your paired PC? Unsaved work may be interrupted.") }
            .alert("Desktop unavailable",isPresented:$wakeOffer) {
                Button("Wake and open T3 Code") { run("prepare") }
                Button("Cancel",role:.cancel) {}
            } message: { Text("Atlas Core can send a wake packet and wait up to a minute for Atlas Desktop. Windows must have a signed-in session.") }
            .onAppear { run("status") }
            .onDisappear { job?.cancel() }
        }
    }

    private func request(_ command: String, _ target: String? = nil) async throws -> String {
        let wake = command == "wake"
        guard let host = wake ? DesktopClient.coreHost : DesktopClient.desktopHost,
              let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
        try Task.checkCancellation()
        let reply = try await DesktopClient.send(DesktopRequest(action: wake ? "wakePC" : "station",target: target, scene: command),host:host,key:key,allowFallback:false)
        return reply.message
    }

    private func run(_ command: String,_ target: String? = nil) {
        guard !busy else { return }
        busy = true
        message = ""
        job = Task { @MainActor in
            defer { busy = false; preparing = false }
            do {
                var action = command
                if command == "prepare" {
                    guard DesktopClient.desktopHost != nil else { throw LinkError.auth }
                    message = try await request("wake")
                    guard message.hasPrefix("Wake packet sent") else { return }
                    preparing = true
                    let deadline = Date.now.addingTimeInterval(60)
                    while Date.now < deadline {
                        try await Task.sleep(for: .seconds(3))
                        if let text = try? await request("status"), let state = try? JSONDecoder().decode(Snapshot.self,from:Data(text.utf8)) {
                            snapshot = state
                            break
                        }
                    }
                    guard snapshot != nil, Date.now < deadline else { message = "Windows hasn’t reconnected. Check sign-in."; return }
                    action = "coding"
                }
                let reply = try await request(action,target)
                if action == "status" {
                    snapshot = try JSONDecoder().decode(Snapshot.self,from:Data(reply.utf8))
                } else { message = reply }
            } catch LinkError.auth {
                message = "Pair the desktop for controls and Atlas Core for wake in More → Connection."
            } catch {
                snapshot = nil
                message = "No response. Check Tailscale and the companion version. Verify PC state before retrying."
                wakeOffer = command == "coding" && !Task.isCancelled
            }
        }
    }
}
