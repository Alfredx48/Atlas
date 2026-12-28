import SwiftUI

struct AtlasTVRemote: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var status = ""
    @State private var message = "Checking Atlas Core…"
    @State private var volume: Int?
    @State private var muted = false
    @State private var input = ""
    @State private var confirmOff = false
    @State private var busy = false
    @State private var sent = 0
    @State private var queue: [String] = []

    let connect: () -> Void
    private var connected: Bool { status == "connected" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 14) {
                        Image(systemName: "tv").font(.title)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("LG webOS").font(.headline)
                            Text(connected ? "Atlas Core · " + input : message)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            if connected { confirmOff = true } else { submit("wake") }
                        } label: {
                            Image(systemName: "power").font(.title2.bold()).frame(width: 48,height: 48)
                                .background((connected ? Color.red : Color.green).opacity(0.2), in: Circle())
                        }.accessibilityLabel(connected ? "Turn TV off" : "Wake TV")
                        .disabled((!connected && status != "offline") || busy)
                    }.padding().background(Color.ink, in: RoundedRectangle(cornerRadius: 22))
                    if status == "unpaired" || status == "offline" {
                        Button("Pair with LG TV") { submit("pair") }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                        Text("Turn on the TV and accept the connection on its screen. For remote wake, enable Mobile TV On in the TV settings.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if status == "needsCore" {
                        Text("Atlas Core is the home hub that connects to your TV.")
                        Button("Connection settings",action:connect)
                    } else {
                    VStack(spacing: 14) {
                        HStack {
                            key("BACK","arrow.uturn.backward","Back")
                            key("HOME","house.fill","Home")
                            key("MENU","line.3.horizontal","Menu")
                        }
                        VStack(spacing: 4) {
                            key("UP","chevron.up","Up")
                            HStack(spacing: 4) {
                                key("LEFT","chevron.left","Left")
                                Button("OK") { submit("ENTER") }
                                    .font(.title3.bold()).foregroundStyle(.black)
                                    .frame(width: 74,height: 74).background(Color.amber,in: Circle())
                                key("RIGHT","chevron.right","Right")
                            }
                            key("DOWN","chevron.down","Down")
                        }.frame(width: 230,height: 230).background(.thinMaterial,in: Circle())
                        HStack {
                            key("VOLUMEDOWN","minus","Volume down")
                            Text(volume.map { "Vol \($0)" } ?? "Vol").monospacedDigit()
                            key("VOLUMEUP","plus","Volume up")
                            key("MUTE",muted ? "speaker.slash.fill" : "speaker.wave.2","Toggle mute")
                        }
                        HStack {
                            key("REWIND","backward.fill","Rewind")
                            key("PLAY","play.fill","Play")
                            key("PAUSE","pause.fill","Pause")
                            key("FASTFORWARD","forward.fill","Fast forward")
                        }
                        HStack {
                            ForEach(1...3, id: \.self) { n in
                                Button("HDMI \(n)") { submit("HDMI_\(n)") }
                                    .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 46)
                                    .background(.thinMaterial,in: Capsule())
                            }
                        }
                    }.disabled(!connected).opacity(connected ? 1 : 0.4)
                    Text("Controls the LG television. Apple TV navigation depends on HDMI-CEC support.")
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding()
            }
            .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("TV remote").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { submit("status") } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Refresh TV").disabled(busy)
                }
            }
            .confirmationDialog("Turn off the TV?", isPresented: $confirmOff, titleVisibility: .visible) {
                Button("Turn off TV", role: .destructive) { submit("off") }
            }
            .task(id: phase) {
                guard phase == .active else { queue.removeAll(); return }
                while !Task.isCancelled {
                    if !busy { submit("status") }
                    do { try await Task.sleep(for: .seconds(status == "prompt" ? 2 : 6)) } catch { return }
                }
            }
            .onDisappear { queue.removeAll() }
        }.tint(Color.amber).sensoryFeedback(.selection, trigger: sent)
    }

    private func key(_ command: String, _ symbol: String, _ name: String) -> some View {
        Button { submit(command) } label: {
            Image(systemName: symbol).font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(Color.primary.opacity(0.07),in: Capsule())
        }.accessibilityLabel(name)
        .frame(maxWidth: ["UP","DOWN","LEFT","RIGHT"].contains(command) ? 66 : .infinity)
    }

    private func submit(_ command: String) {
        guard let host = DesktopClient.coreHost, let key = DesktopClient.savedKey(for: host) else {
            message = "Pair Atlas Core in Connection settings first."
            status = "needsCore"
            return
        }
        guard queue.count < 5 else { return }
        queue.append(command)
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            while !queue.isEmpty {
                let button = queue.removeFirst()
                do {
                    let reply = try await DesktopClient.send(DesktopRequest(action: "tvRemote", scene: button),
                                                             host: host, key: key, allowFallback: false)
                    status = reply.tvStatus ?? ""
                    if button != "status" && connected { sent += 1 }
                    message = reply.message
                    if let value = reply.tvVolume { volume = value }
                    if let flag = reply.tvMuted { muted = flag }
                    if let app = reply.tvInput {
                        input = app.replacingOccurrences(of: "com.webos.app.", with: "")
                            .replacingOccurrences(of: "hdmi", with: "HDMI ")
                    } else if input.isEmpty { input = "Connected" }
                    if !connected { queue.removeAll() }
                } catch {
                    status = ""
                    message = "Can’t reach Atlas Core. Away from home, connect Tailscale."
                    queue.removeAll()
                }
            }
        }
    }
}
