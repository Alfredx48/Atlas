import SwiftUI

struct AtlasWatchView: View {
    private static let watchTime: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    @State private var snapshot: DesktopState?
    @State private var busy = false
    @State private var problem = ""
    @State private var remove: DesktopState.Grant?
    @State private var name = "iPhone"
    @AppStorage("watchLastContact") private var contact = 0.0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section("Atlas Core") {
                if !problem.isEmpty { Text(problem).foregroundStyle(Color.amber) }
                if contact > 0 { Text("Last contact " + Date(timeIntervalSince1970:contact).formatted()) }
                if busy { ProgressView("Contacting Core") }
                Button("Check now") { Task { await check() } }.disabled(busy)
                Text("Alerts appear here when Atlas can check. An awake desktop can warn if Core stops responding.").font(.footnote)
            }
            if let snapshot {
                if let report = snapshot.watch {
                    Section("Network & devices") {
                        TimelineView(.periodic(from:.now, by:30)) { tick in
                            if let stamp = Self.watchTime.date(from:report.updatedAt),
                               abs(tick.date.timeIntervalSince(stamp)) < 180 {
                                Text("Checked " + stamp.formatted())
                            } else { Text("Readings are stale").foregroundStyle(Color.amber) }
                        }
                        readings(report.checks)
                    }
                    Section("Recent alerts & recoveries") {
                        if report.events.isEmpty { Text("No incidents recorded") }
                        readings(report.events)
                    }
                } else { Text("Watch isn’t reporting yet.") }
                WatchSubscription(snapshot:snapshot) { await check() }
                Section("Device access") {
                    if snapshot.shared == true {
                        Text("The shared code still works. Removing a device key leaves shared access intact.")
                    }
                    if snapshot.access?.id == "shared" {
                        TextField("Device name",text:$name)
                        Button("Give this iPhone its own admin key") {
                            Task { await check(.init(action:"enrollClient",name:name,role:"admin")) }
                        }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || name.utf16.count > 40)
                    }
                    ForEach(snapshot.clients ?? []) { client in
                        VStack(alignment:.leading) {
                            Text((client.name ?? "Device") + (snapshot.access?.id == client.id ? " · This device" : ""))
                            Text(client.role + " · " + String(client.id.suffix(6))).font(.caption)
                            Text(client.seen.map { "Last seen " + $0 } ?? "No activity since restart").font(.footnote)
                            if client.id != snapshot.access?.id {
                                Button("Remove key",role:.destructive) { remove = client }
                            }
                        }
                    }
                }.disabled(busy)
            }
        }
        .scrollContentBackground(.hidden).background(Color.midnight).navigationTitle("Atlas Watch")
        .alert("Remove device key?",isPresented:Binding(get:{remove != nil},set:{if !$0 {remove=nil}}),presenting:remove) { client in
            Button("Remove",role:.destructive) { Task { await check(.init(action:"revokeClient",target:client.id)) } }
            Button("Cancel",role:.cancel) {}
        } message: { client in Text("Remove access for " + (client.name ?? client.id) + "? Other keys will keep working.") }
        .task(id:phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await check()
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
    }

    private func readings(_ rows:[DesktopState.Report.Reading]) -> some View {
        ForEach(rows.indices,id:\.self) { index in
            let row = rows[index]
            VStack(alignment:.leading) {
                Text(row.label + " · " + row.state.capitalized).bold()
                Text(row.detail)
                if let at = row.at, let stamp = Self.watchTime.date(from:at) { Text(stamp.formatted()).font(.footnote) }
            }.accessibilityElement(children:.combine)
        }
    }

    @MainActor private func check(_ action:DesktopRequest? = nil) async {
        guard !busy else { return }
        guard let host = DesktopClient.coreHost, var key = DesktopClient.savedKey(for:host) else {
            snapshot=nil
            problem="Pair Atlas Core in Connection first."
            return
        }
        busy=true
        defer {busy=false}
        do {
            if let action {
                let reply = try await DesktopClient.send(action,host:host,key:key,allowFallback:false)
                guard reply.isCore, reply.error == nil else { problem=reply.message; return }
                if action.action == "enrollClient" {
                    guard let fresh = DesktopClient.key(reply.key ?? ""), let id=reply.client?.id else {throw LinkError.response}
                    let verify = try await DesktopClient.send(.init(action:"list"),host:host,key:fresh,allowFallback:false)
                    guard verify.isCore, verify.access?.id==id else {throw LinkError.auth}
                    try DesktopClient.personalizeCore(host,old:key,new:fresh)
                    key=fresh
                }
            }
            let state = try await DesktopClient.send(.init(action:"watchStatus"),host:host,key:key,allowFallback:false)
            guard state.isCore, state.access != nil else {throw LinkError.response}
            contact=Date.now.timeIntervalSince1970
            snapshot=state
            problem=""
        } catch {
            snapshot=nil
            problem=action == nil ? "Unable to check Watch. Verify your connection and Core version." : "Change couldn’t be verified. Refresh device access before retrying."
        }
    }
}
