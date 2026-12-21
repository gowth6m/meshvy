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
                     stop: { model.stop(conversationID, in: project) })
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

/// The message box.
struct Composer: View {
    @Binding var draft: String
    var placeholder: String
    var running: Bool
    var send: () -> Void
    var stop: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(placeholder)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft)
                    .font(Theme.ui(13))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 36, maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairlineStrong, lineWidth: 0.5))

            if running {
                Button(action: stop) {
                    Image(systemName: "stop.fill").frame(width: 30, height: 30)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.danger)
                .help("Stop this turn")
            }
            Button(action: send) {
                Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).frame(width: 30, height: 30)
                    .background(Circle().fill(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.fill : Theme.accent))
                    .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Send (⌘↩)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.chrome)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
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
