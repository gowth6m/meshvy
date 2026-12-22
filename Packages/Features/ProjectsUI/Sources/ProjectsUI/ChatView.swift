import DesignSystem
import ProjectKit
import SwiftUI

/// A conversation: the coordinator's project chat, or one thread.
struct ChatView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var conversationID: String
    var placeholder: String

    @State private var draft = ""

    private var conversation: Conversation? { project.conversation(conversationID) }
    private var running: Bool { project.busy.contains(conversationID) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if conversation?.messages.isEmpty ?? true {
                            EmptyChat(isCoordinator: conversationID == Conversation.coordinatorID)
                        }
                        ForEach(conversation?.messages ?? []) { message in
                            MessageRow(model: model, project: project, conversationID: conversationID, message: message)
                                .id(message.id)
                        }
                        ActivityLine(activity: project.activities[conversationID], running: running)
                            .id("activity")
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: conversation?.messages.count ?? 0) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("activity", anchor: .bottom) }
                }
                .onAppear { proxy.scrollTo("activity", anchor: .bottom) }
            }
            Composer(draft: $draft, placeholder: placeholder, running: running,
                     send: { model.send(draft, in: project, to: conversationID); draft = "" },
                     stop: { model.stop(conversationID, in: project) }) {
                if let current = conversation?.model {
                    ModelMenu(model: model, current: current) { choice in
                        model.setModel(choice, for: conversationID, in: project)
                    }
                }
            }
        }
        .background(Theme.canvas)
    }
}

private struct EmptyChat: View {
    var isCoordinator: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isCoordinator ? "Send work to this project" : "This thread has no messages yet")
                .font(Theme.ui(15, .semibold)).foregroundStyle(Theme.textPrimary)
            Text(isCoordinator
                 ? "Ask a question, paste a bug, or list several tasks. The coordinator answers quick questions itself and starts a thread for each piece of work, on the model that fits it."
                 : "Write here to steer this thread directly.")
                .font(Theme.ui(12.5)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 40)
    }
}

/// The message box, as in Claude: one rounded field with the text on top and
/// a row beneath it holding the model picker and the send button.
struct Composer<Accessory: View>: View {
    @Binding var draft: String
    var placeholder: String
    var running: Bool
    var send: () -> Void
    var stop: () -> Void
    @ViewBuilder var accessory: Accessory

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(placeholder)
                        .font(Theme.ui(13.5))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, 5)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                // The scroller is hidden: with "always show scroll bars" (or a
                // mouse plugged in) AppKit draws a gutter in an empty field.
                TextEditor(text: $draft)
                    .font(Theme.ui(13.5))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .frame(minHeight: 22, maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                accessory
                Spacer(minLength: 0)
                if running {
                    RoundButton(systemImage: "stop.fill", enabled: true, help: "Stop this turn", action: stop)
                }
                RoundButton(systemImage: "arrow.up", enabled: !isEmpty, help: "Send (⌘↩)", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairlineStrong, lineWidth: 0.75))
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }
}

/// The send and stop buttons: a filled circle when it can act, a quiet one
/// when it can't, and its icon readable either way.
private struct RoundButton: View {
    var systemImage: String
    var enabled: Bool
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(enabled ? Theme.onAccent : Theme.textTertiary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(enabled ? Theme.accent : Theme.fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

/// One message, drawn by kind.
struct MessageRow: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var conversationID: String
    var message: ChatMessage

    var body: some View {
        switch message.kind {
        case .threadStarted:
            ThreadChip(model: model, project: project, threadID: message.threadID ?? "", title: message.text)
        case .relay:
            RelayNote(project: project, message: message)
        case .decision:
            DecisionCard(model: model, project: project, conversationID: conversationID, message: message)
        case .error:
            Label { Text(message.text).font(Theme.ui(12)).textSelection(.enabled) } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(Theme.danger)
        case .text:
            if message.author.kind == .person {
                PersonBubble(message: message)
            } else if message.author.kind == .system {
                Text(message.text).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
            } else {
                AgentMessage(message: message)
            }
        }
    }
}

private struct PersonBubble: View {
    var message: ChatMessage

    var body: some View {
        HStack {
            Spacer(minLength: 80)
            MarkdownText(text: message.text)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surfaceRaised))
        }
    }
}

private struct AgentMessage: View {
    var message: ChatMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let model = message.author.model { ModelBadge(model: model) }
                if let update = message.update, update != .progress {
                    Text(Self.label(update))
                        .font(Theme.ui(10, .semibold))
                        .foregroundStyle(update == .needsYou ? Theme.needsYou : Theme.accent)
                }
                Spacer()
                Text(message.at.shortTime).font(Theme.ui(10)).foregroundStyle(Theme.textTertiary)
            }
            MarkdownText(text: message.text)
        }
    }

    static func label(_ update: UpdateType) -> String {
        switch update {
        case .progress: return ""
        case .result: return "RESULT"
        case .ready: return "READY FOR YOU"
        case .needsYou: return "NEEDS YOU"
        }
    }
}

/// "Started thread …" in the project chat, which opens the thread.
private struct ThreadChip: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var threadID: String
    var title: String

    var body: some View {
        let thread = project.conversation(threadID)
        Button {
            model.openThreadID = threadID
        } label: {
            HStack(spacing: 8) {
                StateDot(state: project.threadState(threadID))
                Text(thread?.title ?? title).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary)
                if let model = thread?.model { ModelBadge(model: model, compact: true) }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help("Open this thread")
    }
}

/// A note between agents, shown small.
private struct RelayNote: View {
    var project: ProjectHandle
    var message: ChatMessage

    var body: some View {
        let from: String = {
            if message.author.kind == .coordinator { return "Coordinator" }
            if let id = message.author.threadID ?? message.threadID { return project.conversation(id)?.title ?? "Thread" }
            return "Thread"
        }()
        VStack(alignment: .leading, spacing: 3) {
            Text("\(from) → \(message.author.kind == .coordinator ? "thread" : "coordinator")")
                .font(Theme.ui(10, .semibold)).foregroundStyle(Theme.textTertiary)
            Text(message.text).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                .lineLimit(6).textSelection(.enabled)
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairlineStrong).frame(width: 2) }
    }
}

/// A question with options, one recommended.
struct DecisionCard: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var conversationID: String
    var message: ChatMessage

    var body: some View {
        if let decision = message.decision {
            Panel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        if let model = message.author.model { ModelBadge(model: model) }
                        Text(decision.chosen == nil ? "NEEDS YOUR CHOICE" : "ANSWERED")
                            .font(Theme.ui(10, .semibold))
                            .foregroundStyle(decision.chosen == nil ? Theme.needsYou : Theme.textTertiary)
                    }
                    Text(decision.question).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
                    ForEach(Array(decision.options.enumerated()), id: \.offset) { index, option in
                        OptionButton(
                            option: option,
                            recommended: index == decision.recommended,
                            chosen: decision.chosen == index,
                            enabled: decision.chosen == nil
                        ) {
                            model.answer(message, option: index, in: project, conversation: conversationID)
                        }
                    }
                    if let reason = decision.reason, decision.chosen == nil {
                        Text("Recommended because \(reason.prefix(1).lowercased() + reason.dropFirst())")
                            .font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
        }
    }
}

private struct OptionButton: View {
    var option: Decision.Option
    var recommended: Bool
    var chosen: Bool
    var enabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(option.label).font(Theme.ui(12.5, .semibold))
                    if recommended {
                        Text("Recommended").font(Theme.ui(9.5, .semibold)).foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                }
                if !option.consequence.isEmpty {
                    Text(option.consequence).font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.leading)
                }
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(chosen ? Theme.fillStrong : Theme.fillSubtle))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(recommended && enabled ? Theme.accent.opacity(0.6) : Theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || chosen ? 1 : 0.55)
    }
}
