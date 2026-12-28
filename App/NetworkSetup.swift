import SwiftUI

struct NetworkSetup: View {
    @ObservedObject var hue: HueController
    @Environment(\.dismiss) private var dismiss
    @State private var kind = NetworkLight.Kind.wiz
    @State private var host = ""
    @State private var entity = ""
    @State private var token = ""
    @State private var name = ""
    @State private var problem = ""
    @State private var job: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                Picker("Connection", selection: $kind) {
                    ForEach(NetworkLight.Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                TextField("Lamp name", text: $name)
                if kind == .home {
                    TextField("https://your-server.example", text: $host).keyboardType(.URL)
                    TextField("light.living_room", text: $entity)
                    SecureField("Long-lived access token", text: $token)
                } else {
                    TextField("Local IPv4 address", text: $host).keyboardType(.decimalPad)
                }
            } footer: {
                if kind == .home {
                    Text("Use a trusted HTTPS server and a light already in Home Assistant, including Hue Bridge or Matter lights. Use a dedicated non-admin account. The token grants that account’s access and is saved in Keychain. Remove the light to delete the local token.")
                } else {
                    Text("Use the address in your router’s device list. Stay on the same trusted network and reserve this IP for the bulb. Enable LAN Control for compatible Govee devices or local communication for WiZ.")
                }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            Section {
                Button(job == nil ? "Check and add light" : "Checking…") {
                    let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
                    let link = NetworkLight(kind: kind, host: address.hasSuffix("/") ? String(address.dropLast()) : address,
                                            entity: kind == .home ? entity : "")
                    problem = ""
                    job = Task { @MainActor in
                        defer { job = nil }
                        do {
                            try await hue.addNetwork(link, name: name, token: token)
                            token = ""
                            dismiss()
                        } catch { problem = (error as? LinkError)?.rawValue ?? "Could not add light. Check the address and network access." }
                    }
                }.disabled(hue.busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           host.isEmpty || (kind == .home && (token.isEmpty || entity.isEmpty)))
                if !problem.isEmpty { Text(problem).foregroundStyle(Color.amber) }
            } footer: {
                Text("Experimental • Checks status without changing power. Add each physical bulb only once. Some models may not support all settings.")
            }
        }
        .disabled(job != nil)
        .onDisappear { job?.cancel() }
        .onChange(of: kind) { _, _ in host = ""; token = ""; entity = ""; problem = "" }
        .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Network light")
    }
}
