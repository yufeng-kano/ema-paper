import Foundation
import Observation

/// The Usage section's facts: `GET /api/billing` and `GET /api/sandbox`, and the sandbox's
/// two actions (docs/ios-settings.md § Usage). Nothing here reads what is on sale.
@MainActor
@Observable
final class UsageModel {
    private let api: SettingsAPI
    private let cache: SettingsCache
    private(set) var billing: BillingAnswer?
    private(set) var sandbox: SandboxAnswer?
    /// When the last fresh answer came; nil while only a cache is shown.
    private(set) var lastUpdated: Date?
    private(set) var isLoading = false
    private(set) var isActing = false
    var billingError: String?
    var sandboxError: String?

    init(api: SettingsAPI, cache: SettingsCache) {
        self.api = api
        self.cache = cache
        billing = cache.read(BillingAnswer.self, SettingsCache.billing)
        sandbox = cache.read(SandboxAnswer.self, SettingsCache.sandbox)
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        async let billingRead: Void = loadBilling()
        async let sandboxRead: Void = loadSandbox()
        _ = await (billingRead, sandboxRead)
        if billingError == nil || sandboxError == nil {
            lastUpdated = .now
        }
    }

    private func loadBilling() async {
        do {
            let (answer, data) = try await api.billing()
            billing = answer
            cache.write(data, SettingsCache.billing)
            billingError = nil
        } catch {
            billingError = settingsMessage(error)
        }
    }

    private func loadSandbox() async {
        do {
            let (answer, data) = try await api.sandbox()
            sandbox = answer
            cache.write(data, SettingsCache.sandbox)
            sandboxError = nil
        } catch {
            sandboxError = settingsMessage(error)
        }
    }

    func stopSandbox() async {
        await act { try await self.api.stopSandbox() }
    }

    /// Clears installed packages and shell state; documents, notes and history stay.
    func resetSandbox() async {
        await act { try await self.api.resetSandbox() }
    }

    private func act(_ action: @MainActor () async throws -> Void) async {
        isActing = true
        defer { isActing = false }
        do {
            try await action()
            sandboxError = nil
        } catch {
            sandboxError = settingsMessage(error)
        }
        await loadSandbox()
    }

    // MARK: What the section shows

    /// Whether the Extra credits group shows: a paid plan's period, or a pack held.
    var showsExtraCredits: Bool {
        guard let billing else { return false }
        return !billing.plan.isFree || !billing.packs.items.isEmpty
    }

    /// The share of the period's credits spent, 0…1; an overdrawn period is full.
    var creditsUsed: Double {
        guard let period = billing?.period, period.granted > 0 else { return 0 }
        return min(max(period.spent / period.granted, 0), 1)
    }

    /// What is left of the period's credits, never below zero.
    var creditsLeft: Double {
        max(billing?.period.remaining ?? 0, 0)
    }

    var storageUsed: Double {
        guard let workspace = sandbox?.workspace, workspace.quotaBytes > 0 else { return 0 }
        return min(max(Double(workspace.bytes) / Double(workspace.quotaBytes), 0), 1)
    }

    /// The chat rates in model id order: a dictionary keeps no order of its own.
    var chatRates: [(model: String, rate: BillingAnswer.ChatRate)] {
        (billing?.rates.chat ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}
