import AppKit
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
    @State private var attachments: [String] = []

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
                            MessageRow(model: model, project: project, conversationID: conversationID, message: message,
                                       edit: { putBack([$0]) })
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
                // The box floats on glass and the chat scrolls on under it.
                // Over the project chat's box: the threads waiting on you.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        if conversationID == Conversation.coordinatorID {
                            WaitingBar(model: model, project: project)
                        }
                        composer
                    }
                }
            }
        }
        .background(Theme.canvas)
    }

    private var composer: some View {
        Composer(draft: $draft, attachments: $attachments,
                 placeholder: running ? "Queue a message for the next turn…" : placeholder,
                 running: running,
                 send: {
                     model.send(draft, attachments: attachments, in: project, to: conversationID)
                     draft = ""
                     attachments = []
                 },
                 stop: { model.stop(conversationID, in: project) { putBack($0) } }) {
            if let current = conversation?.model {
                ModelMenu(model: model, current: current) { choice in
                    model.setModel(choice, for: conversationID, in: project)
                }
            }
        }
    }

    /// Messages taken back from the queue go back into the box, as in Claude.
    private func putBack(_ messages: [ChatMessage]) {
        guard !messages.isEmpty else { return }
        let texts = messages.map(\.text).filter { !$0.isEmpty }
        draft = (texts + (draft.isEmpty ? [] : [draft])).joined(separator: "\n\n")
        attachments = messages.flatMap(\.attachments) + attachments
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

/// The message box, as in Claude: one rounded field with attached files on
/// top, the text, and a row beneath it holding attach, dictation, the model
/// picker and the send button. Files can also be dropped on it.
struct Composer<Accessory: View>: View {
    @Binding var draft: String
    @Binding var attachments: [String]
    var placeholder: String
    var running: Bool
    var send: () -> Void
    var stop: () -> Void
    @ViewBuilder var accessory: Accessory

    @FocusState private var focused: Bool
    @State private var dropTargeted = false

    private var isEmpty: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                FlowRow(items: attachments) { path in
                    AttachmentChip(path: path) { attachments.removeAll { $0 == path } }
                }
                .padding(.bottom, 2)
            }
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
                    .focused($focused)
                    .frame(minHeight: Theme.scaled(22), maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
                    .onKeyPress(.return, phases: .down, action: handleReturn)
            }

            HStack(spacing: 2) {
                IconButton(systemImage: "paperclip", help: "Attach files", action: chooseFiles)
                IconButton(systemImage: "mic", help: "Dictate (types what you say)", action: dictate)
                accessory.padding(.leading, 4)
                Spacer(minLength: 0)
                if running {
                    RoundButton(systemImage: "stop.fill", enabled: true, help: "Stop this turn", action: stop)
                        .padding(.trailing, 6)
                }
                RoundButton(systemImage: "arrow.up", enabled: !isEmpty,
                            help: running ? "Queue for the next turn (↩)" : "Send (↩)", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .glassSurface(cornerRadius: 18)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1.5)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls.filter(\.isFileURL).map(\.path))
            return true
        } isTargeted: { dropTargeted = $0 }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }

    /// Return sends, as in Claude. Shift+Return (or Option+Return) is left to
    /// the text view, which inserts a new line. Return is also left alone while
    /// an input method is composing (Japanese, Chinese, accents), where it
    /// confirms the composed text instead.
    private func handleReturn(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return .ignored
        }
        submit()
        return .handled
    }

    private func submit() {
        guard !isEmpty else { return }
        send()
    }

    private func add(_ paths: [String]) {
        for path in paths where !attachments.contains(path) { attachments.append(path) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        add(panel.urls.map(\.path))
    }

    /// macOS dictation, typing into the box: the same as pressing the
    /// dictation key with the box focused. It needs Dictation turned on in
    /// System Settings > Keyboard, and macOS asks the first time.
    private func dictate() {
        focused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }
}

/// A small borderless icon button for the composer's bottom row.
private struct IconButton: View {
    var systemImage: String
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(Theme.ui(13, .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : Color.clear))
                .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// One attached file: its icon and name, removable before sending.
struct AttachmentChip: View {
    var path: String
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: FileIcon.image(for: path))
                .resizable()
                .frame(width: 14, height: 14)
            Text((path as NSString).lastPathComponent)
                .font(Theme.ui(11.5, .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 200, alignment: .leading)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(Theme.ui(8, .bold)).foregroundStyle(Theme.textTertiary)
                }
                .pointingHandCursor()
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fill))
        .help(path)
        .onTapGesture(count: 2) { NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") }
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
                .font(Theme.ui(12, .bold))
                .foregroundStyle(enabled ? Theme.onAccent : Theme.textTertiary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(enabled ? Theme.accent : Theme.fill))
                .contentShape(Circle())
        }
        .pointingHandCursor()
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
    var edit: (ChatMessage) -> Void = { _ in }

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
                PersonBubble(
                    message: message,
                    queued: project.queued[conversationID]?.contains(message.id) ?? false,
                    edit: { model.withdraw(message.id, in: project, conversation: conversationID) { edit($0) } },
                    remove: { model.withdraw(message.id, in: project, conversation: conversationID) }
                )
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
    /// Sent while a turn was running, and not picked up yet.
    var queued: Bool
    var edit: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 5) {
                if !message.attachments.isEmpty {
                    FlowRow(items: message.attachments) { AttachmentChip(path: $0) }
                }
                if !message.text.isEmpty {
                    MarkdownText(text: message.text)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surfaceRaised))
                        .opacity(queued ? 0.7 : 1)
                }
                if queued {
                    HStack(spacing: 10) {
                        Label("Queued for the next turn", systemImage: "clock")
                            .font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                        QuietButton(title: "Edit", help: "Take it back into the box", action: edit)
                        QuietButton(title: "Remove", help: "Don't send it", action: remove)
                    }
                }
            }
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
                Text(thread?.title ?? title).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                StatusLabel(state: project.threadState(threadID))
                if let model = thread?.model { ModelBadge(model: model, compact: true) }
                if let pullRequest = thread?.pullRequests.last { PullRequestBadge(pullRequest: pullRequest) }
                Image(systemName: "chevron.right").font(Theme.ui(9, .bold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 0.5))
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
        .help("Open this thread")
    }
}

/// A small text button in the app's own grey, not the system's link blue.
private struct QuietButton: View {
    var title: String
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .underline(hovering)
                .font(Theme.ui(10.5, .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(help)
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
        .pointingHandCursor()
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || chosen ? 1 : 0.55)
    }
}
