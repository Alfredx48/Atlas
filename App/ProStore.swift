import StoreKit
import SwiftUI
import WidgetKit

@MainActor
final class ProStore: ObservableObject {
    static let shared = ProStore()
    static let productID = "com.alfredx48.lightswitch.pro"

    @Published private(set) var isPro = false
    @Published private(set) var product: Product?
    @Published private(set) var loading = false
    @Published private(set) var busy = false
    @Published var notice: String?

    #if INTERNAL_PRO
    // Off previews Pro. On uses real entitlements, like production.
    private static var testFile: URL? { Diagnostics.directory?.appendingPathComponent("test-storekit") }
    @Published var testStoreKit: Bool = (ProStore.testFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) {
        didSet {
            if let url = Self.testFile {
                if testStoreKit { try? Data().write(to: url, options: .atomic) }
                else { try? FileManager.default.removeItem(at: url) }
            }
            notice = nil
            publish()
        }
    }
    #endif

    private var owned = false
    // currentEntitlements can lag behind a purchase that was just verified.
    private var purchased = false
    private var pending: Task<Void, Never>?
    private var updates: Task<Void, Never>?

    private init() {
        #if INTERNAL_PRO
        isPro = !testStoreKit
        #endif
        updates = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                await self?.accept(result)
            }
        }
        Task { await refresh() }
    }

    // Serialized so an older check can never overwrite a newer one.
    func refresh() async {
        let previous = pending
        let task = Task {
            await previous?.value
            var found = false
            for await result in StoreKit.Transaction.currentEntitlements {
                if case .verified(let transaction) = result, transaction.productID == Self.productID,
                   transaction.revocationDate == nil { found = true }
            }
            if !found, case .verified(let latest)? = await StoreKit.Transaction.latest(for: Self.productID),
               latest.revocationDate != nil { purchased = false }
            owned = found || purchased
            publish()
        }
        pending = task
        await task.value
    }

    func loadProduct() async {
        guard product == nil, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            product = try await Product.products(for: [Self.productID]).first
            if product == nil { Diagnostics.log("Pro product unavailable") }
        } catch { Diagnostics.log("Pro product failed: \(error.localizedDescription)") }
    }

    func buy() async {
        guard let product, !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .unverified = result {
                    notice = "The App Store couldn’t verify this purchase. Try Restore Purchase."
                }
                await accept(result)
            case .pending:
                notice = "Waiting for approval. Pro unlocks as soon as it’s approved."
            case .userCancelled: break
            @unknown default: break
            }
        } catch StoreKitError.userCancelled {
        } catch {
            Diagnostics.log("Pro purchase failed: \(error.localizedDescription)")
            notice = "Purchase didn’t go through. \(error.localizedDescription)"
        }
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if !owned { notice = "No Pro purchase found for this Apple Account." }
        } catch StoreKitError.userCancelled {
        } catch {
            Diagnostics.log("Pro restore failed: \(error.localizedDescription)")
            notice = "Couldn’t restore. \(error.localizedDescription)"
        }
    }

    private func accept(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = result else {
            Diagnostics.log("Unverified Pro transaction ignored")
            return
        }
        guard transaction.productID == Self.productID else { return }
        purchased = transaction.revocationDate == nil
        if purchased { notice = nil }
        await refresh()
        await transaction.finish()
    }

    private func publish() {
        #if INTERNAL_PRO
        let next = testStoreKit ? owned : true
        #else
        let next = owned
        #endif
        if isPro != next { isPro = next }
        guard ProAccess.isPro != next else { return }
        do {
            try ProAccess.save(next)
            WidgetCenter.shared.reloadAllTimelines()
        } catch { Diagnostics.log("Pro snapshot failed: \(error.localizedDescription)") }
    }
}

struct ProSheet: View {
    @ObservedObject private var store = ProStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    VStack(spacing: 12) {
                        LampMark(color: .amber, lit: true, size: 88)
                        Text("Glowharp Pro").font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(store.isPro ? "Pro is active. Enjoy the glow." : "More scenes. Bigger widgets. One purchase.")
                            .foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center)

                    VStack(alignment: .leading, spacing: 20) {
                        benefit("sparkles", "Unlimited saved scenes", "Save as many custom lighting combinations as you like.")
                        benefit("square.grid.2x2.fill", "Custom medium and large widgets", "Choose up to 8 actions on medium widgets and 16 on large ones.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 24))
                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.amber.opacity(0.3)))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Always free").font(.headline).accessibilityAddTraits(.isHeader)
                        Text("All lights and colors, Siri, \(ProAccess.freeScenes) saved scenes, the full small widget and basic On and Off buttons on larger widgets.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)

                    #if INTERNAL_PRO
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Test StoreKit", isOn: $store.testStoreKit).tint(Color.amber)
                        Text("Internal build. Off previews Pro. On uses your sandbox purchase.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(16).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 18))
                    #endif
                }.padding(.horizontal, 22).padding(.vertical, 12)
            }
            .background(Color(red: 0.045, green: 0.048, blue: 0.063))
            .safeAreaInset(edge: .bottom) { if !store.isPro { purchase } }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark).tint(Color.amber)
        .task {
            store.notice = nil
            await store.loadProduct()
        }
    }

    private var purchase: some View {
        VStack(spacing: 10) {
            if let notice = store.notice {
                Text(notice).font(.footnote).multilineTextAlignment(.center)
            }
            Button {
                Task { if store.product == nil { await store.loadProduct() } else { await store.buy() } }
            } label: {
                Group {
                    if store.busy || store.loading {
                        ProgressView().tint(.black).accessibilityLabel("Contacting the App Store")
                    } else if let product = store.product {
                        Text("Unlock Pro · \(product.displayPrice)")
                    } else {
                        Text("Try again")
                    }
                }
                .font(.headline).foregroundStyle(Color.black)
                .frame(maxWidth: .infinity, minHeight: 52).background(Color.amber, in: Capsule())
            }.buttonStyle(.plain).disabled(store.busy || store.loading)
            Text(store.product == nil && !store.loading ? "Pro pricing is unavailable. Try again later."
                 : "One-time purchase. No subscription.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Restore Purchase") { Task { await store.restore() } }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44).disabled(store.busy)
        }
        .padding(.horizontal, 22).padding(.top, 14).background(.regularMaterial)
    }

    private func benefit(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.amber)
                .frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }
}
