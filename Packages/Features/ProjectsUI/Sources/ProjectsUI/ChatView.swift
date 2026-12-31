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

    /// `-openconvoy.snapshotDraft "/"` starts the box with text, for snapshots.
    @State private var draft = UserDefaults.standard.string(forKey: "openconvoy.snapshotDraft") ?? ""
    @State private var attachments: [String] = []
    /// Whether the end of the chat is on screen. New messages only pull the
    /// chat down when it is; otherwise they wait behind a pill.
    @State private var atBottom = true
    @State private var unseen = 0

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
                        let messages = BenchSwitch.isOff("messages") ? [] : conversation?.messages ?? []
                        let named = Self.namesModel(messages)
                        ForEach(messages) { message in
                            MessageRow(model: model, project: project, conversationID: conversationID, message: message,
                                       showsModel: named.contains(message.id),
                                       edit: { putBack([$0]) })
                                .id(message.id)
                        }
                        ActivityLine(activity: project.activities[conversationID],
                                     progress: project.progress[conversationID], running: running)
                        Color.clear.frame(height: 1)
                            .id("bottom")
                            .onAppear { atBottom = true; unseen = 0 }
                            .onDisappear { atBottom = false }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: conversation?.messages.count ?? 0) { old, new in
                    // The person's own message always brings them down.
                    if atBottom || conversation?.messages.last?.author.kind == .person {
                        scrollDown(proxy)
                    } else if new > old {
                        unseen += new - old
                    }
                }
                .onChange(of: running) { _, _ in if atBottom { scrollDown(proxy) } }
                .onChange(of: conversationID) { _, _ in
                    unseen = 0
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                // The box floats on glass and the chat scrolls on under it.
                // Over the box: a pill for messages that arrived while the
                // person read further up.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        if unseen > 0 {
                            NewMessagesPill(count: unseen) { scrollDown(proxy) }
                                .padding(.bottom, 8)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                        if !slashCommands.isEmpty {
                            SlashCommandMenu(commands: slashCommands, pick: pick)
                                .padding(.bottom, 2)
                        }
                        if !BenchSwitch.isOff("composer") { composer }
                    }
                    .animation(.easeOut(duration: 0.15), value: unseen > 0)
                }
            }
        }
        .background(Theme.canvas)
    }

    private var composer: some View {
        Composer(draft: $draft, attachments: $attachments,
                 placeholder: running ? "Queue a message for the next turn…" : placeholder,
                 running: running,
                 send: submit,
                 stop: { model.stop(conversationID, in: project) { putBack($0) } }) {
            if let conversation {
                let current = conversation.model
                ModelMenu(model: model, current: current, onEffort: { effort in
                    model.setModel(current.with(effort: effort), for: conversationID, in: project)
                }) { choice in
                    // The effort carries over to a model that takes one.
                    model.setModel(choice.with(effort: choice.supportsEffort ? current.effort : nil),
                                   for: conversationID, in: project)
                }
                PermissionMenu(current: conversation.permissionMode,
                               project: project.state.settings.permissionMode,
                               isThread: !conversation.isCoordinator,
                               runtime: conversation.model.runtime) { mode in
                    model.setPermissionMode(mode, for: conversationID, in: project)
                }
            }
            // Stashing is /stash; the button only shows to get a stashed
            // message back.
            if !PromptStash.shared.items.isEmpty {
                StashMenu(canStash: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty,
                          stash: stashDraft,
                          restore: restore)
            }
        }
    }

    private var isCoordinator: Bool { conversationID == Conversation.coordinatorID }

    /// The agent messages that name their model: the first one, and each one
    /// whose model differs from the last named. The rest leave it out, so a
    /// chat with one model doesn't repeat it on every message.
    static func namesModel(_ messages: [ChatMessage]) -> Set<String> {
        var named: Set<String> = []
        var last: ModelChoice?
        for message in messages where message.kind == .text && message.author.kind != .person {
            guard let model = message.author.model?.with(effort: nil) else { continue }
            if model != last { named.insert(message.id) }
            last = model
        }
        return named
    }

    /// Commands matching the draft, while it is a slash and one word.
    private var slashCommands: [ComposerCommand] {
        ComposerCommand.suggestions(for: draft, inCoordinator: isCoordinator)
    }

    /// Return or the send button: runs a slash command, completes a partly
    /// typed one, or sends the message.
    private func submit() {
        if let parsed = ComposerCommand.parse(draft) {
            guard parsed.command.isAvailable(inCoordinator: isCoordinator) else {
                model.lastError = "Only a thread can be forked. Open the thread, then type /fork."
                return
            }
            run(parsed.command, argument: parsed.argument)
        } else if let first = slashCommands.first {
            pick(first)
        } else {
            model.send(draft, attachments: attachments, in: project, to: conversationID)
            draft = ""
            attachments = []
        }
    }

    /// A command picked from the menu: one that takes words is completed in
    /// the box, the rest run at once.
    private func pick(_ command: ComposerCommand) {
        switch command {
        case .fork, .effort: draft = "/\(command.rawValue) "
        case .compact, .stash: run(command, argument: "")
        }
    }

    private func run(_ command: ComposerCommand, argument: String) {
        switch command {
        case .fork:
            model.fork(conversationID, message: argument, in: project)
            draft = ""
        case .compact:
            model.compact(conversationID, in: project)
            draft = ""
        case .stash:
            // "/stash some words" stashes the words; "/stash" alone has
            // nothing to put aside but the attachments.
            PromptStash.shared.add(argument, attachments: attachments)
            draft = ""
            attachments = []
        case .effort:
            guard let current = conversation?.model else { return }
            guard let effort = Effort.parse(argument) else {
                model.lastError = "Effort is low, medium, high, max or default."
                return
            }
            guard current.supportsEffort else {
                model.lastError = "\(ModelBadge.name(current)) on \(current.runtime == .api ? current.provider.displayName : current.runtime.displayName) has no effort setting."
                return
            }
            model.setModel(current.with(effort: effort), for: conversationID, in: project)
            draft = ""
        }
    }

    private func stashDraft() {
        PromptStash.shared.add(draft, attachments: attachments)
        draft = ""
        attachments = []
    }

    /// A stashed message back in the box, after anything already there.
    private func restore(_ item: StashedPrompt) {
        draft = ([draft, item.text].filter { !$0.isEmpty }).joined(separator: "\n\n")
        attachments += item.attachments.filter { !attachments.contains($0) }
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        unseen = 0
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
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
    /// How much the controls row shows, and what it has learned: the width
    /// each density took when shown, and the room the row has.
    @State private var density: ComposerDensity = .regular
    @State private var widths: [ComposerDensity: CGFloat] = [:]
    @State private var room: CGFloat = 0
    /// Density changes since the room last changed: a guard so a width that
    /// never settles can't keep the row switching (and laying out) forever.
    @State private var switches = 0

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
                // The controls drop their words when the row is narrow, so
                // a narrow thread column never pushes the chat past its
                // edges. Not ViewThatFits: three copies of the controls,
                // each measured on every layout pass, were ~90% of the time
                // a window resize or divider drag took (`--resize-bench`).
                // One copy is shown, at the fullest density that fits.
                // A view per density (.id), so each width reported is
                // known to be that density's, never a stale one's.
                let shown = density
                HStack(spacing: 2) { accessory }
                    .environment(\.composerDensity, shown)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        measured(width, at: shown)
                    }
                    .id(shown)
                    // minWidth 0: the slot can be narrower than the controls
                    // (which then get a denser look), never wider than its row.
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        room = width
                        switches = 0
                        refit()
                    }
                    .padding(.leading, 4)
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

    /// The controls took `width` at `density`. A new width at the same
    /// density means their content changed (another model, another text
    /// size), so what the other densities took is no longer known.
    private func measured(_ width: CGFloat, at shown: ComposerDensity) {
        guard shown == density else { return }
        if let known = widths[shown], abs(known - width) > 0.5 {
            // Keep the denser widths: they only shrink less than this one
            // did, so trying them again costs at most one extra look.
            widths = [shown: width]
        } else {
            widths[shown] = width
        }
        refit()
    }

    /// The fullest density that fits the room: one not measured yet is
    /// tried, and moved past once it turns out too wide.
    private func refit() {
        guard room > 0 else { return }
        var choice = ComposerDensity.tight
        for candidate in [ComposerDensity.regular, .compact, .tight] {
            guard let width = widths[candidate] else { choice = candidate; break }
            if width <= room + 0.5 { choice = candidate; break }
        }
        guard choice != density, switches < 4 else { return }
        switches += 1
        density = choice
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
    var showsModel = true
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
            ErrorRow(message: message, canRetry: canRetry) {
                model.retry(conversationID, in: project)
            }
        case .turnLog:
            TurnLogRow(message: message) {
                model.showChanges(of: conversationID, in: project, scope: .turn, turn: message.id)
            }
        case .compacted:
            CompactedRow(message: message)
        case .modelSwitch:
            ModelSwitchRow(message: message)
        case .text:
            if message.author.kind == .person {
                let queued = project.queued[conversationID]?.contains(message.id) ?? false
                PersonBubble(
                    message: message,
                    queued: queued,
                    canResend: !project.busy.contains(conversationID),
                    filesCanGoBack: project.conversation(conversationID)?.checkpoint(for: message.id)?.hasFiles ?? false,
                    resend: { text, rollBack in
                        model.editAndResend(message.id, text: text, rollBackFiles: rollBack,
                                            in: project, conversation: conversationID)
                    },
                    edit: {
                        if queued {
                            model.withdraw(message.id, in: project, conversation: conversationID) { edit($0) }
                        } else {
                            edit(message)
                        }
                    },
                    remove: { model.withdraw(message.id, in: project, conversation: conversationID) }
                )
            } else if message.author.kind == .system {
                Text(message.text).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
            } else {
                AgentMessage(message: message, showsModel: showsModel)
            }
        }
    }

    /// Only the newest error offers Retry, and only while the engine still
    /// holds the turn that failed.
    private var canRetry: Bool {
        guard project.retryable.contains(conversationID),
              let conversation = project.conversation(conversationID) else { return false }
        return conversation.messages.last(where: { $0.kind == .error })?.id == message.id
    }
}

/// A turn that stopped: what went wrong, and Retry while the turn is kept.
private struct ErrorRow: View {
    var message: ChatMessage
    var canRetry: Bool
    var retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(Theme.ui(11.5))
            Text(message.text).font(Theme.ui(12)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            CopyButton(text: message.text)
            if canRetry {
                Button(action: retry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(Theme.ui(11, .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Theme.fill))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textPrimary)
                .pointingHandCursor()
                .help("Run this turn again")
            }
        }
        .foregroundStyle(Theme.danger)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.danger.opacity(0.07)))
    }
}

/// "+48 −6 · 3 files  Review" under a turn that changed files: opens its diff.
private struct TurnChangesButton: View {
    var stat: DiffStat
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus.forwardslash.minus").font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                DiffStatLabel(stat: stat)
                Text("Review changes").font(Theme.ui(11.5, .medium))
                    .foregroundStyle(hovering ? Theme.accent : Theme.textSecondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : Theme.fillSubtle))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.hairline, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help("See what this turn changed and comment on any line")
    }
}

/// What a turn did with its tools, folded to one line ("Ran 3 commands,
/// edited 2 files · 48s") and opened to each step, as in Claude and Codex.
private struct TurnLogRow: View {
    var message: ChatMessage
    /// Opens the diff of what this turn changed.
    var openChanges: () -> Void = {}
    /// Folded at first. `-openconvoy.expandTurnLogs YES` opens them, for snapshots.
    @State private var expanded = UserDefaults.standard.bool(forKey: "openconvoy.expandTurnLogs")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(Theme.ui(8.5, .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(message.text).font(Theme.ui(11.5, .medium))
                    if let duration = message.duration {
                        Text("· \(TurnLogRow.format(duration))").font(Theme.ui(11.5))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .foregroundStyle(Theme.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(expanded ? "Hide steps" : "Show each step")
            if let changes = message.changes {
                TurnChangesButton(stat: changes.stat, action: openChanges)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(message.steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: Self.icon(step.group))
                                .font(Theme.ui(10)).foregroundStyle(Theme.textTertiary)
                                .frame(width: Theme.scaled(14))
                            Text(ActivityLine.verb(step.name)).font(Theme.ui(11.5, .medium))
                                .foregroundStyle(Theme.textSecondary)
                            if !step.summary.isEmpty {
                                Text(step.summary).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(.leading, 6)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.hairline).frame(width: 1).offset(x: 1)
                }
                .transition(.opacity)
            }
        }
    }

    static func icon(_ group: TurnStep.Group) -> String {
        switch group {
        case .command: return "terminal"
        case .edit: return "pencil"
        case .read: return "doc.text"
        case .search: return "magnifyingglass"
        case .web: return "globe"
        case .other: return "wrench.and.screwdriver"
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(1, total))s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \(total % 3600 / 60)m"
    }
}

/// "Switched from Opus to GPT-6.2": a quiet line, with the handoff summary
/// the new model was given folded under it once its first turn has run.
private struct ModelSwitchRow: View {
    var message: ChatMessage
    @State private var expanded = UserDefaults.standard.bool(forKey: "openconvoy.expandTurnLogs")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.triangle.swap")
                    .font(Theme.ui(10)).foregroundStyle(Theme.textTertiary)
                Text(message.text).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if message.detail != nil {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? "Hide summary" : "Show summary").font(Theme.ui(11, .medium))
                            Image(systemName: "chevron.right")
                                .font(Theme.ui(8, .bold))
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("What the new model was told about this conversation")
                }
            }
            if expanded, let detail = message.detail {
                Text(detail)
                    .font(Theme.mono(11)).foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Theme.hairline).frame(width: 1)
                    }
                    .transition(.opacity)
            }
        }
    }
}

/// Shown over the message box when replies arrive while the person reads
/// further up.
private struct NewMessagesPill: View {
    var count: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(count == 1 ? "1 new message" : "\(count) new messages")
                Image(systemName: "arrow.down")
            }
            .font(Theme.ui(11.5, .medium))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassSurface(in: Capsule(), prominence: .thick, interactive: true)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("Jump to the newest message")
    }
}

private struct PersonBubble: View {
    var message: ChatMessage
    /// Sent while a turn was running, and not picked up yet.
    var queued: Bool
    /// No turn is running, so the message can be edited and sent again.
    var canResend: Bool = true
    /// The turn it started has a snapshot of the thread's files.
    var filesCanGoBack: Bool = false
    /// Sends the edited text in place of this message: (text, roll back files).
    var resend: (String, Bool) -> Void = { _, _ in }
    var edit: () -> Void
    var remove: () -> Void

    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @State private var rollBack = true

    var body: some View {
        HStack {
            Spacer(minLength: editing ? 24 : 80)
            VStack(alignment: .trailing, spacing: 5) {
                if !message.attachments.isEmpty {
                    FlowRow(items: message.attachments) { AttachmentChip(path: $0) }
                }
                if editing {
                    EditInPlace(draft: $draft, rollBack: $rollBack, filesCanGoBack: filesCanGoBack,
                                canSend: canResend,
                                cancel: { editing = false },
                                send: {
                                    resend(draft, filesCanGoBack && rollBack)
                                    editing = false
                                })
                } else if !message.text.isEmpty {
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
                } else if !message.text.isEmpty {
                    // Room is kept, so the chat doesn't shift under the pointer.
                    HStack(spacing: 2) {
                        Text(message.at.shortTime).font(Theme.ui(10)).foregroundStyle(Theme.textTertiary)
                            .padding(.trailing, 4)
                        CopyButton(text: message.text)
                        Button {
                            draft = message.text
                            rollBack = true
                            editing = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(Theme.ui(10.5, .medium))
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HoverFillStyle())
                        .pointingHandCursor()
                        .help(filesCanGoBack
                              ? "Edit and send again from here, putting the files back as they were"
                              : "Edit and send again from here")
                    }
                    .opacity(hovering && !editing ? 1 : 0)
                }
            }
        }
        .onHover { hovering = $0 }
        .onAppear {
            // `-openconvoy.editMessage <id>` opens that message for editing, for snapshots.
            if !queued, UserDefaults.standard.string(forKey: "openconvoy.editMessage") == message.id {
                draft = message.text
                editing = true
            }
        }
    }
}

/// A sent message being edited where it stands. Sending takes the chat
/// back to just before it, and, when the thread kept a checkpoint, the
/// files too.
private struct EditInPlace: View {
    @Binding var draft: String
    @Binding var rollBack: Bool
    var filesCanGoBack: Bool
    var canSend: Bool
    var cancel: () -> Void
    var send: () -> Void
    @FocusState private var focused: Bool

    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $draft)
                .font(Theme.ui(13))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($focused)
                .frame(minHeight: Theme.scaled(44), maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surfaceRaised))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.accent.opacity(0.55), lineWidth: 1))
                .onKeyPress(.escape) { cancel(); return .handled }
            if filesCanGoBack {
                Toggle(isOn: $rollBack) {
                    Text("Put the files back as they were before this message")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
                .help("Undo the changes the thread made to its files after this message, including commits it hasn't pushed")
            }
            Text(canSend ? "Messages after this one will be removed." : "Stop the turn to send this.")
                .font(Theme.ui(10.5))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                QuietButton(title: "Cancel", help: "Keep the message as it was", action: cancel)
                Button("Send", action: send)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)
                    .pointingHandCursor()
                    .disabled(!canSend || empty)
            }
        }
        // As wide as the bubble may grow, so it never runs past a narrow
        // panel's edge.
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onAppear { focused = true }
    }
}

private struct AgentMessage: View {
    var message: ChatMessage
    /// Whether to name the model above the text. Off while the model is the
    /// same as on the message before.
    var showsModel = true
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsModel, let model = message.author.model {
                HStack(spacing: 6) {
                    ModelBadge(model: model)
                    Spacer()
                    hoverTools
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                }
            }
            MarkdownText(text: message.text)
                .overlay(alignment: .topTrailing) {
                    if !showsModel || message.author.model == nil {
                        // The backing hides the text under the tools, so it
                        // fades with them and never covers a word otherwise.
                        hoverTools
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.canvas))
                            .offset(y: -4)
                            .opacity(hovering ? 1 : 0)
                            .allowsHitTesting(hovering)
                    }
                }
        }
        .onHover { hovering = $0 }
    }

    /// Copy and the time, shown while the pointer is over the message.
    private var hoverTools: some View {
        HStack(spacing: 6) {
            CopyButton(text: message.text)
            Text(message.at.shortTime).font(Theme.ui(10)).foregroundStyle(Theme.textTertiary)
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
        let sender = (message.author.threadID ?? message.threadID).flatMap { project.conversation($0) }
        let from: String = {
            if message.author.kind == .coordinator { return "Coordinator" }
            return sender?.title ?? "Thread"
        }()
        // Between a thread and its delegate, notes go to the thread, not the
        // coordinator.
        let to: String = {
            if message.author.kind == .coordinator { return "thread" }
            if sender?.isDelegate == true { return "thread" }
            if message.author.kind == .thread, message.author.threadID != nil, message.threadID == nil { return "delegate" }
            return "coordinator"
        }()
        VStack(alignment: .leading, spacing: 3) {
            Text("\(from) → \(to)")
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
                        Text(Self.status(decision))
                            .font(Theme.ui(10, .semibold))
                            .foregroundStyle(decision.chosen == nil ? Theme.needsYou : Theme.textTertiary)
                    }
                    Text(decision.question).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
                    if let approval = decision.approval {
                        ApprovalDetail(approval: approval)
                        if approval.expired {
                            Text("The turn ended before this was answered, so it didn't run.")
                                .font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    if let plan = decision.plan {
                        PlanBody(plan: plan, folded: decision.chosen != nil)
                    }
                    ForEach(Array(decision.options.enumerated()), id: \.offset) { index, option in
                        OptionButton(
                            option: option,
                            recommended: index == decision.recommended,
                            chosen: decision.chosen == index && decision.approval?.expired != true,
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

    /// One word for every open card, whatever it asks: the question says
    /// what kind of answer it needs.
    static func status(_ decision: Decision) -> String {
        if decision.approval?.expired == true { return "EXPIRED" }
        if decision.chosen == nil { return "NEEDS YOU" }
        guard decision.isPlan else { return "ANSWERED" }
        return decision.chosen == 0 ? "APPROVED" : "CHANGES ASKED"
    }
}

/// The plan a thread put on its card, in Markdown. Once answered it folds,
/// with a button to read it again.
private struct PlanBody: View {
    var plan: String
    var folded: Bool
    @State private var open = false

    var body: some View {
        if folded && !open {
            Button {
                open = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").font(Theme.ui(9, .semibold))
                    Text("Show the plan").font(Theme.ui(11.5))
                }
                .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
        } else {
            MarkdownText(text: plan)
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 0.5))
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
