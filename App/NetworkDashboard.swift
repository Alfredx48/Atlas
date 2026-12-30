import SwiftUI
import Charts
import Security

private enum DNSVault {
    static let query: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"Atlas.PiHole",
        kSecAttrAccount as String:"connection"
    ]

    static func load() throws -> DNSConnection? {
        var search = query
        search[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary,&value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw DNSProblem.storage }
        return try JSONDecoder().decode(DNSConnection.self,from:data)
    }

    static func save(_ connection: DNSConnection) throws {
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(connection)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw DNSProblem.storage }
    }

    static func forget() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw DNSProblem.storage }
    }
}

struct NetworkDashboard: View {
    @Environment(\.scenePhase) private var phase
    @State private var host = ""
    @State private var password = ""
    @State private var connected = false
    @State private var busy = false
    @State private var issue = ""
    @State private var report: DNSSnapshot?
    @State private var pending: DNSChange?
    @State private var domain = ""
    @State private var forget = false
    @State private var hours = 24
    @State private var domainError = false

    var body: some View {
        List {
            if busy && report == nil { ProgressView("Checking Pi-hole…") }
            if !issue.isEmpty {
                Section {
                    Text(issue).foregroundStyle(Color.amber)
                    if report != nil { Text("Showing the last successful check.") }
                }
            }
            if connected {
                if let report { overview(report); domains(report) }
                Section {
                    Button(busy ? "Checking Pi-hole…" : "Refresh now") { Task { await load() } }
                    Button("Forget Pi-hole login",role:.destructive) { forget = true }
                } footer: { Text("Disconnecting removes the saved app password. Your Wi-Fi DNS settings stay the same.") }
            } else {
                Section {
                    TextField("atlas.example.ts.net",text:$host)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Pi-hole app password",text:$password)
                    Button("Connect to Pi-hole") { Task { await load(pair:true) } }
                        .disabled(host.isEmpty || password.isEmpty)
                } header: { Text("Private dashboard") } footer: {
                    Text("Connect Tailscale and paste the address from your Pi-hole dashboard in Safari. Verify the hostname before entering a dedicated Pi-hole app password. Atlas saves it in this iPhone’s Keychain. Anyone with access to the unlocked app can manage filtering.")
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Network")
        .alert(DNSProblem.domain.localizedDescription,isPresented:$domainError) { Button("OK",role:.cancel) {} }
        .scrollContentBackground(.hidden).background(Color.midnight)
        .refreshable { if connected { await load() } }
        .task { await load() }
        .task(id:report?.updated) {
            guard let data = report else { return }
            let interval = min(60, max(1, (data.filter.timer ?? 60) + 1))
            do { try await Task.sleep(for:.seconds(interval)) } catch { return }
            if connected && phase == .active && issue.isEmpty { await load() }
        }
        .onChange(of:phase) { _, next in
            if next == .active && connected { Task { await load() } }
            if next == .background { password = ""; pending = nil; report = nil; domain = "" }
        }
        .overlay { if phase != .active { Color.midnight.ignoresSafeArea() } }
        .confirmationDialog("Change Pi-hole for every device using it?",isPresented:Binding(
            get:{ pending != nil },set:{ if !$0 { pending = nil } }
        ),titleVisibility:.visible,presenting:pending) { action in
            Button(action.title,role:.destructive) { Task { await load(change:action) } }
            Button("Cancel",role:.cancel) {}
        } message: { action in Text(action.explanation) }
        .confirmationDialog("Remove the saved Pi-hole connection?",isPresented:$forget,titleVisibility:.visible) {
            Button("Disconnect",role:.destructive) {
                do {
                    try DNSVault.forget()
                    connected = false; report = nil; host = ""; domain = ""; issue = ""
                } catch { issue = DNSProblem.storage.localizedDescription }
            }
        }
    }

    @ViewBuilder private func overview(_ data: DNSSnapshot) -> some View {
        let on = data.filter.blocking == .enabled
        let counts = data.summary.queries
        Section {
            Label(on ? "Filtering on" : "Filtering off",systemImage:on ? "checkmark.shield.fill" : "shield.slash")
                .font(.headline).foregroundStyle(on ? Color.green : Color.amber)
            if let seconds = data.filter.timer {
                Text("Scheduled change at " + data.updated.addingTimeInterval(seconds).formatted(date:.omitted,time:.standard))
            }
            Button(on ? "Pause for 5 minutes" : "Resume filtering") { pending = on ? .pause : .resume }
                .disabled(!issue.isEmpty || (on && data.filter.timer != nil))
        } header: { Text("Pi-hole · " + data.updated.formatted(date:.abbreviated,time:.standard)) }
        Section {
            Text(counts.blocked.formatted() + " blocked")
                .font(.largeTitle.bold()).monospacedDigit().foregroundStyle(Color.amber)
            let rate = Double(counts.blocked) / Double(max(counts.total,1))
            ProgressView(value:min(1,max(0,rate))).tint(Color.amber)
            Text(rate.formatted(.percent.precision(.fractionLength(1))) + " of " + counts.total.formatted() + " DNS requests")
            LabeledContent("Domains on lists",value:data.summary.gravity.domains_being_blocked.formatted())
        } footer: { Text("All Pi-hole clients, including health checks. Last 24 hours or since startup.") }
        Section("DNS traffic") {
            Picker("Chart range",selection:$hours) {
                Text("1 hour").tag(1); Text("6 hours").tag(6); Text("24 hours").tag(24)
            }.pickerStyle(.segmented)
            let points = data.history.filter { $0.timestamp >= data.updated.timeIntervalSince1970 - Double(hours * 3600) - 300 }
            if points.isEmpty { Text("Waiting for traffic history.") }
            else {
                Chart(points,id: \.timestamp) { sample in
                    let time = Date(timeIntervalSince1970:sample.timestamp)
                    LineMark(x:.value("Time",time), y:.value("Requests",sample.total))
                        .foregroundStyle(by:.value("Series","Total"))
                    LineMark(x:.value("Time",time), y:.value("Requests",sample.blocked))
                        .foregroundStyle(by:.value("Series","Blocked"))
                }
                .chartForegroundStyleScale(["Total":Color.cyan,"Blocked":Color.amber])
                .frame(height:190)
            }
        }
    }

    @ViewBuilder private func domains(_ data: DNSSnapshot) -> some View {
        Section("Most blocked") {
            if data.top.isEmpty { Text("No blocked domains yet.") }
            ForEach(data.top,id: \.domain) { item in
                Button {
                    propose(item.domain)
                } label: {
                    VStack(alignment:.leading) {
                        LabeledContent(item.domain,value:item.count.formatted())
                        ProgressView(value:Double(item.count),total:Double(max(1,data.top.first?.count ?? 1))).tint(Color.amber)
                    }
                }.accessibilityHint("Review an exact allowlist exception")
                .disabled(!issue.isEmpty)
            }
            if !data.top.isEmpty { Text("Tap a domain to review an exception.").font(.caption).foregroundStyle(.secondary) }
        }
        Section("Recent blocks") {
            if data.recent.isEmpty { Text("No recent blocks.") }
            ForEach(data.recent,id: \.id) { event in
                LabeledContent(event.domain,value:Date(timeIntervalSince1970:event.time).formatted(date:.omitted,time:.standard))
            }
        }
        Section {
            TextField("example.org",text:$domain).textInputAutocapitalization(.never)
                .autocorrectionDisabled().keyboardType(.URL)
            Button("Allow exact domain") { propose(domain) }.disabled(domain.isEmpty || !issue.isEmpty)
            ForEach(data.allowed,id: \.domain) { entry in
                HStack {
                    Text(entry.domain)
                    if !entry.enabled { Text("Disabled").font(.caption) }
                    Spacer()
                    Button("Remove",role:.destructive) { pending = .remove(entry.domain) }
                        .disabled(!issue.isEmpty)
                }
            }
        } header: { Text("Exact allowlist") } footer: {
            Text("New exceptions apply to the default group. Removing a rule deletes it for every group assigned to it.")
        }
    }

    private func propose(_ value: String) {
        do { pending = .allow(try DNSConnection.domain(value)) }
        catch { domainError = true }
    }
    @MainActor private func load(pair: Bool = false, change: DNSChange? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let settings: DNSConnection
            if pair { settings = DNSConnection(host:host,password:password) }
            else if let saved = try DNSVault.load() { settings = saved; connected = true }
            else { return }
            let fresh = try await PiHoleClient.read(settings,applying:change)
            if pair { try DNSVault.save(settings); password = ""; connected = true }
            if phase != .background { report = fresh }
            issue = ""
            if change != nil { domain = "" }
        } catch {
            issue = change != nil ? DNSProblem.rejected.localizedDescription :
                ((error as? DNSProblem) ?? .unavailable).localizedDescription
        }
    }
}

private extension DNSChange {
    var title: String {
        switch self {
        case .pause: return "Pause for 5 minutes"
        case .resume: return "Resume now"
        case .allow: return "Allow domain"
        case .remove: return "Remove exception"
        }
    }
    var explanation: String {
        switch self {
        case .pause: return "Ads and trackers may load until Pi-hole resumes automatically."
        case .resume: return "Turn filtering on and clear any existing timer."
        case .allow(let name): return "Allow \(name) in the default group. This may let ads and trackers through."
        case .remove(let name): return "Delete the exact rule for \(name) from all assigned groups. Blocklists may block it again."
        }
    }
}
