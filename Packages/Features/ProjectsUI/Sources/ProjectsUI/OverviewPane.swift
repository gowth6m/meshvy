import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Beside the project chat: the Threads and Context tabs, or the one thread
/// you opened.
struct OverviewPane: View {
    var model: ProjectsModel
    var project: ProjectHandle

    var body: some View {
        VStack(spacing: 0) {
            // In the title bar, beside the project header: the tabs stay put
            // while a thread is open, with the thread's own row under them.
            PanelHeader(model: model, project: project)
            Divider().overlay(Theme.hairline)
            if let id = model.openThreadID, project.conversation(id) != nil {
                ThreadView(model: model, project: project, threadID: id)
            } else {
                switch model.panelTab {
                case .threads: ThreadsTab(model: model, project: project)
                case .context: ContextTab(project: project)
                }
                UsageFooter(project: project)
            }
        }
        .background(Theme.chrome)
    }
}

/// Threads · Context · + on the left, expand and close on the right.
private struct PanelHeader: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Environment(\.titlebarInset) private var titlebarInset

    var body: some View {
        let threadOpen = model.openThreadID != nil
        HStack(spacing: 4) {
            PanelTabButton(title: "Threads", icon: "list.bullet.rectangle",
                           selected: model.panelTab == .threads || threadOpen) {
                model.openThreadID = nil
                model.panelTab = .threads
            }
            PanelTabButton(title: "Context", icon: "book", selected: model.panelTab == .context && !threadOpen) {
                model.openThreadID = nil
                model.panelTab = .context
            }
            PanelIconButton(systemName: "plus", help: AppShortcut.newThread.help("Start a thread")) {
                model.startingThread = true
            }
            .popover(isPresented: Binding(get: { model.startingThread }, set: { model.startingThread = $0 }),
                     arrowEdge: .bottom) {
                NewThreadPopover(model: model, project: project) { model.startingThread = false }
            }
                .padding(.leading, 2)
            Spacer(minLength: 8)
            PanelControls(model: model)
        }
        .padding(.horizontal, 10)
        // With the chat hidden, the panel's header is the one by the traffic lights.
        .padding(.leading, model.panelLayout == .expanded ? titlebarInset : 0)
        .frame(height: WindowChrome.barHeight)
        .background(WindowDragArea())
        .background(Theme.chrome)
    }
}

/// One pill in the panel's tab bar: an icon and a name, filled when chosen.
private struct PanelTabButton: View {
    var title: String
    var icon: String
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(Theme.ui(12, .medium))
                Text(title).font(Theme.ui(12.5, selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? Theme.fillStrong : hovering ? Theme.fill : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(selected ? Theme.hairlineStrong : .clear, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A borderless square icon button with a hover fill.
struct PanelIconButton: View {
    var systemName: String
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Theme.ui(13, .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Expand the panel over the chat, or close it.
struct PanelControls: View {
    var model: ProjectsModel

    var body: some View {
        HStack(spacing: 2) {
            let expanded = model.panelLayout == .expanded
            PanelIconButton(
                systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                help: expanded ? "Show the project chat beside it" : "Expand over the chat"
            ) {
                withAnimation(.easeOut(duration: 0.18)) { model.panelLayout = expanded ? .split : .expanded }
            }
            PanelIconButton(systemName: "sidebar.right", help: AppShortcut.togglePanel.help("Close panel")) {
                withAnimation(.easeOut(duration: 0.18)) { model.panelLayout = .hidden }
            }
        }
    }
}

/// The + popover: say what a new thread should do, and it starts on the
/// project's thread model with that as your first message.
private struct NewThreadPopover: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var done: () -> Void
    @State private var task = ""
    @State private var planFirst: Bool?
    @FocusState private var focused: Bool

    private var empty: Bool { task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var plans: Binding<Bool> {
        Binding(get: { planFirst ?? project.state.settings.planFirst }, set: { planFirst = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New thread").font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary)
            TextField("What should this thread do? Or paste a Linear or Jira issue link.", text: $task, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.ui(13))
                .lineLimit(3...8)
                .focused($focused)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 0.5))
                .onSubmit(start)
            Toggle(isOn: plans) {
                Text("Plan first: approve a plan before it changes anything")
                    .font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
            }
            .toggleStyle(.checkbox)
            .pointingHandCursor()
            HStack(spacing: 6) {
                Text("Runs on").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                ModelBadge(model: project.state.settings.threadModel, compact: true)
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction).pointingHandCursor()
                Button("Start thread", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(empty)
                    .pointingHandCursor()
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { focused = true }
    }

    private func start() {
        guard !empty else { return }
        model.startThread(task, planFirst: plans.wrappedValue, in: project)
        done()
    }
}

/// Search, the artifacts threads made, then every open thread grouped by
/// what it wants from you, with resolved ones folded away.
private struct ThreadsTab: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @State private var query = ""
    @State private var stateFilter: ThreadState?
    @State private var modelFilter: String?
    @State private var showArtifacts = true
    @State private var showResolved = false

    private var filtering: Bool { !query.isEmpty || stateFilter != nil || modelFilter != nil }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if project.state.threads.isEmpty {
                        Text("Threads you or the coordinator start show up here, grouped by whether they need you.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // What waits on you comes first; artifacts sit under it
                    // as a compact row, then the rest of the threads.
                    let groups = filteredGroups
                    let open = groups.filter { $0.state != .resolved }
                    ForEach(open.filter { $0.state == .waitingOnYou }, id: \.state) { group in
                        groupView(group)
                    }
                    if !filtering {
                        ArtifactsSection(model: model, project: project, expanded: $showArtifacts)
                    }
                    ForEach(open.filter { $0.state != .waitingOnYou }, id: \.state) { group in
                        groupView(group)
                    }
                    if let resolved = groups.first(where: { $0.state == .resolved }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Button {
                                withAnimation(.easeOut(duration: 0.15)) { showResolved.toggle() }
                            } label: {
                                HStack(spacing: 5) {
                                    Text("Resolved · \(resolved.threads.count)")
                                    Image(systemName: "chevron.right")
                                        .font(Theme.ui(9, .semibold))
                                        .rotationEffect(.degrees(showResolved || filtering ? 90 : 0))
                                }
                                .font(Theme.ui(12.5, .medium))
                                .foregroundStyle(Theme.textSecondary)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                            .padding(.bottom, 4)
                            if showResolved || filtering {
                                ForEach(resolved.threads) { thread in
                                    ThreadRow(model: model, project: project, thread: thread)
                                }
                            }
                        }
                    }
                    if filtering && groups.isEmpty {
                        Text("No threads match.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func groupView(_ group: (state: ThreadState, threads: [Conversation])) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(title: group.state.title, count: group.threads.count)
            ForEach(group.threads) { thread in
                ThreadRow(model: model, project: project, thread: thread)
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                TextField("Search threads", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(12.5))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("Clear")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fill))
            filterMenu
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private var filterMenu: some View {
        let models = Dictionary(grouping: project.state.threads, by: { $0.model.spec })
            .compactMap { $0.value.first?.model }
            .sorted { ModelBadge.name($0) < ModelBadge.name($1) }
        return Menu {
            Picker("Status", selection: $stateFilter) {
                Text("Any status").tag(ThreadState?.none)
                ForEach(ThreadState.allCases, id: \.self) { state in
                    Text(state.title).tag(ThreadState?.some(state))
                }
            }
            .pickerStyle(.inline)
            if models.count > 1 {
                Picker("Model", selection: $modelFilter) {
                    Text("Any model").tag(String?.none)
                    ForEach(models, id: \.spec) { choice in
                        Text(ModelBadge.name(choice)).tag(String?.some(choice.spec))
                    }
                }
                .pickerStyle(.inline)
            }
            if stateFilter != nil || modelFilter != nil {
                Divider()
                Button("Clear Filters") {
                    stateFilter = nil
                    modelFilter = nil
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(Theme.ui(13, .medium))
                .foregroundStyle(stateFilter != nil || modelFilter != nil ? Theme.accent : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHandCursor()
        .help("Filter threads")
    }

    /// The Overview's groups, narrowed by the search and filters.
    private var filteredGroups: [(state: ThreadState, threads: [Conversation])] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return project.groups.compactMap { group in
            if let stateFilter, group.state != stateFilter { return nil }
            let threads = group.threads.filter { thread in
                if let modelFilter, thread.model.spec != modelFilter { return false }
                guard !words.isEmpty else { return true }
                let issue: [String] = thread.issue.map { ["\($0.key) \($0.title)"] } ?? []
                let haystack = ([thread.title, ModelBadge.name(thread.model)] + issue
                    + thread.pullRequests.map { "\($0.reference) \($0.title)" }
                    + thread.messages.suffix(20).map(\.text)).joined(separator: "\n").lowercased()
                return words.allSatisfy { haystack.contains($0) }
            }
            return threads.isEmpty ? nil : (group.state, threads)
        }
    }
}

/// A small grey section heading with a count.
struct SectionLabel: View {
    var title: String
    var count: Int?

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            if let count { Text("\(count)").foregroundStyle(Theme.textTertiary) }
        }
        .font(Theme.ui(12, .medium))
        .foregroundStyle(Theme.textSecondary)
        .padding(.bottom, 4)
    }
}

private struct ThreadRow: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var thread: Conversation
    @State private var hovering = false

    var body: some View {
        Button {
            model.openThreadID = thread.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    StatusIcon(state: project.threadState(thread.id))
                    Text(thread.title).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(thread.lastActivity.shortAge).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                        .help(thread.lastActivity.shortTime)
                }
                HStack(spacing: 6) {
                    ModelBadge(model: thread.model, compact: true)
                    if let pullRequest = thread.pullRequests.last {
                        PullRequestBadge(pullRequest: pullRequest)
                    }
                    if let last = thread.messages.last(where: { $0.author.kind != .person && $0.kind != .turnLog }) {
                        Text(Markdown.plain(last.text)).font(Theme.ui(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                .padding(.leading, Theme.scaled(20))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, -8)
        .contextMenu {
            Button(thread.resolvedAt == nil ? "Resolve" : "Reopen") {
                model.setResolved(thread.id, thread.resolvedAt == nil, in: project)
            }
            if let folder = thread.folder {
                Button("Copy Folder Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(folder, forType: .string)
                }
            }
        }
    }
}

private struct UsageFooter: View {
    var project: ProjectHandle

    var body: some View {
        let usage = project.usage
        Button {
            NotificationCenter.default.post(name: .meshvyProjectSettings, object: ProjectSettingsTab.usage.rawValue)
        } label: {
            HStack {
                Image(systemName: "gauge.with.dots.needle.33percent")
                Text("\(Self.tokens(usage.total)) tokens · \(Self.tokens(usage.inputTokens)) in · \(Self.tokens(usage.outputTokens)) out")
                Spacer()
                Text("Usage").underline()
            }
            .font(Theme.ui(10.5))
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("Open this project's usage")
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1000 { return String(format: "%.1fk", Double(count) / 1000) }
        return "\(count)"
    }
}

/// One thread: its header, checklist and chat.
struct ThreadView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var threadID: String

    var body: some View {
        if let thread = project.conversation(threadID) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        model.openThreadID = nil
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .pointingHandCursor()
                    .buttonStyle(.borderless)
                    .help("All threads")
                    Text(thread.title).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    StatusLabel(state: project.threadState(threadID))
                    if let parentID = thread.parentID {
                        // A delegate: one click back to the thread it works for.
                        Button {
                            model.openThreadID = parentID
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.turn.up.left").font(Theme.ui(9.5, .semibold))
                                Text("Delegate of \(project.conversation(parentID)?.title ?? "a thread")")
                                    .font(Theme.ui(11, .medium)).lineLimit(1)
                            }
                            .foregroundStyle(Theme.textSecondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help("Open the thread that delegated this")
                    }
                    if let issue = thread.issue {
                        IssueChip(issue: issue)
                    }
                    if thread.planning {
                        PlanModeChip { model.setPlanning(false, for: threadID, in: project) }
                    }
                    Spacer()
                    TerminalToggle(project: project, thread: thread)
                    if thread.folder != nil {
                        PanelIconButton(systemName: "plus.forwardslash.minus", help: "Review changes") {
                            model.showChanges(of: threadID, in: project)
                        }
                    }
                    Menu {
                        Button(thread.resolvedAt == nil ? "Resolve Thread" : "Reopen Thread") {
                            model.setResolved(threadID, thread.resolvedAt == nil, in: project)
                        }
                        Button(thread.planning ? "Turn Plan Mode Off" : "Turn Plan Mode On") {
                            model.setPlanning(!thread.planning, for: threadID, in: project)
                        }
                        if let folder = thread.folder {
                            Button("Reveal Folder in Finder") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .pointingHandCursor()
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Thread menu")
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(Theme.chrome)
                Divider().overlay(Theme.hairline)

                ThreadActionsBar(model: model, project: project, threadID: threadID)
                if let checklist = thread.checklist {
                    ChecklistView(text: checklist, threadTitle: thread.title)
                        .id(threadID)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }
                if !thread.pullRequests.isEmpty {
                    PullRequestsPanel(model: model, project: project, threadID: threadID, pullRequests: thread.pullRequests)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }
                ThreadTerminalSplit(project: project, thread: thread) {
                    ChatView(model: model, project: project, conversationID: threadID, placeholder: "Write to this thread…")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .meshvyToggleTerminal)) { _ in
                withAnimation(.easeOut(duration: 0.16)) { ThreadTerminals.shared.toggle(project: project.id, thread: threadID) }
            }
        }
    }
}

/// Shown in a thread's header while it is in plan mode. Clicking it turns
/// plan mode off, which approves a plan that is waiting.
private struct PlanModeChip: View {
    var turnOff: () -> Void

    var body: some View {
        Button(action: turnOff) {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet.clipboard")
                Text("Plan mode")
            }
            .font(Theme.ui(10.5, .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.accent.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("This thread posts a plan for you to approve before it changes anything. Click to turn plan mode off and let it go ahead.")
    }
}

/// The pull requests a thread opened, each with its state, its checks, and
/// the person's Merge button.
struct PullRequestsPanel: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var threadID: String
    var pullRequests: [PullRequest]

    var body: some View {
        Panel(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(pullRequests) { pullRequest in
                    PullRequestRow(pullRequest: pullRequest,
                                   merging: model.merging.contains(pullRequest.url),
                                   watching: project.state.settings.watchPullRequests,
                                   merge: { model.mergePullRequest(pullRequest, in: threadID, project: project) },
                                   viewDiff: { model.showChanges(of: threadID, in: project, scope: .branch) })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: threadID) {
            model.refreshPullRequests(in: threadID, project: project)
        }
    }
}

struct PullRequestRow: View {
    var pullRequest: PullRequest
    var merging: Bool
    /// PR Watch is on: the thread wakes on failed checks and reviews.
    var watching: Bool = false
    var merge: () -> Void
    /// Opens the branch's diff in Meshvy, to comment on before merging.
    var viewDiff: (() -> Void)? = nil
    @State private var confirmingMerge = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(pullRequest.reference).font(Theme.ui(12, .semibold)).foregroundStyle(Theme.textPrimary)
                    Text(pullRequest.title).font(Theme.ui(12)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    // The state is a label, never a button.
                    PullRequestStateLabel(state: pullRequest.state)
                    if pullRequest.isOpen {
                        HStack(spacing: 4) {
                            Circle().fill(Self.color(pullRequest.checks)).frame(width: 6, height: 6)
                            Text(pullRequest.checks.title).lineLimit(1)
                        }
                        .fixedSize()
                    }
                    Text("\(pullRequest.branch) → \(pullRequest.base)")
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Theme.textTertiary)
                        .layoutPriority(-1)
                    if watching && pullRequest.isOpen {
                        Image(systemName: "eye")
                            .font(Theme.ui(9.5))
                            .foregroundStyle(Theme.textTertiary)
                            .help("PR Watch is on: this thread wakes when checks fail or a review comes in")
                    }
                }
                .font(Theme.ui(10.5))
                .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            if let viewDiff {
                PanelIconButton(systemName: "plus.forwardslash.minus", help: "Review the diff and comment", action: viewDiff)
            }
            if let url = URL(string: pullRequest.url) {
                PanelIconButton(systemName: "arrow.up.right.square", help: "Open on \(pullRequest.host.displayName)") {
                    NSWorkspace.shared.open(url)
                }
            }
            if pullRequest.isOpen {
                if merging {
                    ProgressView().controlSize(.small)
                } else {
                    // Merging can't be undone: it looks like the one action
                    // here, and it asks first.
                    Button("Merge…") { confirmingMerge = true }
                        .buttonStyle(.borderedProminent)
                        .tint(pullRequest.checks == .failing ? Theme.danger : Theme.accent)
                        .controlSize(.small)
                        .pointingHandCursor()
                        .disabled(pullRequest.state == .draft)
                        .help(pullRequest.state == .draft
                              ? "Mark it ready for review on \(pullRequest.host.displayName) first"
                              : "Squash-merge into \(pullRequest.base) on \(pullRequest.host.displayName)")
                        .confirmationDialog("Merge \(pullRequest.reference) into \(pullRequest.base)?",
                                            isPresented: $confirmingMerge) {
                            Button("Squash and Merge", action: merge)
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(pullRequest.checks == .failing
                                 ? "Its checks failed. Merging squashes \(pullRequest.branch) into \(pullRequest.base) on \(pullRequest.host.displayName), and Meshvy can't undo it."
                                 : "This squashes \(pullRequest.branch) into \(pullRequest.base) on \(pullRequest.host.displayName). Meshvy can't undo it.")
                        }
                }
            }
        }
    }

    static func icon(_ state: PullRequest.State) -> String {
        switch state {
        case .merged: return "arrow.triangle.merge"
        case .closed: return "xmark.circle"
        case .open, .draft: return "arrow.triangle.pull"
        }
    }

    static func color(_ checks: PullRequest.Checks) -> Color {
        switch checks {
        case .passing: return Theme.clean
        case .failing: return Theme.danger
        case .pending: return Theme.busy
        case .none: return Theme.textTertiary
        }
    }
}

/// A pull request's state as a small tinted label: Open, Draft, Merged.
struct PullRequestStateLabel: View {
    var state: PullRequest.State

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: PullRequestRow.icon(state)).font(Theme.ui(8.5, .bold))
            Text(state.title).font(Theme.ui(10, .semibold))
        }
        .foregroundStyle(PullRequestBadge.color(state))
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(Capsule().fill(PullRequestBadge.color(state).opacity(0.12)))
        .fixedSize()
    }
}

/// A thread's pull request in a few characters, for the Overview: "#212 Open".
struct PullRequestBadge: View {
    var pullRequest: PullRequest

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: PullRequestRow.icon(pullRequest.state)).font(Theme.ui(9, .semibold))
            Text(pullRequest.reference).font(Theme.ui(10.5, .medium))
        }
        .foregroundStyle(Self.color(pullRequest.state))
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Theme.fillSubtle))
        .help("\(pullRequest.host.requestTitle) \(pullRequest.reference): \(pullRequest.state.title)")
        .fixedSize()
    }

    static func color(_ state: PullRequest.State) -> Color {
        switch state {
        case .open: return Theme.clean
        case .draft: return Theme.textTertiary
        case .merged: return Theme.labOther
        case .closed: return Theme.danger
        }
    }
}

/// The ✓ ✱ ○ checklist a thread keeps: a header with a progress ring and
/// count that folds the steps away, then the steps on a thin rail. It starts
/// open while work is going and folded once every step is done.
struct ChecklistView: View {
    var text: String
    /// The thread's title, shown right above: a header line that only
    /// repeats it is dropped.
    var threadTitle: String? = nil

    /// nil follows the default (open until everything is done).
    @State private var expandedOverride: Bool?
    @State private var hovering = false

    enum StepState { case done, active, pending }

    struct Step: Hashable {
        var state: StepState
        var text: String
    }

    var body: some View {
        let (title, steps) = Self.parse(text, threadTitle: threadTitle)
        let done = steps.filter { $0.state == .done }.count
        let allDone = !steps.isEmpty && done == steps.count
        let expanded = expandedOverride ?? !allDone
        let current = steps.first { $0.state == .active } ?? steps.first { $0.state == .pending }

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { expandedOverride = !expanded }
            } label: {
                HStack(spacing: 9) {
                    ChecklistRing(fraction: steps.isEmpty ? 0 : Double(done) / Double(steps.count), complete: allDone)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title ?? "Progress")
                            .font(Theme.ui(12, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if !expanded {
                            Text(allDone ? "All steps done" : (current?.text ?? ""))
                                .font(Theme.ui(11))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .transition(.opacity)
                        }
                    }
                    Spacer(minLength: 8)
                    Text("\(done) of \(steps.count)")
                        .font(Theme.ui(11, .medium).monospacedDigit())
                        .foregroundStyle(allDone ? Theme.clean : Theme.textTertiary)
                    Image(systemName: "chevron.down")
                        .font(Theme.ui(9.5, .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(expanded ? "Hide steps" : "Show steps")

            if expanded && !steps.isEmpty {
                Divider().overlay(Theme.hairline)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        ChecklistRow(step: step,
                                     railAbove: index > 0,
                                     railBelow: index < steps.count - 1,
                                     railDoneBelow: index < steps.count - 1 && steps[index + 1].state != .pending)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(hovering && !expanded ? Theme.fillSubtle : Color.clear))
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
        // A new checklist (or a finished one) goes back to its default.
        .onChange(of: allDone) { _, _ in expandedOverride = nil }
    }

    /// Splits the agent's text into an optional title and its steps. Lines
    /// without a mark are a title when first, otherwise pending steps.
    static func parse(_ text: String, threadTitle: String?) -> (title: String?, steps: [Step]) {
        var title: String?
        var steps: [Step] = []
        for (index, line) in lines(text, threadTitle: threadTitle).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let mark = trimmed.first.map(String.init) ?? ""
            let rest = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            switch mark {
            case "✓", "✔": steps.append(Step(state: .done, text: rest))
            case "✱", "✳", "◐": steps.append(Step(state: .active, text: rest))
            case "○", "◯": steps.append(Step(state: .pending, text: rest))
            default:
                if index == 0 { title = trimmed } else { steps.append(Step(state: .pending, text: trimmed)) }
            }
        }
        return (title, steps)
    }

    static func lines(_ text: String, threadTitle: String?) -> [String] {
        var lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if let first = lines.first, let threadTitle,
           first.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(threadTitle.trimmingCharacters(in: .whitespaces)) == .orderedSame {
            lines.removeFirst()
        }
        return lines
    }
}

/// How far a checklist has got, as a small ring that fills and turns into a
/// check once every step is done.
private struct ChecklistRing: View {
    var fraction: Double
    var complete: Bool

    var body: some View {
        let size = Theme.scaled(16)
        ZStack {
            if complete {
                Image(systemName: "checkmark.circle.fill")
                    .font(Theme.ui(15))
                    .foregroundStyle(Theme.clean)
            } else {
                Circle().stroke(Theme.fillStrong, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.001))
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.25), value: fraction)
    }
}

/// One step: its icon on a rail that joins it to the steps around it, and
/// its text, which wraps under itself rather than under the icon.
private struct ChecklistRow: View {
    var step: ChecklistView.Step
    var railAbove: Bool
    var railBelow: Bool
    /// The rail below is drawn solid once the next step has started.
    var railDoneBelow: Bool

    var body: some View {
        let icon = Theme.scaled(14)
        HStack(alignment: .top, spacing: 9) {
            VStack(spacing: 0) {
                rail(visible: railAbove, solid: step.state != .pending).frame(height: 4)
                ChecklistStepIcon(state: step.state).frame(width: icon, height: icon)
                rail(visible: railBelow, solid: railDoneBelow).frame(maxHeight: .infinity)
            }
            .frame(width: icon)
            Text(step.text)
                .font(Theme.ui(12, step.state == .active ? .medium : .regular))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
                .padding(.bottom, railBelow ? 7 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var textColor: Color {
        switch step.state {
        case .done: return Theme.textTertiary
        case .active: return Theme.textPrimary
        case .pending: return Theme.textSecondary
        }
    }

    @ViewBuilder private func rail(visible: Bool, solid: Bool) -> some View {
        Rectangle()
            .fill(visible ? (solid ? Theme.ended : Theme.fill) : Color.clear)
            .frame(width: 1.5)
    }
}

private struct ChecklistStepIcon: View {
    var state: ChecklistView.StepState
    @State private var pulse = false

    var body: some View {
        switch state {
        case .done:
            ZStack {
                Circle().fill(Theme.clean)
                Image(systemName: "checkmark")
                    .font(Theme.ui(7, .heavy))
                    .foregroundStyle(Theme.onAccent)
            }
        case .active:
            ZStack {
                Circle().stroke(Theme.accent, lineWidth: 1.5)
                Circle().fill(Theme.accent).padding(Theme.scaled(3.5))
                    .opacity(pulse ? 0.45 : 1)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
            }
        case .pending:
            Circle().strokeBorder(Theme.textTertiary.opacity(0.6), lineWidth: 1.25)
        }
    }
}

/// The Linear or Jira issue a thread was started from: its key, opening the
/// issue in the browser.
struct IssueChip: View {
    var issue: IssueLink

    var body: some View {
        Button {
            if let url = URL(string: issue.url) { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: issue.source == .linear ? "circle.dashed" : "square.stack.3d.up")
                    .font(Theme.ui(9, .semibold))
                Text(issue.key).font(Theme.ui(10.5, .medium))
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(Theme.fillSubtle))
            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("\(issue.source.displayName) issue \(issue.key): \(issue.title). Opens it in the browser.")
        .fixedSize()
    }
}
