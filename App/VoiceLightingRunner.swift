import Foundation

@MainActor
enum VoiceLightingRunner {
    struct Result {
        let message: String
        var targets: Set<String>? = nil
    }

    static func run(_ request: VoiceLighting, previous: Set<String>?) async -> Result {
        let pc = HueController.pc
        guard let host = DesktopClient.coreHost, host == pc.desktopHost else {
            return Result(message: "Select Atlas Core in Devices before using voice lighting.")
        }
        let defaults = UserDefaults.standard
        func send(_ command: DesktopRequest, to destination: String) async throws -> DesktopState {
            try Task.checkCancellation()
            guard let key = DesktopClient.savedKey(for: destination) else { throw LinkError.auth }
            let state = try await DesktopClient.send(command, host: destination, key: key, allowFallback: false)
            try Task.checkCancellation()
            guard destination != host || state.isCore else { throw LinkError.response }
            return state
        }

        do {
            let before = try await send(DesktopRequest(action: "refresh"), to: host)
            guard before.showName == nil else { return Result(message: "Stop the light show first.") }
            let ids = before.lamps.map(\.id)
            guard (1...16).contains(ids.count), Set(ids).count == ids.count else {
                return Result(message: "Check your lights in Devices.")
            }
            let changes: [String: DesktopRequest.Change]
            let title: String
            var restore: Data?
            var surpriseTitle: String?
            switch request.action {
            case .review: return Result(message: "Review this request in Lighting AI.")
            case .undo:
                guard let data = defaults.data(forKey: AssistantUndo.storageKey),
                      let point = try? JSONDecoder().decode(AssistantUndo.self, from: data),
                      point.host == host, !point.changes.isEmpty, point.changes.keys.allSatisfy(ids.contains) else {
                    return Result(message: "No assistant change to undo on Atlas Core.")
                }
                changes = point.changes
                title = "Previous lighting restored."
            default:
                let proposal: AssistantProposal
                var snapshot = before
                switch request.action {
                case .adjust(let adjustment):
                    var edits: [String: DesktopRequest.Change] = [:]
                    for lamp in before.lamps where previous?.contains(lamp.id) ?? true {
                        guard !lamp.failed, let on = lamp.on else { throw LinkError.response }
                        guard on else { continue }
                        guard let level = lamp.level else { throw LinkError.response }
                        if let next = adjustment.level(level) {
                            if next != level { edits[lamp.id] = .init(power: true, level: next) }
                        } else {
                            guard let look = lamp.look else { throw LinkError.response }
                            let tone = adjustment.adjusted(look).tone
                            if tone != lamp.tone { edits[lamp.id] = .init(power: true, tone: tone) }
                        }
                    }
                    guard !edits.isEmpty else { return Result(message: "No lights could be adjusted.", targets: previous) }
                    proposal = AssistantProposal(title: adjustment.rawValue.capitalized, changes: edits)
                case .surprise:
                    proposal = try AssistantProposal.surprise(targets: ids, excluding: defaults.string(forKey: "assistantLastSurprise") ?? "")
                    surpriseTitle = proposal.title
                case .run:
                    guard let desktop = DesktopClient.desktopHost else { return Result(message: "Pair Atlas Desktop for Lighting AI.") }
                    let query = AssistantQuery(mode: request.mode, prompt: request.prompt, targets: ids)
                    let response = try await send(DesktopRequest(action: "preview", assistant: query), to: desktop)
                    guard let generated = response.proposal else { return Result(message: response.message) }
                    proposal = generated
                    snapshot = try await send(DesktopRequest(action: "refresh"), to: host)
                default: throw LinkError.response
                }
                guard snapshot.showName == nil, snapshot.message.hasSuffix(" confirmed") else {
                    return Result(message: "I couldn’t verify the lights. Nothing changed.")
                }
                _ = try proposal.review(targets: ids, bulbs: pc.bulbs, links: .saved, desktop: snapshot.lamps)
                restore = try JSONEncoder().encode(AssistantUndo(host: host, proposal: proposal, readings: snapshot.lamps))
                changes = proposal.changes
                if case .adjust(let adjustment) = request.action {
                    title = "Done. I made the lighting " + adjustment.rawValue + "."
                } else {
                    title = "Done. I applied " + proposal.title + "."
                }
            }
            try Task.checkCancellation()
            guard pc.desktopHost == host, DesktopClient.coreHost == host, !pc.busy, !pc.draining else {
                return Result(message: "Lights busy or controller changed. Try again.")
            }
            // Retain undo even if the network drops after a partial write.
            if let restore { defaults.set(restore, forKey: AssistantUndo.storageKey) }
            guard await pc.performPC(DesktopRequest(action: "apply", changes: changes),
                                     count: changes.count, allowFallback: false) else {
                return Result(message: "I couldn’t confirm every light. Check Devices.")
            }
            if request.action == .undo { defaults.removeObject(forKey: AssistantUndo.storageKey) }
            if let surpriseTitle { defaults.set(surpriseTitle, forKey: "assistantLastSurprise") }
            return Result(message: title, targets: Set(changes.keys))
        } catch {
            return Result(message: "I couldn’t prepare that change. Check Atlas Core and your desktop.")
        }
    }
}
