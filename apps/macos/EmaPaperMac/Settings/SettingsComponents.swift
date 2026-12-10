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
/// lines at the left, a rounded bar in the middle, *N% used* at the right.
struct SettingsUsageBar: View {
    let title: LocalizedStringKey
    let lines: [String]
    /// 0…1.
    let used: Double

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                ForEach(lines, id: \.self) { line in
                    Text(verbatim: line)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView(value: used)
                .tint(used >= 1 ? .red : .accentColor)
                .frame(width: 220)
            Text("settings.usage.used \(Int((used * 100).rounded()))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.vertical, 2)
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

/// Copies `text` to the pasteboard and says so for a moment.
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
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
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

/// Monospaced chips that wrap: the chat agent's tools.
struct SettingsChips: View {
    let names: [String]

    var body: some View {
        SettingsFlowLayout(spacing: 6) {
            ForEach(names, id: \.self) { name in
                Text(verbatim: name)
                    .font(.system(size: 11).monospaced())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: Capsule())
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
