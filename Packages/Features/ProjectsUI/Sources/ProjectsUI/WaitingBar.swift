import DesignSystem
import ProjectKit
import SwiftUI

/// Over the project chat's message box: every thread that is waiting on you,
/// one at a time, so a question can be answered without finding the thread
/// that asks it. A thread's question shows its options; any other wait (a
/// "needs you" update, a failed turn) shows its last words and an Open link.
struct WaitingBar: View {
    var model: ProjectsModel
    var project: ProjectHandle

    @State private var index = 0
    @State private var collapsed = false

    struct Item: Identifiable {
        var thread: Conversation
        var decision: ChatMessage?
        var id: String { decision?.id ?? thread.id }
    }

    /// Threads waiting on the person, oldest wait first, so the one that
    /// has waited longest is answered first.
    static func items(in project: ProjectHandle) -> [Item] {
        project.state.threads
            .filter { $0.resolvedAt == nil && project.threadState($0.id) == .waitingOnYou }
            .map { Item(thread: $0, decision: $0.pendingDecision) }
            .sorted { ($0.decision?.at ?? $0.thread.lastActivity) < ($1.decision?.at ?? $1.thread.lastActivity) }
    }

    var body: some View {
        let items = Self.items(in: project)
        if !items.isEmpty {
            let current = items[min(index, items.count - 1)]
            VStack(alignment: .leading, spacing: 8) {
                header(items: items, current: current)
                if !collapsed {
                    if let message = current.decision, let decision = message.decision {
                        question(decision, message: message, thread: current.thread)
                    } else {
                        update(current.thread)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassSurface(cornerRadius: 14)
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14)
                    .fill(Theme.needsYou)
                    .frame(width: 3)
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.15), value: collapsed)
            .onChange(of: items.count) { _, count in index = min(index, max(0, count - 1)) }
        }
    }

    private func header(items: [Item], current: Item) -> some View {
        HStack(spacing: 6) {
            Image(systemName: StatusIcon.symbol(.waitingOnYou))
                .font(Theme.ui(11, .semibold))
                .foregroundStyle(Theme.needsYou)
            Text(items.count == 1 ? "Waiting on you" : "\(items.count) threads waiting on you")
                .font(Theme.ui(11.5, .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("·").foregroundStyle(Theme.textTertiary)
            Button {
                model.openThreadID = current.thread.id
            } label: {
                HStack(spacing: 4) {
                    Text(current.thread.title).lineLimit(1)
                    Image(systemName: "arrow.up.right").font(Theme.ui(8.5, .bold))
                }
                .font(Theme.ui(11.5, .medium))
                .foregroundStyle(Theme.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("Open this thread")
            ModelBadge(model: current.thread.model, compact: true)
            Spacer(minLength: 6)
            if items.count > 1 {
                SmallIconButton(systemName: "chevron.left", help: "Previous") {
                    index = (index - 1 + items.count) % items.count
                }
                Text("\(min(index, items.count - 1) + 1) of \(items.count)")
                    .font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                    .monospacedDigit()
                SmallIconButton(systemName: "chevron.right", help: "Next") {
                    index = (index + 1) % items.count
                }
            }
            SmallIconButton(systemName: collapsed ? "chevron.up" : "chevron.down",
                            help: collapsed ? "Show the question" : "Hide the question") {
                collapsed.toggle()
            }
        }
    }

    private func question(_ decision: Decision, message: ChatMessage, thread: Conversation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(decision.question)
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let approval = decision.approval {
                ApprovalDetail(approval: approval, maxLines: 2)
            }
            ForEach(Array(decision.options.enumerated()), id: \.offset) { offset, option in
                CompactOption(option: option, recommended: offset == decision.recommended) {
                    model.answer(message, option: offset, in: project, conversation: thread.id)
                }
            }
        }
    }

    private func update(_ thread: Conversation) -> some View {
        let last = thread.messages.last { $0.author.kind != .person && $0.kind != .turnLog }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(thread.failed ? "The last turn failed. Open the thread to retry or steer it."
                               : (last.map { MarkdownCache.plain($0.text) } ?? "This thread needs you."))
                .font(Theme.ui(12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 6)
            Button("Open thread") { model.openThreadID = thread.id }
                .controlSize(.small)
                .pointingHandCursor()
        }
    }
}

/// One option on a line: its label, the Recommended tag, and what it does.
private struct CompactOption: View {
    var option: Decision.Option
    var recommended: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(option.label).font(Theme.ui(12, .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).fixedSize()
                if recommended {
                    Text("Recommended").font(Theme.ui(9.5, .semibold)).foregroundStyle(Theme.accent).fixedSize()
                }
                if !option.consequence.isEmpty {
                    Text(option.consequence).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fillStrong : Theme.fillSubtle))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .stroke(recommended ? Theme.accent.opacity(0.6) : Theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(option.consequence.isEmpty ? option.label : "\(option.label): \(option.consequence)")
    }
}

/// A 20pt borderless icon button with a hover fill.
struct SmallIconButton: View {
    var systemName: String
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Theme.ui(9.5, .bold))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.fill : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
