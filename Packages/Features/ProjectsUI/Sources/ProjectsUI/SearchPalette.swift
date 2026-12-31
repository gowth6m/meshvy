import DesignSystem
import ProjectKit
import SwiftUI

/// ⌘K: one glass panel floating over the window, as in ChatGPT and
/// Spotlight. A field on top, then quick actions with their shortcuts,
/// projects and threads in groups, and filters along the bottom. Arrow keys
/// move, Return opens, Tab changes the filter, and Escape or a click outside
/// closes it.
struct SearchPalette: View {
    var model: ProjectsModel
    var close: () -> Void

    @State private var query: String
    @State private var filter: Filter = .all
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    init(model: ProjectsModel, query: String = "", close: @escaping () -> Void) {
        self.model = model
        self.close = close
        _query = State(initialValue: query)
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", projects = "Projects", threads = "Threads", actions = "Actions"
        var id: String { rawValue }
    }

    /// One row: something to do, a project, or a thread.
    struct Item: Identifiable {
        enum Kind { case action, project, thread }
        var id: String
        var kind: Kind
        var title: String
        var icon: String
        var iconTint: Color? = nil
        /// A shortcut for an action, or where a project or thread is.
        var trailing: String? = nil
        var run: @MainActor () -> Void
    }

    struct Section: Identifiable {
        var title: String
        var items: [Item]
        var id: String { title }
    }

    static let width: CGFloat = 640

    var body: some View {
        let sections = self.sections
        let items = sections.flatMap(\.items)
        VStack(spacing: 0) {
            TextField("Search OpenConvoy", text: $query)
                .textFieldStyle(.plain)
                .font(Theme.ui(16))
                .focused($focused)
                .onSubmit { run(items) }
                .padding(.horizontal, 18)
                .frame(height: 52)
            Divider().overlay(Theme.hairline)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if items.isEmpty {
                            Text(model.projects.isEmpty && query.isEmpty ? "No projects yet." : "Nothing matches “\(query)”.")
                                .font(Theme.ui(13)).foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 12).padding(.vertical, 14)
                        }
                        ForEach(sections) { section in
                            Text(section.title)
                                .font(Theme.ui(12, .medium)).foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                            ForEach(section.items) { item in
                                let index = items.firstIndex { $0.id == item.id } ?? 0
                                row(item, highlighted: index == highlighted)
                                    .id(item.id)
                                    .onTapGesture { run(item) }
                                    .onHover { if $0 { highlighted = index } }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
                .onChange(of: highlighted) { _, index in
                    if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
                }
            }
            .frame(height: 380)

            Divider().overlay(Theme.hairline)
            HStack(spacing: 2) {
                ForEach(Filter.allCases) { option in
                    FilterTab(title: option.rawValue, selected: option == filter) { filter = option }
                }
                Spacer()
                Text("⇥ to switch").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                    .padding(.trailing, 6)
            }
            .padding(6)
        }
        .frame(width: Self.width)
        .glassSurface(cornerRadius: 18, prominence: .thick)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onChange(of: filter) { _, _ in highlighted = 0 }
        .onKeyPress(.downArrow) {
            highlighted = min(highlighted + 1, max(items.count - 1, 0))
            return .handled
        }
        .onKeyPress(.upArrow) {
            highlighted = max(highlighted - 1, 0)
            return .handled
        }
        .onKeyPress(.tab, phases: .down) { press in
            step(filter: press.modifiers.contains(.shift) ? -1 : 1)
            return .handled
        }
        .onExitCommand(perform: close)
    }

    private func row(_ item: Item, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon)
                .font(Theme.ui(13))
                .foregroundStyle(item.iconTint ?? Theme.textSecondary)
                .frame(width: 18)
            Text(item.title)
                .font(Theme.ui(13.5)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let trailing = item.trailing {
                if item.kind == .action {
                    Text(trailing)
                        .font(Theme.ui(11, .medium)).foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.fillSubtle))
                } else {
                    Text(trailing)
                        .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(highlighted ? Theme.fillStrong : Color.clear))
        .contentShape(Rectangle())
        .pointingHandCursor()
    }

    private func step(filter delta: Int) {
        let all = Filter.allCases
        let index = all.firstIndex(of: filter) ?? 0
        filter = all[(index + delta + all.count) % all.count]
    }

    private func run(_ items: [Item]) {
        guard items.indices.contains(highlighted) else { return }
        run(items[highlighted])
    }

    private func run(_ item: Item) {
        close()
        item.run()
    }

    // MARK: Results

    /// With no query, what to pick up next comes first: threads waiting on
    /// the person, then recent threads and projects, then actions. With a
    /// query, matching actions lead, since typing a verb is the quick way.
    private var sections: [Section] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let limit = filter == .all ? (needle.isEmpty ? 5 : 8) : 40
        var sections: [Section] = []
        let actions = (filter == .all || filter == .actions)
            ? self.actions.filter { needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle) } : []
        if !needle.isEmpty, !actions.isEmpty { sections.append(Section(title: "Quick actions", items: actions)) }

        var shownThreads: Set<String> = []
        if needle.isEmpty, filter == .all || filter == .threads {
            let waiting = Self.waiting(in: model)
            if !waiting.isEmpty {
                sections.append(Section(title: "Needs you", items: waiting))
                shownThreads = Set(waiting.map(\.id))
            }
        }
        let threads = (filter == .all || filter == .threads)
            ? Array(Self.threads(matching: needle, in: model).filter { !shownThreads.contains($0.id) }.prefix(limit)) : []
        let projects = (filter == .all || filter == .projects)
            ? Array(Self.projects(matching: needle, in: model).prefix(needle.isEmpty && filter == .all ? 4 : limit)) : []
        let threadSection = Section(title: needle.isEmpty ? "Recent threads" : "Threads", items: threads)
        let projectSection = Section(title: "Projects", items: projects)
        // With no query, threads are where work is; with one, a project name
        // is the likelier match.
        for section in needle.isEmpty ? [threadSection, projectSection] : [projectSection, threadSection] where !section.items.isEmpty {
            sections.append(section)
        }
        if needle.isEmpty, !actions.isEmpty { sections.append(Section(title: "Quick actions", items: actions)) }
        return sections
    }

    /// Every thread, and every project chat, with a question or card waiting
    /// on the person: the oldest wait first.
    static func waiting(in model: ProjectsModel) -> [Item] {
        var found: [(project: ProjectHandle, thread: Conversation?, since: Date)] = []
        for handle in model.recents {
            if handle.state.coordinator.pendingDecision != nil {
                found.append((handle, nil, handle.state.coordinator.lastActivity))
            }
            for thread in handle.state.threads where handle.threadState(thread.id) == .waitingOnYou {
                found.append((handle, thread, thread.lastActivity))
            }
        }
        found.sort { $0.since < $1.since }
        return found.map { entry in
            let handle = entry.project
            if let thread = entry.thread {
                return Item(id: "t.\(handle.id).\(thread.id)", kind: .thread, title: thread.title, icon: "bell.badge",
                            iconTint: Theme.needsYou, trailing: handle.name,
                            run: { model.show(project: handle.id, thread: thread.id) })
            }
            return Item(id: "c.\(handle.id)", kind: .thread, title: "Project chat", icon: "bell.badge",
                        iconTint: Theme.needsYou, trailing: handle.name,
                        run: { model.show(project: handle.id) })
        }
    }

    private var actions: [Item] {
        func post(_ name: Notification.Name) -> @MainActor () -> Void {
            { NotificationCenter.default.post(name: name, object: nil) }
        }
        let model = self.model
        var actions: [Item] = [
            Item(id: "a.new", kind: .action, title: "New project", icon: "square.and.pencil", trailing: AppShortcut.newProject.label,
                 run: post(.openconvoyNewProject)),
            Item(id: "a.waiting", kind: .action, title: "Next thread waiting on me", icon: "bell.badge", trailing: AppShortcut.nextWaiting.label,
                 run: { model.openNextWaiting() }),
        ]
        if model.selected != nil {
            actions.append(Item(id: "a.projectSettings", kind: .action, title: "Project settings", icon: "slider.horizontal.3",
                                trailing: AppShortcut.projectSettings.label, run: post(.openconvoyProjectSettings)))
        }
        let more: [Item] = [
            Item(id: "a.sidebar", kind: .action, title: "Toggle sidebar", icon: "sidebar.left", trailing: AppShortcut.toggleSidebar.label,
                 run: post(.openconvoyToggleSidebar)),
            Item(id: "a.panel", kind: .action, title: "Toggle threads panel", icon: "sidebar.right",
                 trailing: AppShortcut.togglePanel.label, run: post(.openconvoyTogglePanel)),
            Item(id: "a.shortcuts", kind: .action, title: "Keyboard shortcuts", icon: "keyboard",
                 trailing: AppShortcut.shortcuts.label, run: post(.openconvoyShortcuts)),
            Item(id: "a.projects", kind: .action, title: "Browse projects", icon: "folder",
                 run: { model.page = .projects }),
            Item(id: "a.tools", kind: .action, title: "Tools and MCP servers", icon: "puzzlepiece.extension",
                 run: { NotificationCenter.default.post(name: .openconvoyAppSettings, object: AppSettingsTab.tools.rawValue) }),
            Item(id: "a.settings", kind: .action, title: "Settings", icon: "gearshape", trailing: AppShortcut.settings.label,
                 run: post(.openconvoyAppSettings)),
            Item(id: "a.updates", kind: .action, title: "Check for updates", icon: "arrow.down.circle",
                 run: post(.openconvoyCheckForUpdates)),
        ]
        return actions + more
    }

    /// Recent projects first; with a query, those whose name or goal match.
    static func projects(matching needle: String, in model: ProjectsModel) -> [Item] {
        var items: [Item] = []
        for handle in model.recents + model.archived {
            let settings = handle.state.settings
            let matches = needle.isEmpty || handle.name.localizedCaseInsensitiveContains(needle)
                || settings.goal.localizedCaseInsensitiveContains(needle)
            guard matches else { continue }
            let tint: Color = handle.isArchived ? Theme.textTertiary : ModelBadge.tint(handle.state.coordinator.model)
            items.append(Item(id: "p.\(handle.id)", kind: .project, title: handle.name,
                              icon: ProjectIcon.valid(settings.icon), iconTint: tint,
                              trailing: handle.isArchived ? "Archived" : nil,
                              run: { model.show(project: handle.id) }))
        }
        return items
    }

    /// Threads by last activity, newest first. With no query, only those
    /// still open.
    static func threads(matching needle: String, in model: ProjectsModel) -> [Item] {
        var found: [(project: ProjectHandle, thread: Conversation)] = []
        for handle in model.recents + model.archived {
            for thread in handle.state.threads {
                let matches = needle.isEmpty ? thread.resolvedAt == nil : thread.title.localizedCaseInsensitiveContains(needle)
                if matches { found.append((handle, thread)) }
            }
        }
        found.sort { $0.thread.lastActivity > $1.thread.lastActivity }
        return found.map { pair in
            let handle = pair.project
            let thread = pair.thread
            let icon = thread.resolvedAt == nil ? "bubble.left" : "checkmark.bubble"
            return Item(id: "t.\(handle.id).\(thread.id)", kind: .thread, title: thread.title, icon: icon,
                        trailing: handle.name,
                        run: { model.show(project: handle.id, thread: thread.id) })
        }
    }
}

/// A filter along the bottom of the palette.
private struct FilterTab: View {
    var title: String
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.ui(13, selected ? .medium : .regular))
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Theme.fillStrong : hovering ? Theme.fillSubtle : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
    }
}

/// Lays the palette over the window. A click anywhere outside it closes it.
struct SearchOverlay: View {
    var model: ProjectsModel
    var query: String
    var close: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.06)
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .ignoresSafeArea()
            SearchPalette(model: model, query: query, close: close)
                .padding(.top, 84)
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        }
    }
}
