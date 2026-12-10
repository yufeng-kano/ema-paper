import SwiftUI
import UIKit

/// A segmented picker under its label: a segmented control in a form shows no label.
struct SettingsLabeledPicker<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: () -> Options

    init(_ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.segmented)
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}

/// The live `n / max` count every editor shows, red past the cap.
struct SettingsCharCount: View {
    let count: Int
    let max: Int?

    var isOver: Bool { max.map { count > $0 } ?? false }

    var body: some View {
        Group {
            if let max {
                Text(verbatim: "\(count.formatted()) / \(max.formatted())")
            } else {
                Text(verbatim: count.formatted())
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(isOver ? Color.red : Color.secondary)
    }
}

/// A usage bar: the name and a line under it, the bar, and *N% used*.
struct SettingsUsageBar: View {
    let title: LocalizedStringKey
    let detail: String
    let extra: String?
    /// 0…1.
    let used: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer()
                Text("settings.usage.used \(Int((used * 100).rounded()))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: used)
                .tint(used >= 1 ? .red : .accentColor)
            Text(verbatim: detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let extra {
                Text(verbatim: extra)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A state's dot: lit while live.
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
            UIPasteboard.general.string = text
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

/// A refusal or a failed read, in the group it belongs to.
struct SettingsErrorText: View {
    let message: String?

    var body: some View {
        if let message {
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.footnote)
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
                    .font(.caption.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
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
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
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
