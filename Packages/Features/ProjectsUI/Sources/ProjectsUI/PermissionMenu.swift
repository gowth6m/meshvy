import DesignSystem
import ProjectKit
import SwiftUI

/// The permission mode beside the model in the message box: what this
/// thread (or, in the project chat, the whole project) may do without asking.
struct PermissionMenu: View {
    /// The thread's own mode; nil follows the project.
    var current: PermissionMode?
    /// The project's mode, which a thread follows by default.
    var project: PermissionMode
    /// Whether this sets a thread, which can also follow the project.
    var isThread: Bool
    var runtime: Runtime
    var onSelect: (PermissionMode?) -> Void
    @Environment(\.composerDensity) private var density
    @State private var hovering = false

    private var effective: PermissionMode { current ?? project }

    var body: some View {
        Menu {
            if isThread {
                Button {
                    onSelect(nil)
                } label: {
                    Label("Project default (\(project.title))", systemImage: current == nil ? "checkmark" : project.symbol)
                }
                Divider()
            }
            ForEach(PermissionMode.allCases, id: \.self) { mode in
                Button {
                    onSelect(mode)
                } label: {
                    Label(mode.title + " — " + mode.detail,
                          systemImage: (isThread ? current == mode : project == mode) ? "checkmark" : mode.symbol)
                }
            }
            if let limits = effective.limits(for: runtime) {
                Divider()
                Text(limits)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: effective.symbol).font(Theme.ui(10.5, .medium))
                if density == .regular {
                    Text(effective.shortTitle).font(Theme.ui(12, .medium)).lineLimit(1)
                }
            }
            .foregroundStyle(effective == .fullAccess ? Theme.needsYou : Theme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : Color.clear))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(help)
    }

    private var help: String {
        var text = "\(effective.title): \(effective.detail)"
        if isThread && current == nil { text += " (the project's default)" }
        if !isThread { text += " Applies to every thread that follows the project." }
        if let limits = effective.limits(for: runtime) { text += "\n" + limits }
        return text
    }
}

/// The three modes as a segmented row with what the chosen one means, for
/// Project settings.
struct PermissionModePicker: View {
    @Binding var mode: PermissionMode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: $mode) {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .pointingHandCursor()
            Text(mode.detail + (mode == .fullAccess ? " Nothing stops a mistake before it happens." : ""))
                .font(Theme.ui(12))
                .foregroundStyle(mode == .fullAccess ? Theme.needsYou : Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What an approval card asks about: the command or path in mono, and the
/// edit or file content under it when there is one.
struct ApprovalDetail: View {
    var approval: ToolApproval
    var maxLines: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !approval.summary.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: approval.kind == .command ? "terminal" : approval.kind == .edit ? "pencil" : "wrench.and.screwdriver")
                        .font(Theme.ui(10.5))
                        .foregroundStyle(Theme.textTertiary)
                    Text(approval.summary)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(maxLines ?? 6)
                        .textSelection(.enabled)
                }
            }
            if let detail = approval.detail, !detail.isEmpty {
                Text(detail)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(maxLines.map { $0 * 3 } ?? 14)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fillSubtle))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.hairline, lineWidth: 1))
    }
}
