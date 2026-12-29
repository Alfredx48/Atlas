import SwiftUI
import UserNotifications
import UIKit

private final class StationAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = StationAlerts()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier == "station-ready" ? [.banner,.sound] : []
    }
}

struct Station: View {
    let connect: () -> Void
    private var paired: Bool { DesktopClient.desktopHost.map { DesktopClient.savedKey(for:$0) != nil } ?? false }
    private var core: Bool { DesktopClient.coreHost.map { DesktopClient.savedKey(for:$0) != nil } ?? false }
    struct Snapshot: Decodable {
        let uptime: Int
        let scripts: [String]
        struct Metrics: Decodable {
            let cpu, gpu, ram: Int?
            let temperature: Double?
            let free: Int64?
        }
        struct TimerPlan: Decodable {
            let action: String
            let deadline: Int
            var date: Date { Date(timeIntervalSince1970: Double(deadline)) }
        }
        var network: String?
        var metrics: Metrics?
        var coding: Bool?
        var timer: TimerPlan?
        var running, lastResult: String?
    }
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: Snapshot?
    @State private var pending: String?
    @State private var message = ""
    @State private var busy = false
    @State private var preparing = false
    @State private var job: Task<Void,Never>?
    @State private var wakeOffer = false

    @Environment(\.scenePhase) private var phase
    @State private var checked: Date?
    @State private var offline = false
    @State private var refreshing = false
    @State private var generation = 0
    @State private var delay = 30
    @State private var powerAction = "Sleep"
    @AppStorage("station.sleepUntil") private var sleepUntil = 0.0
    @AppStorage("station.notify") private var notify = false
    @AppStorage("station.openT3") private var openT3 = true
    private var status: String {
        if !paired { return "Pair your desktop" }
        if preparing { return "Waiting for Windows" }
        if offline { return sleepUntil > Date.now.timeIntervalSince1970 ? "Likely asleep · Sleep requested" : "Offline · No response" }
        guard let snap = snapshot else { return "Checking status…" }
        let connection = snap.network.map { "Connected via " + $0 } ?? "Online"
        return "\(connection)\nUp for \(snap.uptime / 60) h \(snap.uptime % 60) min"
    }

    @ViewBuilder private var readings: some View {
        if let data = snapshot?.metrics {
            Section("System health") {
                ForEach(["CPU","GPU","RAM"],id: \.self) { label in
                    let value = label == "CPU" ? data.cpu : label == "GPU" ? data.gpu : data.ram
                    LabeledContent(label, value: value.map { "\($0)%" } ?? "—")
                }
                if let t = data.temperature { LabeledContent("GPU temperature", value: "\(Int(t.rounded())) °C") }
                if let bytes = data.free { LabeledContent("System drive free", value: ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)) }
                if let checked { Text("Updated \(checked, style: .time)").font(.footnote).foregroundStyle(.secondary) }
            }.listRowBackground(Color.ink)
        }
    }

    @ViewBuilder private var timerControls: some View {
        if let timer = snapshot?.timer {
            Section("Power timer") {
                Text("\(timer.action == "sleep" ? "Sleep" : "Shut down") at \(timer.date,style:.time)")
                Button("Cancel timer") { run("cancelTimer",String(timer.deadline)) }
            }
        } else if snapshot?.metrics != nil {
            Section {
                Picker("Action", selection:$powerAction) {
                    Text("Sleep").tag("Sleep")
                    Text("Shut down").tag("Shut down")
                }
                Stepper("In \(delay) min",value:$delay,in:5...1440,step:5)
                Button("Set timer") { pending = "\(powerAction) in \(delay) min" }
            } header: { Text("Power timer") } footer: {
                Text("Runs on Windows while Atlas Desktop stays open. Closing Atlas Desktop cancels the timer.")
            }
        }
    }

    private func confirmation(_ action: String) -> String {
        switch action {
        case "script:Start Development": return "Open T3 Code, VS Code and the local Atlas project dashboard on Windows?"
        case "script:Gaming Mode": return "Open Steam and switch Windows to High performance? The power plan stays active until you change it."
        case "script:Backup Projects": return "Copy the latest locally known Atlas main branch to your Pi? Local changes and Git history are excluded."
        case "script:System Health": return "Open a system report on Windows? Live readings are also available here."
        case "script:Restart Ollama": return "Restart Ollama on Windows? This interrupts current AI requests."
        default: return action.hasPrefix("script:") ? "Run this approved script on the paired PC?" : "Unsaved work may be interrupted."
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    OrbitBanner(caption: "Atlas Desktop", title: "Workstation", detail: status)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                if !paired || !core {
                    Section {
                        Text(!paired ? "Pair Atlas Desktop to use PC controls." : "Pair Core to wake this PC remotely.")
                        Button("Connection settings",action:connect)
                    }.listRowBackground(Color.ink)
                }
                if busy { ProgressView(preparing ? "Waiting for Windows…" : "Contacting controller…") }
                if !message.isEmpty { Text(message).accessibilityLabel("PC status. " + message) }
                readings
                Group {
                    if paired || core { Section("Session") {
                        if paired {
                        Button { run(offline && core ? "prepare" : "coding") } label: { Label(offline && core ? "Wake and start coding" : "Start Coding", systemImage: "chevron.left.forwardslash.chevron.right") }
                        Button { run("status") } label: { Label("Check status", systemImage: "arrow.clockwise") }
                        }
                        if core { Button { run("wake") } label: { Label("Wake PC", systemImage: "sunrise") } }
                        if paired { Button { run("lock") } label: { Label("Lock", systemImage: "lock") } }
                    } }
                    if paired {
                        Section {
                            Toggle("Open T3 Code on iPhone",isOn:$openT3)
                            Toggle("Notify when ready",isOn:Binding(get:{notify},set:{ enabled in
                                if !enabled { notify = false; return }
                                Task { @MainActor in
                                    notify = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
                                    if !notify { message = "Allow Atlas notifications in iPhone Settings." }
                                }
                            }))
                        } footer: {
                            Text("Start Coding opens T3 Code once Windows is ready. Keep this screen open during wake or restart. Background checks can stop if iOS suspends Atlas.")
                        }
                    }
                    if let snapshot {
                        Section("Approved scripts") {
                            if let name = snapshot.running { ProgressView("Running " + name) }
                            else if let result = snapshot.lastResult { Text(result).foregroundStyle(.secondary) }
                            if snapshot.scripts.isEmpty { Text("Approve scripts on your desktop to list them here.").foregroundStyle(.secondary) }
                            ForEach(snapshot.scripts.sorted(),id: \.self) { name in
                                Button(name) { pending = "script:" + name }.disabled(snapshot.running != nil)
                            }
                        }
                    }
                    timerControls
                    if paired && snapshot?.timer == nil { Section("Power") {
                        ForEach(["Sleep","Restart","Shut down"],id: \.self) { action in
                            Button(action,role: .destructive) { pending = action }
                        }
                    } }
                }.listRowBackground(Color.ink).disabled(busy)
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("PC controls").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog(pending.map { $0.hasPrefix("script:") ? String($0.dropFirst(7)) : $0 } ?? "",isPresented: Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),titleVisibility:.visible,presenting:pending) { action in
                Button(action.hasPrefix("script:") ? "Run script" : action,role:.destructive) {
                    if action.hasPrefix("script:") { run("script",String(action.dropFirst(7))) }
                    else if action.contains(" in ") {
                        run("schedule","confirm-" + (powerAction == "Sleep" ? "sleep" : "shutdown") + ":" + String(delay))
                    } else {
                        let name = action == "Shut down" ? "shutdown" : action.lowercased()
                        run(name,"confirm-" + name)
                    }
                }
            } message: { action in Text(confirmation(action)) }
            .alert("Desktop unavailable",isPresented:$wakeOffer) {
                Button("Wake and open T3 Code") { run("prepare") }
                Button("Cancel",role:.cancel) {}
            } message: { Text("Atlas Core can send a wake packet and wait up to a minute for Atlas Desktop. Windows must have a signed-in session.") }
            .task(id: phase) {
                guard phase == .active, paired else { return }
                while !Task.isCancelled {
                    if !busy { await refresh() }
                    do { try await Task.sleep(for:.seconds(5)) } catch { return }
                }
            }
            .onDisappear { job?.cancel() }
            .onChange(of:phase) { _, state in
                if state == .active && checked.map({ Date.now.timeIntervalSince($0) > 15 }) == true {
                    snapshot = nil
                }
            }
        }
    }

    private func request(_ command: String, _ target: String? = nil) async throws -> DesktopState {
        let wake = command == "wake"
        guard let host = wake ? DesktopClient.coreHost : DesktopClient.desktopHost,
              let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
        try Task.checkCancellation()
        return try await DesktopClient.send(DesktopRequest(action: wake ? "wakePC" : "station",target: target, scene: command),host:host,key:key,allowFallback:false)
    }

    private func read() async throws -> Snapshot {
        let response = try await request("status")
        try Task.checkCancellation()
        var state = try JSONDecoder().decode(Snapshot.self,from:Data(response.message.utf8))
        state.network = response.contactedHost.map { response.networkName(fallbackHost: $0) }
        return state
    }

    private func record(_ state: Snapshot) {
        checked = .now
        offline = false
        snapshot = state
        if sleepUntil < Date.now.timeIntervalSince1970 + 86385 { sleepUntil = 0 }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let version = generation
        do {
            let state = try await read()
            if version == generation { record(state) }
        } catch {
            guard version == generation, !Task.isCancelled else { return }
            if let timer = snapshot?.timer, timer.action == "sleep",
               abs(timer.date.timeIntervalSinceNow) < 60 { markSleep() }
            offline = true
            snapshot = nil
            if error is DecodingError { message = "Check the desktop version and approved script configuration." }
        }
    }

    private func markSleep() { sleepUntil = Date.now.addingTimeInterval(86400).timeIntervalSince1970 }

    private func ready(_ text: String) async {
        message = text
        guard notify else { return }
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = StationAlerts.shared }
        let content = UNMutableNotificationContent()
        content.title = "Atlas Desktop"
        content.body = text
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"station-ready",content:content,trigger:nil))
    }

    private func waitForPC(restarting: Bool) async throws -> Bool {
        preparing = true
        let previous = snapshot?.uptime
        snapshot = nil
        let deadline = Date.now.addingTimeInterval(120)
        var disconnected = false
        while Date.now < deadline {
            try await Task.sleep(for:.seconds(3))
            guard let state = try? await read() else { disconnected = true; continue }
            if restarting && !disconnected && state.uptime >= (previous ?? 0) { continue }
            record(state)
            sleepUntil = 0
            return true
        }
        offline = true
        message = "Couldn’t confirm startup. Check Windows sign-in and Atlas Desktop."
        return false
    }

    private func run(_ command: String,_ target: String? = nil) {
        guard !busy else { return }
        generation += 1
        busy = true
        message = ""
        job = Task { @MainActor in
            var background = UIBackgroundTaskIdentifier.invalid
            defer {
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
                busy = false
                preparing = false
            }
            do {
                if command == "status" { record(try await read()); return }
                if ["prepare","wake","restart","coding"].contains(command) {
                    background = UIApplication.shared.beginBackgroundTask(withName:"Check workstation") { job?.cancel() }
                }
                if command == "wake" || command == "prepare" {
                    message = try await request("wake").message
                    guard message.hasPrefix("Wake packet sent"), paired else { return }
                    guard try await waitForPC(restarting:false) else { return }
                    if command == "wake" { await ready("Windows is online."); return }
                }
                if command == "coding" || command == "prepare" {
                    if command == "coding" && core {
                        do { record(try await read()) }
                        catch LinkError.auth { throw LinkError.auth }
                        catch { wakeOffer = !Task.isCancelled; offline = true; snapshot = nil; return }
                    }
                    message = try await request("coding").message
                    guard message == "Request sent to Windows." else { return }
                    for _ in 0..<12 {
                        try await Task.sleep(for:.seconds(1))
                        if let state = try? await read(), state.coding == true {
                            record(state)
                            await ready("T3 Code is running on Windows.")
                            if openT3 && phase == .active, let url = URL(string:"t3code://"),
                               !(await UIApplication.shared.open(url)) { message = "T3 Code is running. Open the paired T3 app on your phone." }
                            return
                        }
                    }
                    message = "Launch requested. Couldn’t verify T3 Code."
                    return
                }
                message = try await request(command,target).message
                if command == "sleep" && message.hasPrefix("Sleep queued") { markSleep() }
                if command == "restart" && message.hasPrefix("Power change queued") {
                    if try await waitForPC(restarting:true) { await ready("Windows is back online.") }
                } else if ["schedule","cancelTimer","script"].contains(command) {
                    record(try await read())
                }
            } catch LinkError.auth {
                message = "Pair the desktop for controls and Atlas Core for wake in More → Connection."
            } catch {
                if Task.isCancelled { return }
                snapshot = nil
                offline = true
                message = "No response. Check the connection and verify PC state before retrying."
            }
        }
    }
}
