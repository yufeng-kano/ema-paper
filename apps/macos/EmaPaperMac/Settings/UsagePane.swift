import SwiftUI

/// *Usage*: the plan, the usage limits, the extra credits, the rates and the sandbox, as
/// facts (docs/ios-settings.md § Usage). Nothing here buys, prices or says where to buy,
/// and no pack is named by where it came from: App Store guidelines 3.1.1 and 3.1.3
/// (docs/mac.md § Platform and App Store).
struct SettingsUsagePane: View {
    let model: UsageModel
    @State private var confirmsReset = false
    @State private var showsAllPacks = false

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
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                }
            }
            sandboxSection
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 640)
        .task { await model.load() }
        .confirmationDialog("settings.sandbox.reset.title", isPresented: $confirmsReset) {
            Button("settings.sandbox.reset", role: .destructive) {
                Task { await model.resetSandbox() }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("settings.sandbox.reset.message")
        }
        .sheet(isPresented: $showsAllPacks) {
            if let billing = model.billing {
                SettingsPacksSheet(packs: billing.packs)
            }
        }
    }

    // MARK: Plan

    private func planName(_ id: String) -> String {
        id == "free" ? String(localized: "settings.usage.free") : id.localizedCapitalized
    }

    @ViewBuilder
    private func planSection(_ billing: BillingAnswer) -> some View {
        let plan = billing.plan
        Section {
            // The subscription's state at the row's right, where the plan reads as what it
            // is: a cancelled plan does not pass for one that renews.
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: planName(plan.id))
                    Text(verbatim: [
                        String(localized: "settings.usage.plan.credits \(plan.credits.settingsCredits)"),
                        String(localized: "settings.usage.plan.storage \(plan.storageBytes.settingsBytes)"),
                        String(localized: "settings.usage.plan.jobs \(plan.maxJobs)"),
                        plan.sandbox ? String(localized: "settings.usage.plan.sandbox") : String(localized: "settings.usage.plan.no_sandbox"),
                    ].joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let subscription = billing.subscription, subscription.isLive {
                    Group {
                        if subscription.cancelAtPeriodEnd {
                            Text("settings.usage.plan.cancelled \(subscription.periodEnd?.settingsDay ?? "—")")
                        } else if let end = subscription.periodEnd {
                            Text("settings.usage.plan.renews \(end.settingsDay)")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .fixedSize()
                }
            }
            .padding(.vertical, 3)
        } header: {
            Text("settings.usage.plan")
                .settingsHeader()
        } footer: {
            let facts = planFacts(billing)
            if !facts.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(facts, id: \.self) { fact in
                        Text(verbatim: fact)
                    }
                }
                .settingsFooter()
            }
        }
    }

    /// The lines under the plan: what a lapsed or cancelled subscription means, the granted
    /// days, a stale answer. The row says the state itself.
    private func planFacts(_ billing: BillingAnswer) -> [String] {
        var facts: [String] = []
        if let subscription = billing.subscription {
            if !subscription.isLive {
                facts.append(String(localized: "settings.usage.lapsed \(subscription.status)"))
            } else if subscription.cancelAtPeriodEnd {
                facts.append(String(localized: "settings.usage.cancel_then_free"))
            }
        }
        if let grant = billing.planGrant {
            if billing.period.source == "grant" {
                facts.append(String(localized: "settings.usage.granted_runs \(planName(grant.planID)) \((grant.periodEnd ?? billing.period.end)?.settingsDay ?? "—")"))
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
                lines: [
                    String(localized: "settings.usage.resets \(billing.period.end?.settingsDay ?? "—")") + " · "
                        + String(localized: "settings.usage.left \(model.creditsLeft.settingsCredits) \(billing.period.granted.settingsCredits)"),
                ],
                used: model.creditsUsed
            )
            if let workspace = model.sandbox?.workspace {
                SettingsUsageBar(
                    title: "settings.usage.storage",
                    lines: [String(localized: "settings.usage.storage_of \(workspace.bytes.settingsBytes) \(workspace.quotaBytes.settingsBytes)")]
                        + storageParts(workspace),
                    used: model.storageUsed
                )
            }
        } header: {
            Text("settings.usage.limits")
                .settingsHeader()
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                SettingsErrorText(message: model.billingError)
                // The time of the last read as a note, Refresh as a button at the right.
                HStack(alignment: .center) {
                    if let updated = model.lastUpdated {
                        Text("settings.usage.updated \(updated.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("settings.refresh", systemImage: "arrow.clockwise") {
                        Task { await model.load() }
                    }
                    .controlSize(.small)
                    .disabled(model.isLoading)
                    .help(Text("settings.refresh"))
                }
            }
        }
    }

    /// What the used storage is made of, *Files · Trash · Revisions*; a part holding
    /// nothing is left out.
    private func storageParts(_ workspace: SandboxAnswer.Workspace) -> [String] {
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
        return parts.isEmpty ? [] : [parts.joined(separator: " · ")]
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
                    SettingsPackRow(pack: pack)
                }
                if billing.packs.items.count > 3 {
                    Button("settings.usage.packs.all \(billing.packs.items.count)") { showsAllPacks = true }
                        .buttonStyle(.link)
                }
            }
        } header: {
            HStack {
                Text("settings.usage.packs")
                Spacer()
                Text("settings.usage.packs.left \(billing.packs.remaining.settingsCredits)")
                    .fontWeight(.regular)
                    .monospacedDigit()
            }
            .settingsHeader()
        } footer: {
            Text("settings.usage.packs.footer")
                .settingsFooter()
        }
    }

    // MARK: Rates

    /// The parse's and the web search's rates, and each priced model's per 1K tokens: the
    /// app links to no web page, so the web's rates page is here.
    @ViewBuilder
    private func ratesSection(_ billing: BillingAnswer) -> some View {
        Section {
            LabeledContent("settings.rates.parse", value: String(localized: "settings.rates.credits \(billing.rates.parsePerPage.settingsCredits)"))
            if let search = billing.rates.webSearchPerCall {
                LabeledContent("settings.rates.web_search", value: String(localized: "settings.rates.credits \(search.settingsCredits)"))
            }
            if !model.chatRates.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("settings.rates.chat")
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 4) {
                        GridRow {
                            Text("settings.agent.model")
                                .gridColumnAlignment(.leading)
                            Text("settings.rates.input")
                            Text("settings.rates.output")
                            Text("settings.rates.cache_read")
                            Text("settings.rates.cache_write")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        Divider()
                        ForEach(model.chatRates, id: \.model) { entry in
                            GridRow {
                                Text(verbatim: entry.model)
                                    .font(.system(size: 12).monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(verbatim: entry.rate.input.settingsCredits)
                                Text(verbatim: entry.rate.output.settingsCredits)
                                Text(verbatim: entry.rate.cacheRead.settingsCredits)
                                Text(verbatim: entry.rate.cacheWrite.settingsCredits)
                            }
                            .font(.system(size: 12).monospacedDigit())
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("settings.rates")
                .settingsHeader()
        } footer: {
            Text("settings.rates.footer")
                .settingsFooter()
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
                            switch sandbox.state {
                            case "running": Text("settings.sandbox.running")
                            case "stopped": Text("settings.sandbox.stopped")
                            default: Text(verbatim: sandbox.state)
                            }
                        }
                    }
                    LabeledContent("settings.sandbox.last_used") {
                        if let used = sandbox.lastUsedAt {
                            Text(used, format: .relative(presentation: .named))
                        } else {
                            Text("settings.sandbox.never_used")
                        }
                    }
                    HStack {
                        Spacer()
                        if sandbox.state != "stopped" {
                            Button("settings.sandbox.stop") {
                                Task { await model.stopSandbox() }
                            }
                            .disabled(model.isActing)
                        }
                        // Asks first: installed packages and shell state go.
                        SettingsDestructiveButton(title: "settings.sandbox.reset") { confirmsReset = true }
                            .disabled(model.isActing)
                    }
                }
            } header: {
                Text("settings.sandbox")
                    .settingsHeader()
            } footer: {
                SettingsErrorText(message: model.sandboxError)
            }
        } else if let error = model.sandboxError {
            Section {
                SettingsErrorText(message: error)
            } header: {
                Text("settings.sandbox")
                    .settingsHeader()
            }
        }
    }
}

/// A pack: when it came and when it expires, what it granted and spent, and its state at
/// the right as a word with its dot: what it has left, lit while it still gives credits, or
/// *Refunded* or *Expired*. What is left reads first, the granted and spent in the secondary
/// colour. Where it came from is not said: a bought, a redeemed and a granted pack each read
/// *Added {date}* (docs/ios-settings.md § Usage).
private struct SettingsPackRow: View {
    let pack: BillingAnswer.Pack

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("settings.usage.pack.added \(pack.purchasedAt?.settingsDay ?? "—")")
                    .font(.system(size: 13))
                Text("settings.usage.pack.expires \(pack.expiresAt?.settingsDay ?? "—")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Text("settings.usage.pack.granted \(pack.credits.settingsCredits)")
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 84, alignment: .trailing)
            Text("settings.usage.pack.spent \(pack.spent.settingsCredits)")
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 84, alignment: .trailing)
            HStack(spacing: 6) {
                SettingsStateDot(lit: pack.active)
                if pack.status == "refunded" {
                    Text("settings.usage.pack.refunded")
                        .foregroundStyle(.secondary)
                } else if !pack.active {
                    Text("settings.usage.pack.expired")
                        .foregroundStyle(.secondary)
                } else {
                    Text("settings.usage.pack.left \(pack.remaining.settingsCredits)")
                }
            }
            .fixedSize()
            .frame(minWidth: 96, alignment: .trailing)
        }
        .font(.system(size: 12).monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

/// *See all N*: every pack, so the group never grows with them.
struct SettingsPacksSheet: View {
    @Environment(\.dismiss) private var dismiss
    let packs: BillingAnswer.Packs

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("settings.usage.packs")
                Spacer()
                Text("settings.usage.packs.left \(packs.remaining.settingsCredits)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .settingsSheetTitle()
            // As tall as the packs it lists, up to a height it then scrolls in.
            Form {
                Section {
                    ForEach(packs.items) { pack in
                        SettingsPackRow(pack: pack)
                    }
                } footer: {
                    Text("settings.usage.packs.footer")
                        .settingsFooter()
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 440)
            Divider()
            HStack {
                Spacer()
                Button("action.done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .settingsSheetFoot()
        }
        .frame(width: 620)
        .fixedSize(horizontal: false, vertical: true)
    }
}
