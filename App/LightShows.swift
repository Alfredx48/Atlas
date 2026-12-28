import SwiftUI
import AVFoundation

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
    let lamps: [DesktopState.Lamp]
    let palette: AssistantProposal?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var style = "Aurora"
    @State private var seconds = 2
    @State private var status = ""
    @State private var busy = false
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
                        Text("TV sync · Camera").tag("TV")
                    }
                    if style == "TV" {
                        Text("Point the rear camera at the TV. Center the picture and keep Glowharp open. Only the average color goes to your PC.")
                        if let camera { CameraView(session: camera.session).frame(height: 240) }
                    } else {
                        Stepper("Step every \(seconds) s", value: $seconds, in: 1...10)
                        Text("Your PC runs the show for up to one hour, even if you close the app.")
                    }
                    Text(lamps.filter { style != "Custom" || custom[$0.id] != nil }.map(\.name).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }.disabled(busy || camera != nil)
                Section {
                    Button("Start on PC") { start() }.disabled(busy || camera != nil || lamps.isEmpty)
                    Button("Stop show", role: .destructive) {
                        stopCamera()
                        Task { await command(DesktopRequest(action: "stopShow")) }
                    }.disabled(busy && camera == nil)
                    Text(status).foregroundStyle(Color.amber)
                } footer: { Text("Stopping leaves the last colors in place. A new PC lighting command also ends the show.") }
            }
            .navigationTitle("Light shows")
            .toolbar { Button("Done") { dismiss() } }
            .task { if let state = try? await send(DesktopRequest(action: "list")), let active = state.showName { status = "Playing · " + active } }
            .onDisappear { stopCamera() }
            .onChange(of: phase) { if phase == .background, camera != nil { stopCamera(); status = "TV sync stopped." } }
        }
    }

    private func send(_ request: DesktopRequest) async throws -> DesktopState {
        guard let key = DesktopClient.savedKey() else { throw LinkError.auth }
        return try await DesktopClient.send(request, host: host, key: key)
    }
    private func command(_ request: DesktopRequest) async {
        busy = true
        defer { busy = false }
        do { status = try await send(request).message }
        catch { status = "Check Glowharp on the PC before retrying." }
    }
    private func stopCamera() {
        stream?.cancel()
        camera?.stop()
        if camera != nil { UIApplication.shared.isIdleTimerDisabled = false }
        camera = nil
    }
    private func start() {
        let ids = lamps.map(\.id).filter { style != "Custom" || custom[$0] != nil }
        let request = DesktopRequest(action: "show", level: seconds, scene: style,
                                     changes: style == "Custom" ? custom : nil,
                                     assistant: AssistantQuery(mode: "Show", prompt: "", targets: ids))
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
            } catch LinkError.auth { status = "Allow camera access in Settings and check your PC pairing." }
            catch { if !Task.isCancelled { status = "TV sync interrupted. Check your camera and PC." } }
        }
    }
}
