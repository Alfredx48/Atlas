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
    @State private var loudness = 0
    private var sampling: Bool { camera != nil || microphone != nil }
    @State private var camera: TVSampler?
    @State private var stream: Task<Void, Never>?
    private var custom: [String: DesktopRequest.Change] {
        palette?.changes.filter { $0.value.power && $0.value.tone != nil } ?? [:]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Show", selection: $style) {
                        ForEach(["Aurora","Sunset","Prism"], id: \.self) { Text($0) }
                        if !custom.isEmpty { Text("Assistant colors").tag("Custom") }
                        if isCore {
                            ForEach(["Sunrise", "Dusk", "Candlelight", "Fireplace"], id: \.self) { Text($0) }
                        } else {
                            Text("Music · PC audio").tag("PC audio")
                        }
                        Text("Music · Audio file").tag("File")
                        Text("Music · iPhone mic").tag("Microphone")
                        Text("TV sync · Camera").tag("TV")
                    }
                    if style == "PC audio" {
                        Text("For Spotify, choose your PC in the Spotify device picker. Atlas follows bass, mids and treble on the Windows output without a microphone.")
                    } else if style == "Microphone" {
                        Toggle("Keep mic on in other apps", isOn: $backgroundMic)
                        Text(backgroundMic ? "The mic stays active when you switch to Spotify or lock your phone. Return here to stop. Only sound levels go to \(controller)." : "Measures sound in the room. Leaving this screen stops the mic. No audio is saved.")
                        if microphone != nil {
                            ProgressView("Microphone level", value: Double(loudness), total: 90)
                        }
                    } else if style == "File" {
                        Button(track?.lastPathComponent ?? "Choose audio from Files") { choosingAudio = true }
                        Text("Play a local audio file here without the mic. Spotify downloads stay inside Spotify.")
                    } else if style == "TV" {
                        Text("Point the rear camera at the TV. Center the picture and keep Atlas open. Only the average color goes to \(controller).")
                        if let camera { CameraView(session: camera.session).frame(height: 240) }
                    } else if style == "Sunrise" || style == "Dusk" {
                        Stepper("Fade over \(seconds) min", value: $seconds, in: 1...10)
                    } else {
                        Stepper("Step every \(seconds) s", value: $seconds, in: 1...10)
                        Text("\(controller) runs the show for up to one hour, even if you close the app.")
                    }
                    Text(targets.filter { style != "Custom" || custom[$0.id] != nil }.map(\.name).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }.disabled(busy || sampling)
                Section {
                    Button(style == "Microphone" ? "Start microphone sync" : style == "File" ? "Play and sync" : "Start on \(controller)") { start() }.disabled(busy || sampling || targets.isEmpty || (style == "File" && track == nil))
                    Button("Stop show", role: .destructive) {
                        stopSampling()
                        Task { await command(DesktopRequest(action: "stopShow")) }
                    }.disabled(busy && !sampling)
                    Text(status).foregroundStyle(Color.amber)
                } footer: { Text("Stopping leaves the last colors in place. A new lighting command also ends the show.") }
            }
            .navigationTitle(lamps == nil ? "Sync" : "Light shows")
            .toolbar {
                if lamps != nil { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .task { await reload() }
            .refreshable { if !sampling && !busy { await reload() } }
            .onDisappear { stopSampling() }
            .fileImporter(isPresented: $choosingAudio, allowedContentTypes: [.audio]) { result in
                do { track = try result.get() } catch { status = "Couldn’t open this audio file." }
            }
            .onChange(of: phase) {
                if phase == .background, camera != nil || (microphone != nil && style != "File" && !backgroundMic) {
                    stopSampling()
                    status = "Sync stopped."
                }
            }
        }
    }

    private func reload() async {
        do {
            let state = try await send(DesktopRequest(action: "list"))
            guard !Task.isCancelled, !busy, !sampling else { return }
            detectedCore = state.isCore
            if state.isCore && style == "PC audio" { style = "Microphone" }
            discovered = state.lamps
            status = state.showName.map { "Playing · " + $0 } ?? (targets.isEmpty ? "Add lamps on \(controller) first." : "")
        } catch {
            if !Task.isCancelled { status = "Check \(controller) and pull down to retry." }
        }
    }

    private func send(_ request: DesktopRequest) async throws -> DesktopState {
        guard let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
        return try await DesktopClient.send(request, host: host, key: key, allowFallback: false)
    }
    private func command(_ request: DesktopRequest) async {
        busy = true
        defer { busy = false }
        do { status = try await send(request).message }
        catch { status = "Check \(controller) before retrying." }
    }
    private func stopSampling() {
        stream?.cancel()
        camera?.stop()
        microphone?.stop()
        if sampling { UIApplication.shared.isIdleTimerDisabled = false }
        camera = nil
        microphone = nil
        loudness = 0
    }
    private func startMicrophone(_ request: DesktopRequest) {
        let meter = MicrophoneMeter()
        microphone = meter
        let file = style == "File" ? track : nil
        status = file == nil ? "Starting microphone…" : "Opening audio…"
        stream = Task { @MainActor in
            var id: String?
            defer {
                meter.stop()
                if microphone === meter {
                    microphone = nil
                    UIApplication.shared.isIdleTimerDisabled = false
                }
                if let id { Task { _ = try? await send(DesktopRequest(action: "stopShow", target: id)) } }
            }
            do {
                guard let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
                try await meter.start(file: file)
                try Task.checkCancellation()
                guard phase != .background || backgroundMic || file != nil else { return }
                UIApplication.shared.isIdleTimerDisabled = true
                let reply = try await send(request)
                if reply.showName == "Microphone" { id = reply.showID }
                try Task.checkCancellation()
                status = file != nil && id != nil ? "Playing · Audio file" : reply.message
                guard let session = id else { return }
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(80))
                    if meter.ended { status = "Playback ended."; return }
                    guard let levels = meter.level() else { status = "Audio interrupted. Restart sync."; return }
                    loudness = levels[0]
                    let update = DesktopRequest(action: "audioLevel", target: session, level: levels[0], scene: file == nil ? nil : "Playback", bands: Array(levels.dropFirst()))
                    let result = try await DesktopClient.send(update, host: host, key: key, allowFallback: false)
                    try Task.checkCancellation()
                    if result.showID != session { status = "Music sync ended."; return }
                }
            } catch LinkError.auth { status = file == nil ? "Allow microphone access in Settings and check your \(controller) pairing." : "Check your \(controller) pairing." }
            catch { if !Task.isCancelled { status = "Check the audio source and \(controller), then restart sync." } }
        }
    }

    private func start() {
        let ids = targets.map(\.id).filter { style != "Custom" || custom[$0] != nil }
        let request = DesktopRequest(action: "show", level: seconds, scene: style == "File" ? "Microphone" : style,
                                     changes: style == "Custom" ? custom : nil,
                                     assistant: AssistantQuery(mode: "Show", prompt: "", targets: ids))
        if style == "Microphone" || style == "File" { startMicrophone(request); return }
        guard style == "TV" else { Task { await command(request) }; return }
        let sampler = TVSampler()
        camera = sampler
        status = "Starting camera…"
        stream = Task { @MainActor in
            var sessionID: String?
            defer {
                sampler.stop()
                if camera === sampler { camera = nil; UIApplication.shared.isIdleTimerDisabled = false }
                if let sessionID {
                    Task { _ = try? await send(DesktopRequest(action: "stopShow", target: sessionID)) }
                }
            }
            do {
                try await sampler.start()
                try Task.checkCancellation()
                UIApplication.shared.isIdleTimerDisabled = true
                try Task.checkCancellation()
                let reply = try await send(request)
                status = reply.message
                guard let id = reply.showID, reply.showName == "TV" else { return }
                sessionID = id
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(850))
                    guard let color = await sampler.color() else { status = "Camera unavailable. Restart TV sync."; return }
                    let result = try await send(DesktopRequest(action: "tvColor", target: id, scene: color))
                    if result.showID != id { status = "TV sync ended."; return }
                }
            } catch LinkError.auth { status = "Allow camera access in Settings and check your \(controller) pairing." }
            catch { if !Task.isCancelled { status = "TV sync interrupted. Check your camera and \(controller)." } }
        }
    }
}
