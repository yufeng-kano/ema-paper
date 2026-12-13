import SwiftUI

/// The run of steps between two texts: one quiet 12 pt line counted by kind with a light
/// chevron, or the step in flight after a spinner while live; open, its steps
/// (docs/ios-agent.md § The thread, *Step groups*).
struct AgentStepGroup: View {
    let key: String
    let steps: [StepItem]
    let live: Bool
    let context: AgentThreadContext
    @State private var hovering = false

    private var open: Bool { live || context.isOpen(key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                context.toggle(key)
            } label: {
                HStack(spacing: 5) {
                    if live {
                        ProgressView().controlSize(.mini)
                    }
                    Text(verbatim: context.labels.groupLabel(steps, live: live))
                        .lineLimit(1)
                        .foregroundStyle(hovering ? .primary : .secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(.system(size: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityValue(Text(open ? LocalizedStringKey("agent.expanded") : LocalizedStringKey("agent.collapsed")))
            if open {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(steps) { step in
                        AgentStepItem(step: step, context: context)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.separator).frame(width: 1).padding(.leading, 3)
                }
                .padding(.top, 2)
            }
        }
    }
}

/// One step of a group or a subagent card.
struct AgentStepItem: View {
    let step: StepItem
    let context: AgentThreadContext

    var body: some View {
        switch step {
        case .note(let key, let text):
            AgentNoteRow(key: key, text: text, context: context)
        case .skill(_, let name):
            HStack(spacing: 6) {
                Image(systemName: StepLabels.symbol(.skill)).frame(width: 15)
                Text(verbatim: agentString("agent.step.skill"))
                Text(verbatim: name).font(.system(size: 11).monospaced()).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.vertical, 2)
        case .tool(let tool):
            AgentToolStep(tool: tool, context: context)
        }
    }
}

/// What the model thought between calls: *Thought* and its first words; open, all of it.
private struct AgentNoteRow: View {
    let key: String
    let text: String
    let context: AgentThreadContext

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                context.toggle(key)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb").frame(width: 15)
                    Text("agent.thought")
                    Text(verbatim: text).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if context.isOpen(key) {
                Text(verbatim: text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// A tool call's line — glyph, verb, mono target, detail, `+N`, its mark — with a library
/// step's Undo at its end; opened, its detail: a shell step's command and output, a write's
/// diff card.
private struct AgentToolStep: View {
    let tool: ToolStep
    let context: AgentThreadContext
    @State private var hovering = false

    private var model: AgentModel { context.model }
    private var cardState: CardState? { tool.card.flatMap { model.cardStates[$0.toolUseID] } }
    private var hasDetail: Bool { tool.command != nil || tool.card != nil || !(tool.output ?? "").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    if hasDetail {
                        context.toggle(tool.key)
                    }
                } label: {
                    line
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 && hasDetail }
                // A library step's Undo, once the turn has ended, before the mark: every
                // step's mark stands in one column at the trailing edge, Undo or not.
                if let record = tool.library, context.scope.isLibrary {
                    if model.undone.contains(tool.id) {
                        Text("agent.undone").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if model.undoErrors[tool.id] == nil {
                        Button("action.undo") { Task { await model.undo(toolID: tool.id, step: record) } }
                            .font(.system(size: 11))
                            .buttonStyle(AgentLinkButtonStyle())
                            .disabled(context.isLive || model.undoPending.contains(tool.id))
                    }
                }
                mark
            }
            if let error = model.undoErrors[tool.id] {
                Text(verbatim: error).font(.system(size: 11)).foregroundStyle(.red)
            }
            if context.isOpen(tool.key) {
                detail
            }
        }
        .contextMenu {
            if let command = tool.command {
                Button("agent.step.copy_command") { context.copy(command) }
            }
        }
    }

    private var line: some View {
        let labels = context.labels
        let target = labels.target(tool.step)
        let after = labels.detail(tool.step)
        return HStack(spacing: 6) {
            Image(systemName: StepLabels.symbol(tool.step.kind)).frame(width: 15)
            Text(verbatim: labels.verb(tool.step)).layoutPriority(1)
            if !target.text.isEmpty {
                Text(verbatim: target.text)
                    .font(target.own ? .system(size: 12) : .system(size: 11).monospaced())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            // What the reader needs to know (where the items went, which lines were read) in
            // the secondary colour: the tertiary is for marks, chevrons, hints and a diff's
            // hunk headers (docs/mac.md § Windows and menus, *The Agent*).
            if !after.isEmpty {
                Text(verbatim: after).lineLimit(1)
            }
            if let added = tool.added, added > 0 {
                Text(verbatim: "+\(added)").font(.system(size: 10).monospaced()).foregroundStyle(.tint)
            }
            Spacer(minLength: 4)
        }
        .font(.system(size: 12))
        .foregroundStyle(hovering ? .primary : .secondary)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// The step's state at the row's trailing edge.
    @ViewBuilder private var mark: some View {
        if cardState?.reverted == true {
            Text("agent.reverted").font(.system(size: 10)).foregroundStyle(.secondary)
        } else {
            switch tool.status {
            case .pending: ProgressView().controlSize(.mini)
            case .ok: Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary).accessibilityLabel(Text("agent.step.ok"))
            case .error: Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).foregroundStyle(.red).accessibilityLabel(Text("agent.step.failed"))
            case .none: EmptyView()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let card = tool.card {
            AgentDiffCard(card: card, context: context)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let command = tool.command {
                    HStack(alignment: .top) {
                        Text(verbatim: command)
                            .font(.system(size: 11).monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("agent.step.copy_command", systemImage: "doc.on.doc") {
                            context.copy(command)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(Text("agent.step.copy_command"))
                    }
                }
                let output = tool.output ?? ""
                ScrollView {
                    Text(verbatim: output.isEmpty ? String(localized: "agent.step.no_output") : output)
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .fixedSize(horizontal: false, vertical: output.count < 400)
            }
            .padding(10)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// A write's diff: removed lines on a red wash, added on the accent's, each wrapped to its
/// own height; then the file, and *Applied* with Revert or *Reverted* with Apply again in a
/// document conversation (docs/ios-agent.md § The thread, *The diff card*).
private struct AgentDiffCard: View {
    let card: EditCard
    let context: AgentThreadContext

    private var model: AgentModel { context.model }
    private var state: CardState { model.cardStates[card.toolUseID] ?? CardState() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 11).monospaced())
                            .foregroundStyle(line.kind == .hunk ? .tertiary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1)
                            .background(wash(line.kind))
                    }
                }
                .textSelection(.enabled)
            }
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: card.lines.count < 16)
            Divider()
            HStack(spacing: 8) {
                Text(verbatim: context.labels.ownFile(card.path) ?? Steps.basename(card.path))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                // The revisions route is a document's: the library's card has none.
                if !context.scope.isLibrary, state.target(for: card) != nil {
                    Text(state.reverted ? LocalizedStringKey("agent.reverted") : LocalizedStringKey("agent.applied"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button(state.reverted ? LocalizedStringKey("agent.apply_again") : LocalizedStringKey("agent.revert")) {
                        Task { await model.toggle(card) }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(AgentLinkButtonStyle())
                    .disabled(context.isLive || state.pending)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            if let error = model.cardError {
                Text(verbatim: error).font(.system(size: 11)).foregroundStyle(.red).padding([.horizontal, .bottom], 8)
            }
        }
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func wash(_ kind: Steps.DiffLine.Kind) -> Color {
        switch kind {
        case .added: Color.accentColor.opacity(0.14)
        case .removed: Color.red.opacity(0.12)
        case .context, .hunk: .clear
        }
    }
}

/// A `subagent` call: its name, task, steps, time and state; opened, its own steps and its
/// report (docs/ios-agent.md § The thread, *Subagent cards*).
struct AgentSubagentCard: View {
    let card: SubagentView
    let context: AgentThreadContext

    private var key: String { "subagent-\(card.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                context.toggle(key)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if card.status == .running {
                            ProgressView().controlSize(.mini)
                        }
                        Text(verbatim: card.name).font(.system(size: 12, weight: .medium).monospaced()).foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Image(systemName: context.isOpen(key) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                    if !card.task.isEmpty {
                        Text(verbatim: card.task).font(.system(size: 12)).lineLimit(2).foregroundStyle(.primary)
                    }
                    status
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if context.isOpen(key) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(card.steps) { step in
                        AgentStepItem(step: step, context: context)
                    }
                }
                if let report = card.report, !report.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("agent.subagent.report").font(.system(size: 11)).foregroundStyle(.secondary)
                        AgentAnswerView(markdown: report, library: context.scope.isLibrary)
                    }
                }
            }
        }
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var stepCount: Int {
        card.toolCalls ?? card.steps.filter { if case .tool = $0 { true } else { false } }.count
    }

    private var status: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            HStack(spacing: 5) {
                Text(stepCount == 1 ? String(localized: "agent.subagent.steps.one") : String(localized: "agent.subagent.steps \(stepCount)"))
                if let elapsed = elapsed(at: timeline.date) {
                    Text(verbatim: "·")
                    Text(verbatim: StepLabels.duration(milliseconds: elapsed))
                }
                Text(verbatim: "·")
                Text(verbatim: state).lineLimit(1)
            }
            .font(.system(size: 11))
            .monospacedDigit()
        }
    }

    private func elapsed(at now: Date) -> Int? {
        if let stored = card.elapsedMilliseconds {
            return stored
        }
        guard card.status == .running, let start = context.model.subagentStarts[card.id] else { return nil }
        return Int(now.timeIntervalSince(start) * 1000)
    }

    private var state: String {
        switch card.status {
        case .running: context.labels.inFlight(card.steps)
        case .ok: String(localized: "agent.subagent.reported")
        case .error: String(localized: "agent.subagent.failed")
        case .none: String(localized: "agent.subagent.interrupted")
        }
    }
}
