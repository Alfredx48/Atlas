import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// No audio input or recording output. Keep just one recent color on the capture queue.
private final class TVSampler: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Glowharp.TV")
    private var latest: String?
    private var sampled = 0.0

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw LinkError.auth }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: camera) else {
                    done.resume(throwing: LinkError.response); return
                }
                let output = AVCaptureVideoDataOutput()
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: queue)
                session.sessionPreset = .medium
                guard session.canAddInput(input) else { done.resume(throwing: LinkError.response); return }
                session.addInput(input)
                guard session.canAddOutput(output) else { done.resume(throwing: LinkError.response); return }
                session.addOutput(output)
                session.startRunning()
                done.resume()
            }
        }
    }

    func stop() { queue.async { [self] in session.stopRunning(); latest = nil } }
    func color() async -> String? {
        await withCheckedContinuation { done in
            queue.async { [self] in
                done.resume(returning: ProcessInfo.processInfo.systemUptime - sampled < 2 ? latest : nil)
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - sampled > 0.25, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var r = 0, g = 0, b = 0
        // Native rear camera buffers are landscape. Sample a wide strip in portrait.
        for i in 0..<10 {
            for j in 0..<20 {
                let offset = (h * (10 + j) / 40) * stride + (w * (20 + i) / 50) * 4
                let pixel = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
                b += Int(pixel[0]); g += Int(pixel[1]); r += Int(pixel[2])
            }
        }
        latest = String(format: "%02X%02X%02X", r/200, g/200, b/200)
        sampled = now
    }
}

private final class Viewfinder: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
}
private struct CameraView: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> Viewfinder {
        let view = Viewfinder()
        let layer = view.layer as! AVCaptureVideoPreviewLayer
        layer.videoGravity = .resizeAspect
        layer.session = session
        layer.connection?.videoRotationAngle = 90
        return view
    }
    func updateUIView(_ view: Viewfinder, context: Context) {}
}

struct LightShows: View {
    let host: String
    let lamps: [DesktopState.Lamp]?
    @State private var discovered: [DesktopState.Lamp] = []
    private var targets: [DesktopState.Lamp] { lamps ?? discovered }
    let palette: AssistantProposal?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var showSpeaker = false
    @State private var style = "Aurora"
    @State private var seconds = 2
    @State private var detectedCore: Bool?
    private var isCore: Bool { detectedCore ?? (host == DesktopClient.coreHost) }
    private var controller: String { isCore ? "Atlas Core" : "Atlas Desktop" }
    @State private var status = ""
    @State private var busy = false
    @State private var backgroundMic = false
    @State private var choosingAudio = false
    @State private var track: URL?
    @State private var microphone: MicrophoneMeter?
    private var sampling: Bool { camera != nil || microphone != nil }
    @State private var camera: TVSampler?
    @State private var stream: Task<Void, Never>?
    private var custom: [String: DesktopRequest.Change] {
        palette?.changes.filter { $0.value.power && $0.value.tone != nil } ?? [:]
    }

    @State private var sessionID: String?
    @State private var settings = SyncSettings()
    @State private var monitors: [DesktopState.Monitor] = []
    @State private var monitorID = "all"
    @State private var adjustable = false
    @State private var bands = [0,0,0]
    @State private var revision = 0
    @State private var update: Task<Void,Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var running: Bool { sessionID != nil }
    private var fade: Bool { ["Sunrise","Dusk"].contains(style) }
    private var audio: Bool { ["File","Microphone"].contains(style) }
    private var presets: [String] {
        ["Aurora","Sunset","Prism"] + (isCore ? ["Sunrise","Dusk","Candlelight","Fireplace"] : [])
            + (custom.isEmpty ? [] : ["Custom"])
    }
    private var sources: [String] { (isCore ? ["Windows Audio","Windows Screen"] : ["PC audio"]) + ["File","Microphone","TV"] }
    private func title(_ name: String) -> String {
        ["Custom":"Assistant colors","File":"Audio file","Microphone":"iPhone mic","TV":"TV camera"][name] ?? name
    }
    private var hint: String {
        switch style {
        case "Aurora": return "Blue, green and violet drift between lights."
        case "Sunset": return "Orange, rose and purple rotate across the room."
        case "Prism": return "Cycle through the rainbow."
        case "Sunrise": return "Brighten from warm amber to neutral white."
        case "Dusk": return "Fade to a warm 1% glow."
        case "Candlelight": return "A soft, golden flicker."
        case "Fireplace": return "Red and orange flames with deeper flickers."
        case "Windows Audio": return "Play audio on your PC. Windows sends volume and frequency levels to Atlas Core. No microphone needed."
        case "Windows Screen": return "Choose one display or average all connected displays. Only the average color goes to Atlas Core. Protected video may appear black."
        case "PC audio": return "Play sound on the PC speakers. For Remote Desktop, choose Play on Remote PC."
        case "File": return "Play a track from Files without using the mic."
        case "Microphone": return "Only sound levels are sent. No audio is saved."
        case "TV": return "Aim the rear camera at the TV. Keep Sync open. Only the average color is sent."
        default: return "Rotate your assistant’s colors across the lights."
        }
    }
    private var recommendations: [(String,String,Int)] {
        var rows = [("Gaming","Prism",1),("Movies","Aurora",5),("Relax","Sunset",5)]
        if isCore { rows += [("Bedtime","Dusk",10),("Wake up","Sunrise",10),("Romantic","Candlelight",1),("Cozy","Fireplace",1)] }
        return rows
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    player
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Light shows").font(.headline)
                        choices(presets)
                        Text("Music & TV").font(.headline).padding(.top, 4)
                        choices(sources)
                        if isCore || DesktopClient.coreHost != nil {
                            Portal(icon: "hifispeaker.2.fill", title: "Atlas Speaker", detail: "Sync lights to music on the Pi") {
                                showSpeaker = true
                            }.disabled(sampling || running)
                            if sampling || running {
                                Text("Stop this show before starting speaker sync.").font(.footnote)
                            }
                        }
                        Text("Quick picks").font(.headline).padding(.top, 4)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(recommendations.indices, id: \.self) { i in
                                    let item = recommendations[i]
                                    Button { choose(item.1, speed: item.2) } label: {
                                        VStack(alignment: .leading) {
                                            Text(item.0).font(.subheadline.bold())
                                            Text(item.1 + " · " + String(item.2) + (["Dusk","Sunrise"].contains(item.1) ? " min" : " s"))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }.padding(12).background(Color.ink, in: RoundedRectangle(cornerRadius: 16))
                                    }
                                }
                            }
                        }
                    }.disabled(busy)
                    controls.disabled(busy)
                }.padding()
            }
            .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle(lamps == nil ? "Sync" : "Light shows")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: "\(phase)-\(sessionID ?? "idle")") {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    if !sampling && !busy && update == nil { await reload() }
                    if !running && !busy { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
            .refreshable { if !sampling && !busy { await reload() } }
            .onDisappear { if sampling { stop() } }
            .sheet(isPresented: $showSpeaker) { AtlasSpeaker(lightingFirst: true) }
            .fileImporter(isPresented: $choosingAudio, allowedContentTypes: [.audio]) { result in
                if case let .success(url) = result { track = url; choose("File") }
            }
            .onChange(of: phase) {
                if phase == .background, camera != nil || (microphone != nil && style != "File" && !backgroundMic) { stop() }
            }
        }
    }

    private var player: some View {
        VStack(spacing: 12) {
            HStack {
                Text(title(style)).font(.title2.bold())
                Spacer()
                Text(running ? "Playing" : "Ready").font(.caption.bold()).foregroundStyle(Color.amber)
            }
            if let camera { CameraView(session: camera.session).frame(height: 150) }
            else if audio {
                HStack(alignment: .bottom, spacing: 14) {
                    ForEach(0..<3, id: \.self) { i in
                        VStack {
                            Capsule().fill([Color.pink,.orange,.cyan][i])
                                .frame(height: max(4, CGFloat(bands[i])))
                                .frame(maxHeight: 90, alignment: .bottom)
                            Text(["Bass","Mids","Highs"][i]).font(.caption)
                        }
                    }
                }.frame(height: 112).animation(reduceMotion ? nil : .linear(duration: 0.1), value: bands)
            } else {
                SyncPalette(name: style, seconds: seconds, settings: settings,
                            lamps: discovered, live: running, reduceMotion: reduceMotion)
            }
            Text(hint).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            if style == "Windows Screen" {
                monitorPicker
            }
            if style == "File" {
                Button(track?.lastPathComponent ?? "Choose audio from Files") { choosingAudio = true }.disabled(busy)
            }
            if style == "Microphone" {
                Toggle("Keep mic on in other apps", isOn: $backgroundMic)
            }
            Button {
                if running { stop() } else if style == "File" && track == nil { choosingAudio = true } else { start() }
            } label: {
                Label(busy ? "Connecting…" : running ? "Stop" : "Start", systemImage: running ? "stop.fill" : "play.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 7)
            }.buttonStyle(.borderedProminent).tint(running ? Color.red : Color.amber)
                .foregroundStyle(running ? Color.white : Color.black).disabled(busy || (!running && targets.isEmpty))
            Text(controller + " · " + targets.map(\.name).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(Color.amber) }
        }.padding().background(Color.ink, in: RoundedRectangle(cornerRadius: 26))
    }

    private var monitorPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Monitor", selection: Binding(
                get: { monitorID },
                set: { value in
                    guard !busy, value != monitorID else { return }
                    monitorID = value
                    status = ""
                    if running { start() }
                }
            )) {
                Text("All monitors").tag("all")
                ForEach(monitors) { display in
                    Text(display.label).tag(display.id)
                }
                if monitorID != "all" && !monitors.contains(where: { $0.id == monitorID }) {
                    Text("Unavailable monitor").tag(monitorID)
                }
            }.pickerStyle(.menu).disabled(busy)
            if monitors.isEmpty {
                Text("No displays reported. Check Atlas Sync on Windows and pull down to refresh.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if monitors.first?.id.hasPrefix("remote-") == true {
                Text("Remote Desktop displays only. Sign in locally and refresh to see physical monitors.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func choices(_ names: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104))], spacing: 9) {
            ForEach(names, id: \.self) { name in
                Button { choose(name) } label: {
                    VStack(spacing: 9) {
                        if let symbol = ["Windows Audio":"speaker.wave.3.fill","Windows Screen":"display","File":"music.note","TV":"video","PC audio":"desktopcomputer","Microphone":"mic"][name] {
                            Image(systemName: symbol).frame(height: 18)
                        } else {
                            Capsule().fill(LinearGradient(colors: SyncPalette.colors(name), startPoint: .leading, endPoint: .trailing))
                                .frame(width: 56, height: 12).frame(height: 18)
                        }
                        Text(title(name)).font(.subheadline.weight(.medium))
                    }.frame(maxWidth: .infinity, minHeight: 76)
                    .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(style == name ? Color.amber : .clear, lineWidth: 2))
                }.buttonStyle(.plain).accessibilityAddTraits(style == name ? .isSelected : [])
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Show settings").font(.headline)
            if !sources.contains(style) {
                Stepper(fade ? "Fade over \(seconds) min" : "Step every \(seconds) s", value: Binding(
                    get: { seconds }, set: { seconds = $0; adjust() }), in: 1...10)
            }
            if adjustable {
                slider("Brightness", \.brightness)
                if !fade {
                    slider("Intensity", \.intensity)
                    Text("Lower intensity softens colors and brightness changes.").font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Smooth transitions", isOn: binding(\.smooth))
                if !fade { Toggle("Run until stopped", isOn: binding(\.continuous)) }
                Toggle("Restore previous lighting", isOn: binding(\.restore))
                Text(settings.restore ? "Stop returns each lamp to its original settings. Manual light commands take priority." : "Stop leaves the last colors in place.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !fade && !sources.contains(style) {
                Text(settings.continuous && adjustable ? "Continues on \(controller) until stopped." : "Runs on \(controller) for up to an hour, even with the app closed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.padding().background(Color.ink, in: RoundedRectangle(cornerRadius: 20))
    }
    private func binding(_ key: WritableKeyPath<SyncSettings,Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath:key] }, set: { settings[keyPath:key] = $0; adjust() })
    }
    private func slider(_ label: String, _ key: WritableKeyPath<SyncSettings,Int>) -> some View {
        VStack {
            HStack { Text(label); Spacer(); Text("\(settings[keyPath:key])%").monospacedDigit() }
            Slider(value: Binding(get: { Double(settings[keyPath:key]) },
                                  set: { settings[keyPath:key] = Int($0); adjust() }), in: 1...100, step: 1)
        }
    }

    private func send(_ request: DesktopRequest) async throws -> DesktopState {
        guard let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
        return try await DesktopClient.send(request, host: host, key: key, allowFallback: false)
    }
    private func accept(_ state: DesktopState) {
        discovered = state.lamps
        detectedCore = state.isCore
        monitors = state.monitors ?? []
        if state.showName == "Windows Screen" { monitorID = state.monitorID ?? "all" }
        adjustable = (state.syncVersion ?? 0) >= 1
        sessionID = state.showID
        if let name = state.showName {
            if !(name == "Microphone" && style == "File" && sampling) { style = name }
            if let options = state.syncSettings { settings = options }
            if let step = state.stepSeconds { seconds = step }
        } else if !presets.contains(style) && !sources.contains(style) { style = "Aurora" }
    }
    private func reload() async {
        let version = revision
        do {
            let state = try await send(DesktopRequest(action: "list"))
            guard !Task.isCancelled, version == revision, !busy, !sampling else { return }
            accept(state)
            if targets.isEmpty { status = "Add lamps on \(controller) first." }
            else if status.hasPrefix("Check \(controller)") { status = "" }
        } catch {
            if !Task.isCancelled && version == revision { status = "Check \(controller) and pull down to retry." }
        }
    }
    private func choose(_ name: String, speed: Int? = nil) {
        guard !busy else { return }
        if running && name == "File" && track == nil { choosingAudio = true; return }
        revision += 1
        style = name
        if let speed { seconds = speed }
        status = ""
        if running { start() }
    }
    private func adjust() {
        revision += 1
        guard let id = sessionID else { return }
        update?.cancel()
        update = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                guard id == sessionID else { return }
                if !adjustable { update = nil; start(); return }
                let reply = try await send(DesktopRequest(action: "adjustShow", target: id, level: seconds, syncSettings: settings))
                try Task.checkCancellation()
                if reply.message != "Updated" { accept(reply); status = reply.message }
            } catch {
                if Task.isCancelled { return }
                status = "Couldn’t change show settings. Pull down to refresh."
            }
            update = nil
        }
    }
    private func releaseSource() {
        stream?.cancel()
        stream = nil
        camera?.stop()
        microphone?.stop()
        if sampling { UIApplication.shared.isIdleTimerDisabled = false }
        camera = nil
        microphone = nil
        bands = [0,0,0]
    }
    private func stop() {
        revision += 1
        update?.cancel()
        update = nil
        releaseSource()
        busy = false
        guard let id = sessionID else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let reply = try await send(DesktopRequest(action: "stopShow", target: id))
                accept(reply)
                status = reply.message
            } catch { status = "Couldn’t confirm Stop. Check \(controller)." }
        }
    }

    private func start() {
        guard !busy else { return }
        let ids = targets.map(\.id).filter { style != "Custom" || custom[$0] != nil }
        guard !ids.isEmpty else { status = "No matching lights for these colors."; return }
        let mode = style == "File" ? "Microphone" : style
        let file = style == "File" ? track : nil
        guard style != "File" || file != nil else { choosingAudio = true; return }
        let request = DesktopRequest(action: "show", target: adjustable ? sessionID : nil, level: seconds, scene: mode,
                                     changes: style == "Custom" ? custom : nil,
                                     assistant: AssistantQuery(mode: "Show", prompt: "", targets: ids),
                                     syncSettings: adjustable ? settings : nil,
                                     monitorID: mode == "Windows Screen" ? monitorID : nil)
        update?.cancel()
        update = nil
        releaseSource()
        revision += 1
        let version = revision
        busy = true
        status = ""
        let meter = audio ? MicrophoneMeter() : nil
        let sampler = mode == "TV" ? TVSampler() : nil
        microphone = meter
        camera = sampler
        stream = Task { @MainActor in
            var started: String?
            defer {
                if version == revision || (!Task.isCancelled && started != nil) {
                    busy = false
                    if meter != nil || sampler != nil {
                        releaseSource()
                        if let id = started, sessionID == id {
                            sessionID = nil
                            Task { _ = try? await send(DesktopRequest(action: "stopShow", target: id)) }
                        }
                    }
                }
            }
            do {
                try await meter?.start(file: file)
                try await sampler?.start()
                try Task.checkCancellation()
                if sampling { UIApplication.shared.isIdleTimerDisabled = true }
                let reply = try await send(request)
                if Task.isCancelled {
                    if let id = reply.showID, reply.showName == mode, id != request.target {
                        Task { _ = try? await send(DesktopRequest(action: "stopShow", target: id)) }
                    }
                    return
                }
                let previous = sessionID
                accept(reply)
                guard reply.showName == mode, let id = reply.showID, id != previous else {
                    status = reply.message
                    return
                }
                busy = false
                guard meter != nil || sampler != nil else { return }
                started = id
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(meter == nil ? 850 : 80))
                    let packet: DesktopRequest
                    if let meter {
                        if meter.ended { status = "Playback ended."; return }
                        guard let levels = meter.level() else { status = "Audio interrupted."; return }
                        bands = Array(levels.dropFirst())
                        packet = DesktopRequest(action: "audioLevel", target: id, level: levels[0],
                                                scene: file == nil ? nil : "Playback", bands: bands)
                    } else {
                        guard let color = await sampler?.color() else { status = "Camera unavailable."; return }
                        packet = DesktopRequest(action: "tvColor", target: id, scene: color)
                    }
                    try Task.checkCancellation()
                    let result = try await send(packet)
                    try Task.checkCancellation()
                    if result.showID != id { accept(result); return }
                }
            } catch {
                guard !Task.isCancelled else { return }
                status = meter != nil && file == nil ? "Check microphone permission and the connection." :
                    sampler != nil ? "Check camera permission and the connection." : "Couldn’t sync. Check \(controller)."
                if let state = try? await send(DesktopRequest(action: "list")), !Task.isCancelled { accept(state) }
            }
        }
    }
}

private struct SyncPalette: View {
    let name: String
    let seconds: Int
    let settings: SyncSettings
    let lamps: [DesktopState.Lamp]
    let live: Bool
    let reduceMotion: Bool
    static func colors(_ name: String) -> [Color] {
        switch name {
        case "Aurora": return [.blue,.mint,.green,.cyan,.purple]
        case "Sunset": return [.orange,.red,.pink,.purple,.indigo]
        case "Sunrise": return [.orange,.yellow,.white]
        case "Dusk": return [.white,.yellow,.orange]
        case "Candlelight": return [.orange,.yellow,.orange]
        case "Fireplace": return [.red,.orange,.red]
        default: return [.pink,.orange,.yellow,.green,.cyan,.purple]
        }
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion || live ? 60 : Double(seconds))) { context in
            let colors = Self.colors(name)
            let step = reduceMotion ? 0 : Int(context.date.timeIntervalSince1970) / seconds
            let swatches = live && !lamps.isEmpty ? lamps.map { lamp in
                (lamp.look?.color ?? .amber).opacity(lamp.on == false ? 0.08 : Double(lamp.level ?? 100) / 100)
            } : (0..<3).map { colors[($0 + step) % colors.count] }
            HStack(spacing: 0) {
                ForEach(swatches.indices, id: \.self) { i in
                    Rectangle().fill(swatches[i])
                }
            }
            .frame(height: 108).blur(radius: 22).clipShape(RoundedRectangle(cornerRadius: 18))
            .saturation(live ? 1 : Double(settings.intensity)/100)
            .opacity(live ? 1 : Double(settings.brightness)/100)
            .animation(reduceMotion || !settings.smooth ? nil : .easeInOut(duration: 0.7), value: swatches)
        }
        .accessibilityLabel(live ? "Last reported lamp colors" : "Color preview")
    }
}
