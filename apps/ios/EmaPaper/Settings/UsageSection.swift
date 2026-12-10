import SwiftUI

/// The plan, the usage limits, the extra credits, the rates and the sandbox, as facts
/// (docs/ios-settings.md § Usage). Nothing here buys, prices or names where to buy: App
/// Store guidelines 3.1.1 and 3.1.3.
struct UsageSection: View {
    let model: UsageModel
    @State private var confirmsReset = false

    var body: some View {
        Form {
            if let billing = model.billing {
                planSection(billing)
                limitsSection(billing)
                if model.showsExtraCredits {
                    extraCreditsSection(billing)
                }
                ratesSection(billing)
            } else if let error = model.billingError {
                Section {
                    SettingsErrorText(message: error)
                    Button("action.retry") { Task { await model.load() } }
                }
            } else {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            sandboxSection
        }
        .formStyle(.grouped)
        .navigationTitle("settings.section.usage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.load() }
                } label: {
                    Label("settings.refresh", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading)
            }
        }
        .refreshable { await model.load() }
        .task { await model.load() }
        .confirmationDialog("settings.sandbox.reset.title", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("settings.sandbox.reset", role: .destructive) {
                Task { await model.resetSandbox() }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("settings.sandbox.reset.message")
        }
    }

    // MARK: Plan

    private func planName(_ id: String) -> String {
        id == "free" ? String(localized: "settings.usage.free") : id.localizedCapitalized
    }

    private func day(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .omitted) ?? "—"
    }

    @ViewBuilder
    private func planSection(_ billing: BillingAnswer) -> some View {
        let plan = billing.plan
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: planName(plan.id))
                    .font(.title3.weight(.semibold))
                Text(verbatim: [
                    String(localized: "settings.usage.plan.credits \(plan.credits.settingsCredits)"),
                    String(localized: "settings.usage.plan.storage \(plan.storageBytes.settingsBytes)"),
                    String(localized: "settings.usage.plan.jobs \(plan.maxJobs)"),
                    plan.sandbox ? String(localized: "settings.usage.plan.sandbox") : String(localized: "settings.usage.plan.no_sandbox"),
                ].joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            ForEach(planFacts(billing), id: \.self) { fact in
                Text(verbatim: fact)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("settings.usage.plan")
        }
    }

    /// The lines under the plan: the subscription's state, the granted days, a stale answer.
    private func planFacts(_ billing: BillingAnswer) -> [String] {
        var facts: [String] = []
        if let subscription = billing.subscription {
            if !subscription.isLive {
                facts.append(String(localized: "settings.usage.lapsed \(subscription.status)"))
            } else if subscription.cancelAtPeriodEnd {
                facts.append(String(localized: "settings.usage.cancel_at_end \(day(subscription.periodEnd))"))
            } else if let end = subscription.periodEnd {
                facts.append(String(localized: "settings.usage.renews \(day(end))"))
            }
        }
        if let grant = billing.planGrant {
            if billing.period.source == "grant" {
                facts.append(String(localized: "settings.usage.granted_runs \(planName(grant.planID)) \(day(grant.periodEnd ?? billing.period.end))"))
                if grant.daysBanked > 0 {
                    facts.append(String(localized: "settings.usage.granted_more \(grant.daysBanked)"))
                }
            } else if billing.period.source == "subscription", grant.daysBanked > 0 {
                facts.append(String(localized: "settings.usage.granted_banked \(grant.daysBanked) \(planName(grant.planID))"))
            }
        }
        if billing.payReachable == false {
            facts.append(String(localized: "settings.usage.behind"))
        }
        return facts
    }

    // MARK: Usage limits

    @ViewBuilder
    private func limitsSection(_ billing: BillingAnswer) -> some View {
        Section {
            SettingsUsageBar(
                title: "settings.usage.credits",
                detail: String(localized: "settings.usage.resets \(day(billing.period.end))") + " · "
                    + String(localized: "settings.usage.left \(model.creditsLeft.settingsCredits) \(billing.period.granted.settingsCredits)"),
                extra: nil,
                used: model.creditsUsed
            )
            if let workspace = model.sandbox?.workspace {
                SettingsUsageBar(
                    title: "settings.usage.storage",
                    detail: String(localized: "settings.usage.storage_of \(workspace.bytes.settingsBytes) \(workspace.quotaBytes.settingsBytes)"),
                    extra: storageParts(workspace),
                    used: model.storageUsed
                )
            }
        } header: {
            Text("settings.usage.limits")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                SettingsErrorText(message: model.billingError)
                if let updated = model.lastUpdated {
                    Text("settings.usage.updated \(updated.formatted(date: .omitted, time: .shortened))")
                }
            }
        }
    }

    /// What the used storage is made of; a part holding nothing is left out.
    private func storageParts(_ workspace: SandboxAnswer.Workspace) -> String? {
        var parts: [String] = []
        if workspace.filesBytes > 0 {
            parts.append(String(localized: "settings.usage.storage.files \(workspace.filesBytes.settingsBytes)"))
        }
        if workspace.trashBytes > 0 {
            parts.append(String(localized: "settings.usage.storage.trash \(workspace.trashBytes.settingsBytes)"))
        }
        if workspace.historyBytes > 0 {
            parts.append(String(localized: "settings.usage.storage.revisions \(workspace.historyBytes.settingsBytes)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Extra credits

    @ViewBuilder
    private func extraCreditsSection(_ billing: BillingAnswer) -> some View {
        Section {
            if billing.packs.items.isEmpty {
                Text("settings.usage.packs.none")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(billing.packs.items.prefix(3)) { pack in
                    PackRow(pack: pack)
                }
                if billing.packs.items.count > 3 {
                    NavigationLink {
                        List(billing.packs.items) { pack in
                            PackRow(pack: pack)
                        }
                        .navigationTitle("settings.usage.packs")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Text("settings.usage.packs.all \(billing.packs.items.count)")
                    }
                }
            }
        } header: {
            HStack {
                Text("settings.usage.packs")
                Spacer()
                Text("settings.usage.packs.left \(billing.packs.remaining.settingsCredits)")
                    .monospacedDigit()
            }
        } footer: {
            Text("settings.usage.packs.footer")
        }
    }

    // MARK: Rates

    @ViewBuilder
    private func ratesSection(_ billing: BillingAnswer) -> some View {
        Section {
            LabeledContent("settings.rates.parse", value: String(localized: "settings.rates.credits \(billing.rates.parsePerPage.settingsCredits)"))
            if let search = billing.rates.webSearchPerCall {
                LabeledContent("settings.rates.web_search", value: String(localized: "settings.rates.credits \(search.settingsCredits)"))
            }
            if !model.chatRates.isEmpty {
                DisclosureGroup("settings.rates.chat") {
                    ForEach(model.chatRates, id: \.model) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: entry.model)
                                .font(.subheadline.monospaced())
                            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                                GridRow {
                                    Text("settings.rates.input")
                                    Text(verbatim: entry.rate.input.settingsCredits).monospacedDigit()
                                    Text("settings.rates.output")
                                    Text(verbatim: entry.rate.output.settingsCredits).monospacedDigit()
                                }
                                GridRow {
                                    Text("settings.rates.cache_read")
                                    Text(verbatim: entry.rate.cacheRead.settingsCredits).monospacedDigit()
                                    Text("settings.rates.cache_write")
                                    Text(verbatim: entry.rate.cacheWrite.settingsCredits).monospacedDigit()
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        } header: {
            Text("settings.rates")
        } footer: {
            Text("settings.rates.footer")
        }
    }

    // MARK: Sandbox

    @ViewBuilder
    private var sandboxSection: some View {
        if let sandbox = model.sandbox {
            Section {
                if !sandbox.granted {
                    Text("settings.sandbox.not_in_plan")
                        .foregroundStyle(.secondary)
                } else if sandbox.state == "unavailable" {
                    Text("settings.sandbox.unavailable")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("settings.sandbox.state") {
                        HStack(spacing: 6) {
                            SettingsStateDot(lit: sandbox.state == "running")
                            Text(stateName(sandbox.state))
                        }
                    }
                    LabeledContent("settings.sandbox.last_used") {
                        if let used = sandbox.lastUsedAt {
                            Text(used, format: .relative(presentation: .named))
                        } else {
                            Text("settings.sandbox.never_used")
                        }
                    }
                    if sandbox.state != "stopped" {
                        Button("settings.sandbox.stop") {
                            Task { await model.stopSandbox() }
                        }
                        .disabled(model.isActing)
                    }
                    Button("settings.sandbox.reset", role: .destructive) {
                        confirmsReset = true
                    }
                    .disabled(model.isActing)
                }
            } header: {
                Text("settings.sandbox")
            } footer: {
                SettingsErrorText(message: model.sandboxError)
            }
        } else if let error = model.sandboxError {
            Section("settings.sandbox") {
                SettingsErrorText(message: error)
            }
        }
    }

    private func stateName(_ state: String) -> LocalizedStringKey {
        switch state {
        case "running": "settings.sandbox.running"
        case "stopped": "settings.sandbox.stopped"
        default: LocalizedStringKey(state)
        }
    }
}

/// A pack: a dot lit while it still gives credits, when it came and expires, and what it
/// granted, spent and has left. Where it came from is not said (docs/ios-settings.md § Usage).
private struct PackRow: View {
    let pack: BillingAnswer.Pack

    private func day(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .omitted) ?? "—"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SettingsStateDot(lit: pack.active)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                Text("settings.usage.pack.added \(day(pack.purchasedAt))")
                Text("settings.usage.pack.expires \(day(pack.expiresAt))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("settings.usage.pack.granted \(pack.credits.settingsCredits)")
                Text("settings.usage.pack.spent \(pack.spent.settingsCredits)")
                    .foregroundStyle(.secondary)
                Group {
                    if pack.status == "refunded" {
                        Text("settings.usage.pack.refunded")
                    } else if !pack.active {
                        Text("settings.usage.pack.expired")
                    } else {
                        Text("settings.usage.pack.left \(pack.remaining.settingsCredits)")
                    }
                }
                .foregroundStyle(.secondary)
            }
            .font(.footnote.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}
