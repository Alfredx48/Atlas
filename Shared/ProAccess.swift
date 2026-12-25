import Foundation

enum ProAccess {
    static let freeScenes = 3

    static func canSave(count: Int, existing: Bool, isPro: Bool) -> Bool {
        existing || count < freeScenes || isPro
    }

    #if INTERNAL_PRO
    private static let filename = "internal-pro.json"
    #else
    private static let filename = "pro.json"
    #endif
    private static var file: URL? { Diagnostics.directory?.appendingPathComponent(filename) }

    // Display snapshot for widgets. The app checks StoreKit before acting.
    static var isPro: Bool {
        if let file, let data = try? Data(contentsOf: file),
           let value = try? JSONDecoder().decode([String: Bool].self, from: data)["pro"] { return value }
        #if INTERNAL_PRO
        return true
        #else
        return false
        #endif
    }

    // Only the main app writes.
    static func save(_ isPro: Bool) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(["pro": isPro]).write(to: file, options: .atomic)
    }
}
