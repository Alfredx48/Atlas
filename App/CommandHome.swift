import SwiftUI
import Charts

struct CommandHome: View {
    let speaker, lights, desktop: () -> Void
    @Binding var presenting: Bool
    @Binding var ready: Bool
    let openLighting: (VoiceLighting) -> Void
    @State private var pendingLighting: VoiceLighting?
    @Environment(\.scenePhase) private var phase
    @AppStorage("atlas.command.host") private var customHost = ""
    @State private var draft = ""
    @State private var link: CommandLink?
    @State private var report: CommandReport?
    @State private var message = ""
    @State private var loading = false
    @State private var busy = false
    @State private var page: Page?
    @State private var pin = ""
    @State private var pinID = UUID()
    @State private var days = 7
    @State private var revision = 0
    private enum Page: String, Identifiable {
        case setup, voice, network, system, air
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Command Center").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if loading || busy { ProgressView() }
                Button { draft = customHost; page = .setup } label: {
                    Image(systemName: "network").frame(width: 44, height: 44)
                }.accessibilityLabel("Command Center connection").disabled(busy)
            }
            if !message.isEmpty && page == nil { Text(message).font(.subheadline).foregroundStyle(Color.amber) }
            if let report {
                controls(report)
                networkCard(report)
                systemCard(report)
            } else if !loading {
                Button("Reconnect") { Task { await refresh() } }.buttonStyle(.bordered)
            }
        }
        .sheet(item: $page, onDismiss: {
            pin = ""; presenting = false
            if let request = pendingLighting {
                pendingLighting = nil
                openLighting(request)
            }
            Task { await refresh() }
        }) { current in
            if current == .voice, let link {
                CommandVoice(link: link) { request in
                    pendingLighting = request
                    page = nil
                }
            } else {
                NavigationStack {
                    List {
                        if current == .setup { setup }
                        else if let report {
                            switch current {
                            case .network: history(report)
                            case .system: system(report)
                            case .air: airplay(report)
                            default: EmptyView()
                            }
                        }
                        if !message.isEmpty { Text(message).foregroundStyle(Color.amber) }
                    }
                    .navigationTitle(title(current))
                    .toolbar { Button("Done") { page = nil } }
                }.tint(Color.amber)
            }
        }
        .onChange(of: report != nil, initial: true) { _, connected in ready = connected }
        .onChange(of: page) { _, next in presenting = next != nil; pin = "" }
        .onChange(of: phase) { _, next in if next != .active { pin = ""; pinID = UUID() } }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if page == nil { await refresh() }
                do { try await Task.sleep(for: .seconds(20)) } catch { break }
            }
        }
    }

    private func title(_ page: Page) -> String {
        switch page {
        case .setup: return "Connection"
        case .voice: return "Atlas Voice"
        case .network: return "Internet history"
        case .air: return "AirPlay"
        case .system: return "Raspberry Pi"
        }
    }

    private var setup: some View {
        Section {
            TextField("atlas.example.ts.net", text: $draft)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("Connect") {
                do {
                    let next = try CommandLink(draft)
                    reconnect(next.host)
                } catch { message = "Enter the full Tailscale name of your Pi." }
            }.disabled(busy)
            Button("Use paired Atlas Core") { reconnect("") }.disabled(busy)
        } header: { Text("Private dashboard") } footer: {
            Text("Keep Tailscale connected. Atlas can find Command Center through your paired Pi, or you can paste its private HTTPS address here. Use only your own Pi.")
        }
    }

    private func reconnect(_ host: String) {
        revision += 1
        loading = false
        customHost = host
        link = nil
        report = nil
        message = ""
        page = nil
    }

    private func refresh() async {
        guard !busy, !loading, phase == .active else { return }
        let version = revision
        loading = true
        defer { if version == revision { loading = false } }
        do {
            let endpoint: CommandLink
            if !customHost.isEmpty { endpoint = try CommandLink(customHost) }
            else if let host = DesktopClient.coreHost, let key = DesktopClient.savedKey(for: host) {
                let reply = try await DesktopClient.send(DesktopRequest(action: "speaker"), host: host, key: key, allowFallback: false)
                guard reply.isCore, let address = reply.speaker?.commandHost else { throw URLError(.cannotFindHost) }
                endpoint = try CommandLink(address)
            } else { throw URLError(.cannotFindHost) }
            let next: CommandReport = try await endpoint.fetch("status")
            guard version == revision, !Task.isCancelled else { return }
            if report == nil { message = "" }
            link = endpoint
            report = next
        } catch {
            guard version == revision, !Task.isCancelled else { return }
            report = nil
            link = nil
            message = "Connect Tailscale and pair Atlas Core, or enter your Pi’s address using the network button."
        }
    }

    private func run(_ path: String) {
        guard !busy, let link else { return }
        revision += 1
        loading = false
        busy = true
        message = ""
        let token = UUID()
        pinID = token
        Task { @MainActor in
            do {
                let reply: String = try await link.fetch(path)
                if path == "pin" {
                    if token == pinID && phase == .active && page == .air { pin = reply }
                } else { message = reply }
            } catch { message = "Couldn’t confirm the request. Check Tailscale and try again." }
            busy = false
            if path != "pin" { await refresh() }
        }
    }

    private func controls(_ r: CommandReport) -> some View {
        VStack(spacing: 16) {
            row("mic.fill", "Atlas Voice", r.voice ? "Ready • Tap to speak" : "Desktop voice offline") { page = .voice }
                .disabled(!r.voice)
            Divider()
            row("lightbulb.2.fill", "Lights", r.lamps.map { "\(r.on ?? 0) of \($0) on" } ?? "Open devices", lights)
            HStack {
                action("All on", "do/on")
                action("All off", "do/off")
            }.disabled(r.lamps == nil)
            Divider()
            row("hifispeaker.2.fill", "Atlas Speaker", speakerDetail(r), speaker)
            HStack {
                if let muted = r.muted { action(muted ? "Unmute" : "Mute", muted ? "do/unmute" : "do/mute") }
                Button("AirPlay") { page = .air }.frame(maxWidth: .infinity)
            }
            Divider()
            row("desktopcomputer", "Workstation", r.desktop.map { $0 ? "Online on Tailscale" : "Offline on Tailscale" } ?? "Check desktop", desktop)
            action("Wake desktop", "do/wake")
        }.buttonStyle(.bordered).commandPanel()
    }

    private func speakerDetail(_ r: CommandReport) -> String {
        let status = r.connected == true ? (r.muted == true ? "Muted" : r.playing == true ? "Playing" : "Connected") : "Check speaker"
        return status + " • " + (r.eq?.capitalized ?? "Spotify") + " EQ"
    }

    private func row(_ symbol: String, _ name: String, _ detail: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title2).foregroundStyle(Color.amber).frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func action(_ name: String, _ path: String) -> some View {
        Button { run(path) } label: { Text(name).frame(maxWidth: .infinity) }.disabled(busy)
    }

    private func number(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(0...1))) ?? "—"
    }

    private func networkCard(_ r: CommandReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            row("speedometer", "Internet", r.history.last?.date.formatted(date: .abbreviated, time: .shortened) ?? "No samples yet") { page = .network }
            metrics(r.history.last)
            if r.history.count > 1 { plot(r.samples(days: 7)).frame(height: 108) }
        }.commandPanel()
    }

    private func metrics(_ sample: CommandReport.Sample?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { metric("↓ Mbps", sample?.down, .mint); metric("↑ Mbps", sample?.up, .cyan); metric("ms", sample?.ms, .primary) }
            VStack { metric("↓ Mbps", sample?.down, .mint); metric("↑ Mbps", sample?.up, .cyan); metric("ms", sample?.ms, .primary) }
        }
    }

    private func metric(_ label: String, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(color)
            Text(number(value)).font(.title3.bold()).monospacedDigit().fixedSize()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func plot(_ rows: [CommandReport.Sample]) -> some View {
        Chart(rows) { sample in
            if let down = sample.down {
                LineMark(x: .value("Time", sample.date), y: .value("Mbps", down), series: .value("Flow", "Down"))
                    .foregroundStyle(Color.mint).symbol(.circle)
            }
            if let up = sample.up {
                LineMark(x: .value("Time", sample.date), y: .value("Mbps", up), series: .value("Flow", "Up"))
                    .foregroundStyle(Color.cyan).symbol(.circle)
            }
        }.chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
    }

    @ViewBuilder private func history(_ r: CommandReport) -> some View {
        let rows = r.samples(days: days)
        Section {
            Picker("Time range", selection: $days) {
                ForEach([1,7,30,90], id: \.self) { day in Text(day == 1 ? "24h" : "\(day)d").tag(day) }
            }.pickerStyle(.segmented)
            if !rows.isEmpty { plot(rows).frame(height: 195) }
            else { Text("No samples in this period.").foregroundStyle(.secondary) }
            Button(busy ? "Testing…" : "Run speed test") { run("do/test") }.disabled(busy)
        } footer: { Text("Pi to Cloudflare every six hours. Each test uses about 13 MB. Tests within five minutes reuse the last result.") }
        Section("Samples") {
            ForEach(rows.reversed()) { sample in
                VStack(alignment: .leading, spacing: 8) {
                    Text(sample.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    metrics(sample)
                }
            }
        }
    }

    private func systemCard(_ r: CommandReport) -> some View {
        row("cpu", "Raspberry Pi", "\(number(r.temperature)) °C • \(r.free) GB free") { page = .system }.commandPanel()
    }

    private func system(_ r: CommandReport) -> some View {
        Section("Pi health") {
            LabeledContent("Temperature", value: "\(number(r.temperature)) °C")
            LabeledContent("Free storage", value: "\(r.free) GB")
            LabeledContent("One-minute load", value: r.load)
            LabeledContent("Uptime", value: "\(r.uptime / 86400)d \(r.uptime / 3600 % 24)h")
        }
    }

    private func airplay(_ r: CommandReport) -> some View {
        Section {
            LabeledContent("Atlas AirPlay", value: r.air ? "Ready" : "Offline")
            if pin.isEmpty {
                Button("Show AirPlay PIN") { run("pin") }.disabled(!r.air || busy)
            } else {
                Text(pin).font(.largeTitle.bold().monospacedDigit()).privacySensitive()
                    .task {
                        do { try await Task.sleep(for: .seconds(20)); pin = "" } catch {}
                    }
                Button("Hide PIN") { pin = "" }
            }
        } footer: { Text("Pause Spotify, then choose Atlas AirPlay on home Wi-Fi. The PIN hides after 20 seconds.") }
    }
}

private extension View {
    func commandPanel() -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.ink, in: RoundedRectangle(cornerRadius: 22))
    }
}
