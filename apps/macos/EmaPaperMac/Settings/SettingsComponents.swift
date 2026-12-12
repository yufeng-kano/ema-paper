import AppKit
import SwiftUI

/// The live `n / max` count every editor of the settings shows, red past the cap
/// (docs/ios-settings.md § Agent, *Limits*).
struct SettingsCharCount: View {
    let count: Int
    let max: Int?

    var body: some View {
        Group {
            if let max {
                Text(verbatim: "\(count.formatted()) / \(max.formatted())")
            } else {
                Text(verbatim: count.formatted())
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(max.map { count > $0 } ?? false ? Color.red : Color.secondary)
    }
}

/// A usage limit as the web draws one (docs/web.md § The Usage section): the name and its
/// lines at the left, a rounded bar in the middle, *N% used* at the right. The bar is drawn,
/// not a `ProgressView`: its fill is the secondary colour, red once the limit is reached, the
/// same in a window in front and behind, and never the accent (docs/mac.md § Design,
/// *Colour*).
struct SettingsUsageBar: View {
    let title: LocalizedStringKey
    let lines: [String]
    /// 0…1.
    let used: Double

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                // The regular weight of every row title in the settings' forms.
                Text(title)
                    .font(.system(size: 13))
                ForEach(lines, id: \.self) { line in
                    Text(verbatim: line)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Capsule()
                .fill(.fill.secondary)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(used >= 1 ? Color.red : Color.secondary)
                            .frame(width: proxy.size.width * min(max(used, 0), 1))
                    }
                }
                .frame(width: 200, height: 6)
            Text("settings.usage.used \(Int((used * 100).rounded()))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// A state's dot: lit while live (a running sandbox, a pack that still gives credits).
struct SettingsStateDot: View {
    let lit: Bool

    var body: some View {
        Circle()
            .fill(lit ? Color.green : Color.secondary.opacity(0.4))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// Copies `text` to the pasteboard and says so for a moment: a small bare button in the
/// secondary colour beside what it copies.
struct SettingsCopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        } label: {
            Label(copied ? LocalizedStringKey("settings.copied") : LocalizedStringKey("action.copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .fixedSize()
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// An action that removes or clears: the system's bordered button with its title in red,
/// grey while disabled, never a filled red (docs/mac.md § Design). The caller asks first
/// where it should; a confirmation dialog's own button keeps the system's destructive style.
struct SettingsDestructiveButton: View {
    let title: LocalizedStringKey
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(role: .destructive, action: action) {
            Text(title)
                .foregroundStyle(isEnabled ? Color.red : Color.secondary)
        }
    }
}

/// A refusal or a failed read, in the group it belongs to (docs/ios-settings.md § Usage,
/// *Errors*).
struct SettingsErrorText: View {
    let message: String?

    var body: some View {
        if let message {
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.system(size: 11))
            .foregroundStyle(.red)
        }
    }
}

/// Monospaced chips that wrap, on the `chip` colour: the chat agent's tools.
struct SettingsChips: View {
    let names: [String]

    var body: some View {
        SettingsFlowLayout(spacing: 6) {
            ForEach(names, id: \.self) { name in
                Text(verbatim: name)
                    .font(.system(size: 11).monospaced())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.chip, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }
}

/// Lays its views out in rows, wrapping at the width it is given.
struct SettingsFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty {
            rows.append(row)
        }
        return rows
    }
}

extension View {
    /// A sheet's title at its top: 17 pt semibold at the sheet's 20 pt margin, the same in
    /// every sheet of the settings, on one line: a long skill or subagent name is cut in its
    /// middle, the name field showing it whole. What stands at its right takes its own font.
    func settingsSheetTitle() -> some View {
        font(.system(size: 17, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 20)
    }

    /// A sheet's foot, under the hairline the sheet draws: a leading action, then Cancel and
    /// the sheet's own action at the right, at the sheet's 20 pt margin.
    func settingsSheetFoot() -> some View {
        padding(.horizontal, 20)
            .padding(.vertical, 16)
    }
}

extension Double {
    /// A credit figure as the web shows one: whole, or with up to two decimals.
    var settingsCredits: String {
        formatted(.number.precision(.fractionLength(0...2)))
    }
}

extension Int64 {
    var settingsBytes: String {
        formatted(.byteCount(style: .file))
    }
}

extension Date {
    /// A day as the settings name one: *Jan 1, 2027*.
    var settingsDay: String {
        formatted(date: .abbreviated, time: .omitted)
    }
}
