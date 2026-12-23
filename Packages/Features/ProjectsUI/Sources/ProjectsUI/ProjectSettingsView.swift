import AppKit
import DesignSystem
import ProjectKit
import SwiftUI
import UniformTypeIdentifiers

/// The pages of Project settings, in sidebar order.
public enum ProjectSettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, notifications, memory, environment, usage, advanced

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .notifications: return "Notifications"
        case .memory: return "Memory"
        case .environment: return "Environment"
        case .usage: return "Usage"
        case .advanced: return "Advanced"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .notifications: return "bell"
        case .memory: return "brain"
        case .environment: return "cloud"
        case .usage: return "chart.line.uptrend.xyaxis"
        case .advanced: return "wrench.adjustable"
        }
    }

    /// A gap above this item in the sidebar, as in Claude's settings.
    var startsGroup: Bool { self == .environment }
}

/// Project settings: a sidebar of pages on the left, the page on the right.
/// Every change saves as it is made.
struct ProjectSettingsView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @State var tab: ProjectSettingsTab
    @State private var settings: ProjectSettings
    @State private var pendingSave: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(model: ProjectsModel, project: ProjectHandle, tab: ProjectSettingsTab = .general) {
        self.model = model
        self.project = project
        _tab = State(initialValue: tab)
        _settings = State(initialValue: project.state.settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Project settings").font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .help("Close (esc)")
            }
            .padding(.horizontal, 18)
            .frame(height: 48)

            Divider().overlay(Theme.hairline)

            HStack(spacing: 0) {
                sidebar
                Divider().overlay(Theme.hairline)
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(width: 940, height: 760)
        .background(Theme.surfaceSunken)
        .tint(Theme.accent)
        .onChange(of: settings) { _, _ in scheduleSave() }
        .onDisappear { flush() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(ProjectSettingsTab.allCases) { item in
                if item.startsGroup { Spacer().frame(height: 12) }
                Button {
                    tab = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).font(.system(size: 13)).frame(width: 18)
                        Text(item.title).font(Theme.ui(13, tab == item ? .medium : .regular))
                        Spacer()
                    }
                    .foregroundStyle(tab == item ? Theme.textPrimary : Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 7).fill(tab == item ? Theme.fill : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 190)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var page: some View {
        switch tab {
        case .general:
            GeneralPage(model: model, project: project, settings: $settings, close: close)
        case .notifications:
            NotificationsPage(model: model, settings: $settings)
        case .memory:
            MemoryPage(model: model, project: project, settings: $settings)
        case .environment:
            EnvironmentPage(settings: $settings)
        case .usage:
            UsagePage(model: model, project: project, close: close)
        case .advanced:
            AdvancedPage(model: model, project: project, settings: $settings)
        }
    }

    private func close() {
        flush()
        dismiss()
    }

    /// Typing saves a moment after the last key, not on every one.
    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    private func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        var clean = settings
        clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.name.isEmpty { clean.name = project.state.settings.name }
        guard clean != project.state.settings else { return }
        model.update(clean, in: project)
    }
}

// MARK: - Building blocks

/// A page's title and the line under it.
private struct PageHeader: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.ui(15, .semibold)).foregroundStyle(Theme.textPrimary)
            if let subtitle {
                Text(subtitle).font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 10)
    }
}

/// A scrolling page with even margins.
private struct Page<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .padding(.horizontal, 26)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A label on the left, its control on the right.
private struct SettingRow<Trailing: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: detail == nil ? .center : .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                if let detail {
                    Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .frame(minHeight: 30)
    }
}

/// A label with a switch.
private struct ToggleRow: View {
    var title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .pointingHandCursor()
        }
    }
}

/// A title in bold over a group of rows.
private struct GroupTitle: View {
    var title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary)
            if let detail {
                Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A multi-line field with a placeholder and a running count against its limit.
struct LimitedTextEditor: View {
    var placeholder: String
    @Binding var text: String
    var limit: Int
    var height: CGFloat = 96

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(Theme.ui(13))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                if text.isEmpty {
                    Text(placeholder).font(Theme.ui(13)).foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))
            .onChange(of: text) { _, value in
                if value.count > limit { text = String(value.prefix(limit)) }
            }
            Text("\(text.count.formatted()) / \(limit.formatted())")
                .font(Theme.ui(11.5)).monospacedDigit().foregroundStyle(Theme.textTertiary)
        }
    }
}

/// A small bordered button with an icon, like Archive.
private struct ChipButton: View {
    var title: String
    var icon: String
    var role: ButtonRole?
    var action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11.5))
                Text(title).font(Theme.ui(12.5, .medium))
            }
            .foregroundStyle(role == .destructive ? Theme.danger : Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(role == .destructive ? Theme.danger.opacity(0.14) : Theme.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }
}

// MARK: - General

private struct GeneralPage: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Binding var settings: ProjectSettings
    var close: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        Page {
            PageHeader(title: "General", subtitle: "Changes save as you make them.")

            SettingRow(title: "Name and icon") {
                HStack(spacing: 6) {
                    ProjectIconButton(icon: $settings.icon)
                    TextField("Project name", text: $settings.name)
                        .textFieldStyle(.plain)
                        .font(Theme.ui(13))
                }
                .padding(.horizontal, 6)
                .frame(width: 230, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 8) {
                GroupTitle(title: "Project instructions",
                           detail: "Instructions and rules you write that the coordinator and every thread read and follow.")
                LimitedTextEditor(
                    placeholder: "Think step by step and show reasoning for complex problems. Use specific examples.",
                    text: $settings.instructions,
                    limit: ProjectSettings.instructionsLimit
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                GroupTitle(title: "Models")
                SettingRow(title: "Coordinator", detail: "Talks to you, plans, and starts threads.") {
                    ModelMenu(model: model, current: settings.coordinatorModel) { settings.coordinatorModel = $0 }
                }
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Threads").font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                            let fallback = model.defaultModels().1
                            if settings.threadModel != fallback {
                                Button("Use default") { settings.threadModel = fallback }
                                    .buttonStyle(.plain)
                                    .font(Theme.ui(12.5))
                                    .underline()
                                    .foregroundStyle(Theme.textSecondary)
                                    .pointingHandCursor()
                                    .help("Use \(ModelBadge.name(fallback)), Meshvy's default for threads")
                            }
                        }
                        Text("What a new thread runs on, unless you or the task ask for another.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer(minLength: 12)
                    ModelMenu(model: model, current: settings.threadModel) { settings.threadModel = $0 }
                }
            }

            Divider().overlay(Theme.hairline)

            ToggleRow(title: "Continue threads automatically when usage limits reset",
                      detail: "A turn stopped by a plan or rate limit runs again once the limit lifts.",
                      isOn: $settings.continueAfterLimits)
            ToggleRow(title: "Let this project and other projects message each other.",
                      detail: "The coordinators can hand work and questions across. Both projects need this on.",
                      isOn: $settings.crossProjectMessages)

            SettingRow(title: project.isArchived ? "Restore project" : "Archive project",
                       detail: project.isArchived ? "Archived projects start no turns. Restore it to pick up where it left off." : "Moves it out of the project list. Nothing is deleted.") {
                ChipButton(title: project.isArchived ? "Restore" : "Archive",
                           icon: project.isArchived ? "tray.and.arrow.up" : "archivebox") {
                    model.setArchived(!project.isArchived, project: project)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Danger zone").font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary)
                SettingRow(title: "Delete project",
                           detail: "Remove this project and all of its threads from Meshvy. Your folders and the threads' worktrees are left alone. This can't be undone.") {
                    ChipButton(title: "Delete", icon: "trash", role: .destructive) { confirmDelete = true }
                }
            }
            .padding(.top, 4)
        }
        .confirmationDialog("Delete \(project.name)?", isPresented: $confirmDelete) {
            Button("Delete Project", role: .destructive) {
                model.deleteProject(project.id)
                close()
            }
        } message: {
            Text("Its chats, threads and memory are removed. Your folders and the threads' worktrees are left alone.")
        }
    }
}

// MARK: - Notifications

private struct NotificationsPage: View {
    var model: ProjectsModel
    @Binding var settings: ProjectSettings

    var body: some View {
        Page {
            PageHeader(title: "Notifications", subtitle: "When Meshvy shows a macOS notification for this project. Clicking one opens the thread.")
            VStack(alignment: .leading, spacing: 12) {
                GroupTitle(title: "Threads")
                ToggleRow(title: "Needs you", detail: "A thread asks a question, is blocked on you, or stops with an error.",
                          isOn: $settings.notifications.needsYou)
                ToggleRow(title: "Ready for review", detail: "A thread is done and waits only for your go-ahead.",
                          isOn: $settings.notifications.ready)
                ToggleRow(title: "Finished", detail: "A thread posts a result.",
                          isOn: $settings.notifications.finished)
            }
            Divider().overlay(Theme.hairline)
            VStack(alignment: .leading, spacing: 12) {
                GroupTitle(title: "Project chat")
                ToggleRow(title: "Coordinator replies", detail: "The coordinator answers you in the project chat.",
                          isOn: $settings.notifications.coordinatorReplies)
            }
            Divider().overlay(Theme.hairline)
            ToggleRow(title: "Only when Meshvy is in the background",
                      detail: "Skip notifications while you're looking at Meshvy.",
                      isOn: $settings.notifications.onlyInBackground)
            Button("Open macOS Notification Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.link)
            .font(Theme.ui(12))
            .pointingHandCursor()
        }
        .onChange(of: settings.notifications) { _, _ in model.notifier.requestAuthorization() }
    }
}

// MARK: - Memory

private struct MemoryPage: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Binding var settings: ProjectSettings
    @State private var entries: [MemoryStore.Entry] = []
    @State private var open: MemoryStore.Entry?
    @State private var request = ""
    @State private var sent = false

    var body: some View {
        VStack(spacing: 0) {
            if let open {
                MemoryFileView(store: project.memory, entry: open) {
                    self.open = nil
                    reload()
                }
            } else {
                list
                composer
            }
        }
        .onAppear(perform: reload)
        .onChange(of: project.state) { _, _ in reload() }
    }

    private var list: some View {
        Page {
            PageHeader(title: "Memory")
            VStack(alignment: .leading, spacing: 8) {
                GroupTitle(title: "Initial goal",
                           detail: "What this project set out to do. To tell the agents how to work, use project instructions in General.")
                LimitedTextEditor(placeholder: "Redesign onboarding so more new users finish setup",
                                  text: $settings.goal, limit: ProjectSettings.goalLimit, height: 78)
            }

            VStack(alignment: .leading, spacing: 4) {
                GroupTitle(title: "Auto memory", detail: "Notes the coordinator and threads write themselves as they work in this project.")
                if entries.isEmpty {
                    Text("Nothing saved yet. Agents save facts here that a later thread would otherwise have to ask you again.")
                        .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 10)
                }
                if let index = entries.first(where: { $0.name == MemoryStore.index }) {
                    Text("Read every thread").font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary)
                        .padding(.top, 10)
                    MemoryRow(entry: index) { open = index }
                }
                let files = entries.filter { $0.name != MemoryStore.index }
                if !files.isEmpty {
                    Text("Memory files").font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary)
                        .padding(.top, 14)
                    ForEach(files) { entry in
                        MemoryRow(entry: entry) { open = entry }
                    }
                }
            }
        }
    }

    /// Asks the coordinator to change memory, in the project chat.
    private var composer: some View {
        HStack(spacing: 8) {
            TextField(sent ? "Sent to the coordinator. It updates memory in the project chat." : "Tell the coordinator what to change or remove",
                      text: $request)
                .textFieldStyle(.plain)
                .font(Theme.ui(13))
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(request.isEmpty ? Theme.textTertiary : Theme.onAccent)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(request.isEmpty ? Theme.fill : Theme.accent))
            }
            .buttonStyle(.plain)
            .disabled(request.trimmingCharacters(in: .whitespaces).isEmpty)
            .pointingHandCursor()
            .help("Send (↩)")
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 21).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(Theme.hairline, lineWidth: 1))
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private func send() {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.send("Please update the project memory: \(text)", in: project, to: Conversation.coordinatorID)
        request = ""
        sent = true
    }

    private func reload() {
        entries = project.memory.entries()
    }
}

private struct MemoryRow: View {
    var entry: MemoryStore.Entry
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Text(entry.name).font(Theme.ui(13)).underline().foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .frame(width: 250, alignment: .leading)
                Text(entry.summary).font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Text(entry.modified.map { "Updated \(UsageFormat.relative($0))" } ?? "")
                    .font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .frame(width: 120, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.fillSubtle : Color.clear))
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
    }
}

/// One memory file, to read, edit or delete.
private struct MemoryFileView: View {
    var store: MemoryStore
    var entry: MemoryStore.Entry
    var back: () -> Void
    @State private var text = ""
    @State private var saved = ""
    @State private var error: String?
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button(action: back) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text("Memory").font(Theme.ui(12.5))
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                Text("/").foregroundStyle(Theme.textTertiary)
                Text(entry.name).font(Theme.mono(12.5)).foregroundStyle(Theme.textPrimary)
                Spacer()
                ChipButton(title: "Delete", icon: "trash", role: .destructive) { confirmDelete = true }
                ChipButton(title: text == saved ? "Saved" : "Save", icon: "checkmark") { save() }
                    .disabled(text == saved)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(Theme.ui(12)).foregroundStyle(Theme.dirty)
            }
            TextEditor(text: $text)
                .font(Theme.mono(12.5))
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))
            Text("Agents read this file as written. Keep it short; MEMORY.md is the index of one-line pointers.")
                .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .onAppear {
            text = (try? store.read(entry.name)) ?? ""
            saved = text
        }
        .confirmationDialog("Delete \(entry.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                do {
                    try store.delete(entry.name)
                    back()
                } catch {
                    self.error = "Could not delete it: \(error)"
                }
            }
        } message: {
            Text("Agents stop seeing it from their next turn.")
        }
    }

    private func save() {
        do {
            try store.write(entry.name, text)
            saved = text
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }
}

// MARK: - Environment

private struct EnvironmentPage: View {
    @Binding var settings: ProjectSettings

    var body: some View {
        Page {
            PageHeader(title: "Environment", subtitle: "Where the coordinator and threads work on this Mac.")

            HStack {
                GroupTitle(title: "Your computer")
                Spacer()
                Text("Local").font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fill))
                    .help("Meshvy runs every agent on this Mac.")
            }

            PathList(
                title: "Folders in every thread",
                empty: "No folders yet. Threads then work without one and can only read what you attach.",
                icon: { path in GitRepository.isRepository(path) ? "arrow.triangle.branch" : "folder" },
                paths: $settings.folders,
                directories: true
            )
            Text("Usually repository checkouts. Each thread gets its own git worktree of them, on its own branch.")
                .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)

            PathList(
                title: "Context files",
                empty: "Specs, briefs or notes every turn is pointed at.",
                icon: { _ in "doc.text" },
                paths: $settings.contextFiles,
                directories: false
            )
            .padding(.top, 6)

            Divider().overlay(Theme.hairline)

            ToggleRow(title: "API threads may run commands",
                      detail: "Threads on an API model can run shell commands in their folder. CLI agents follow their own permission settings.",
                      isOn: $settings.allowCommands)
            SettingRow(title: "Threads at once", detail: "Most threads that run a turn at the same time. Others wait their turn.") {
                Stepper(value: $settings.maxRunningThreads, in: 1...16) {
                    Text("\(settings.maxRunningThreads)").font(Theme.ui(13)).monospacedDigit()
                }
                .pointingHandCursor()
            }
        }
    }
}

/// Paths in a bordered box, each with ×, and Add.
struct PathList: View {
    var title: String
    var empty: String
    var icon: (String) -> String
    @Binding var paths: [String]
    var directories: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(Theme.ui(12.5)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Button {
                    add()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        Text("Add").font(Theme.ui(12.5, .medium))
                    }
                    .foregroundStyle(Theme.textPrimary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
            .padding(.horizontal, 14)
            .frame(height: 38)

            if paths.isEmpty {
                Text(empty).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                HStack(spacing: 10) {
                    Image(systemName: icon(path)).font(.system(size: 12)).foregroundStyle(Theme.textTertiary).frame(width: 16)
                    Text(GitRepository.display(path)).font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(path)
                    Spacer()
                    Button {
                        paths.remove(at: index)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("Remove")
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            DroppedPaths.load(providers) { urls in
                for url in urls where directories == DroppedPaths.isDirectory(url) && !paths.contains(url.path) {
                    paths.append(url.path)
                }
            }
            return true
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directories
        panel.canChooseFiles = !directories
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !paths.contains(url.path) { paths.append(url.path) }
    }
}

/// How a folder reads in a list: `owner/repo` for a GitHub checkout, else
/// the path with `~`.
enum GitRepository {
    static func isRepository(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: (expand(path) as NSString).appendingPathComponent(".git"))
    }

    static func display(_ path: String) -> String {
        let full = expand(path)
        let config = (full as NSString).appendingPathComponent(".git/config")
        if let text = try? String(contentsOfFile: config, encoding: .utf8),
           let range = text.range(of: #"github\.com[:/]([^/\s]+/[^\s]+?)(\.git)?\s"#, options: .regularExpression) {
            let match = String(text[range])
            let slug = match.replacingOccurrences(of: #"^github\.com[:/]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(\.git)?\s$"#, with: "", options: .regularExpression)
            if !slug.isEmpty { return slug }
        }
        let home = NSHomeDirectory()
        return full.hasPrefix(home) ? "~" + full.dropFirst(home.count) : full
    }

    static func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }
}

/// File URLs from a drop, delivered on the main actor.
enum DroppedPaths {
    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    static func load(_ providers: [NSItemProvider], then: @escaping @MainActor ([URL]) -> Void) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in then([url]) }
            }
        }
    }
}

// MARK: - Usage

/// What a project has made and spent, from what each conversation recorded.
struct UsageSummary {
    struct Row: Identifiable {
        var id: String
        var title: String
        var made: String
        var tokens: Int
        var running: Bool
    }

    var threadsDone: Int
    var pullRequests: Int
    var additions: Int
    var deletions: Int
    var memoryFiles: Int
    var files: Int
    var usage: Usage
    var rows: [Row]

    @MainActor
    init(project: ProjectHandle) {
        let state = project.state
        threadsDone = state.threads.filter { $0.resolvedAt != nil }.count
        let prs = state.threads.flatMap(\.pullRequests)
        pullRequests = prs.count
        additions = prs.reduce(0) { $0 + $1.additions }
        deletions = prs.reduce(0) { $0 + $1.deletions }
        memoryFiles = project.memory.list().count
        let all = [state.coordinator] + state.threads
        files = all.reduce(0) { $0 + $1.messages.reduce(0) { $0 + $1.attachments.count } }
        usage = state.usage

        rows = all.map { conversation in
            var made: [String] = []
            let count = conversation.pullRequests.count
            if count > 0 { made.append(count == 1 ? "1 pull request" : "\(count) pull requests") }
            let attached = conversation.messages.reduce(0) { $0 + $1.attachments.count }
            if attached > 0 { made.append(attached == 1 ? "1 file" : "\(attached) files") }
            return Row(
                id: conversation.id,
                title: conversation.isCoordinator ? "Project chat" : conversation.title,
                made: made.joined(separator: " · "),
                tokens: conversation.usage.total,
                running: project.busy.contains(conversation.id)
            )
        }
        .sorted { ($0.tokens, $1.title) > ($1.tokens, $0.title) }
    }

    var text: String {
        var lines = [
            "Threads done: \(threadsDone)",
            "Pull requests: \(pullRequests)",
            "Code changes: +\(additions) −\(deletions)",
            "Memory files: \(memoryFiles)",
            "Files: \(files)",
            "Tokens: \(usage.total) (input \(usage.inputTokens), output \(usage.outputTokens), cache write \(usage.cacheWriteTokens), cache read \(usage.cacheReadTokens))",
            "",
        ]
        let total = max(usage.total, 1)
        lines += rows.map { "\($0.title)\t\($0.made)\t\($0.tokens)\t\(Int((Double($0.tokens) / Double(total) * 100).rounded()))%" }
        return lines.joined(separator: "\n")
    }
}

enum UsageFormat {
    /// 231.3M, 4.8K, 950.
    static func compact(_ value: Int) -> String {
        let magnitude = abs(value)
        if magnitude >= 1_000_000_000 { return trim(Double(value) / 1_000_000_000) + "B" }
        if magnitude >= 1_000_000 { return trim(Double(value) / 1_000_000) + "M" }
        if magnitude >= 1000 { return trim(Double(value) / 1000) + "K" }
        return "\(value)"
    }

    private static func trim(_ value: Double) -> String {
        let text = String(format: value >= 100 ? "%.0f" : "%.1f", value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    /// "9 hr ago", "22 Oct".
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) hr ago" }
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy"
        return formatter.string(from: date)
    }
}

private struct UsagePage: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var close: () -> Void
    @State private var showAll = false
    @State private var copied = false

    var body: some View {
        let summary = UsageSummary(project: project)
        Page {
            PageHeader(title: "Usage")
            HStack {
                Text("Activity").font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary.text, forType: .string)
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Copy these numbers")
            }

            HStack(alignment: .top, spacing: 34) {
                stat("\(summary.threadsDone)", "Threads done")
                stat("\(summary.pullRequests)", "Pull requests")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("+" + UsageFormat.compact(summary.additions)).foregroundStyle(Theme.clean)
                        Text("−" + UsageFormat.compact(summary.deletions)).foregroundStyle(Theme.danger)
                    }
                    .font(Theme.ui(30, .regular))
                    Text("Code changes").font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                }
                stat("\(summary.memoryFiles)", "Memory files")
                stat("\(summary.files)", "Files")
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Tokens").font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Text(UsageFormat.compact(summary.usage.total)).font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                }
                TokenBar(usage: summary.usage)
                HStack(spacing: 18) {
                    legend(Theme.info, "Input", summary.usage.inputTokens)
                    legend(Theme.accent, "Output", summary.usage.outputTokens)
                    legend(Theme.clean, "Cache write", summary.usage.cacheWriteTokens)
                    legend(Theme.busy, "Cache read", summary.usage.cacheReadTokens)
                }
            }
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Threads").font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Text("Made").frame(width: 200, alignment: .leading)
                    Text("Tokens").frame(width: 70, alignment: .trailing)
                    Text("Share").frame(width: 60, alignment: .trailing)
                }
                .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                .frame(height: 34)

                let visible = showAll ? summary.rows : Array(summary.rows.prefix(6))
                ForEach(visible) { row in
                    UsageRow(row: row, total: summary.usage.total) {
                        model.open(project: project.id, thread: row.id)
                        close()
                    }
                }
                if summary.rows.count > 6 && !showAll {
                    Button("Show \(summary.rows.count - 6) more") { showAll = true }
                        .buttonStyle(.plain)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textPrimary)
                        .pointingHandCursor()
                        .padding(.top, 12)
                }
            }
            .padding(.top, 8)

            Text("Totals are what each model reported. Some CLIs don't report cache use, and turns still running aren't counted yet.")
                .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                .padding(.top, 4)
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.ui(30, .regular)).foregroundStyle(Theme.textPrimary)
            Text(label).font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
        }
    }

    private func legend(_ color: Color, _ label: String, _ value: Int) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(label).foregroundStyle(Theme.textSecondary)
            Text(UsageFormat.compact(value)).foregroundStyle(Theme.textPrimary)
        }
        .font(Theme.ui(12))
    }
}

/// Input, output and cache tokens as one bar.
private struct TokenBar: View {
    var usage: Usage

    var body: some View {
        GeometryReader { geometry in
            let total = max(Double(usage.total), 1)
            let parts: [(Int, Color)] = [
                (usage.inputTokens, Theme.info), (usage.outputTokens, Theme.accent),
                (usage.cacheWriteTokens, Theme.clean), (usage.cacheReadTokens, Theme.busy),
            ]
            HStack(spacing: 2) {
                if usage.total == 0 {
                    Capsule().fill(Theme.fill)
                } else {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        if part.0 > 0 {
                            Capsule().fill(part.1)
                                .frame(width: max(4, (geometry.size.width - 6) * Double(part.0) / total))
                        }
                    }
                }
            }
        }
        .frame(height: 8)
    }
}

private struct UsageRow: View {
    var row: UsageSummary.Row
    var total: Int
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Button(action: open) {
                Text(row.title).font(Theme.ui(13)).underline().foregroundStyle(Theme.textPrimary).lineLimit(1)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            if row.running { ProgressView().controlSize(.mini) }
            Spacer(minLength: 12)
            Text(row.made).font(Theme.ui(12.5)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                .frame(width: 200, alignment: .leading)
            Text(row.tokens > 0 ? UsageFormat.compact(row.tokens) : "—")
                .frame(width: 70, alignment: .trailing)
            Text(row.tokens > 0 && total > 0 ? "\(Int((Double(row.tokens) / Double(total) * 100).rounded()))%" : "—")
                .frame(width: 60, alignment: .trailing)
        }
        .font(Theme.ui(12.5))
        .foregroundStyle(Theme.textPrimary)
        .monospacedDigit()
        .frame(minHeight: 44)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}

// MARK: - Advanced

private struct AdvancedPage: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Binding var settings: ProjectSettings

    var body: some View {
        Page {
            PageHeader(title: "Advanced")

            VStack(alignment: .leading, spacing: 10) {
                GroupTitle(title: "Other models threads may use",
                           detail: "The coordinator may pick one of these for a thread when the task suits it, such as a cheap model for a quick lookup.")
                FlowRow(items: settings.allowedThreadModels) { choice in
                    HStack(spacing: 2) {
                        ModelBadge(model: choice)
                        Button {
                            settings.allowedThreadModels.removeAll { $0 == choice }
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help("Remove \(ModelBadge.name(choice))")
                    }
                }
                AddModelButton(model: model) { choice in
                    if !settings.allowedThreadModels.contains(choice) { settings.allowedThreadModels.append(choice) }
                }
            }

            Divider().overlay(Theme.hairline)

            SettingRow(title: "Project folder", detail: "Where Meshvy keeps this project's chats, memory and attachments.") {
                ChipButton(title: "Show in Finder", icon: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.memory.folder).deletingLastPathComponent()])
                }
            }
            SettingRow(title: "Project ID", detail: "Other projects' coordinators reach this one by it.") {
                Text(project.id).font(Theme.mono(12)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
            }
        }
    }
}

// MARK: - Snapshots

/// The project windows on their own, for the `--snapshot-*` harnesses.
@MainActor
public enum ProjectWindows {
    public static func settings(model: ProjectsModel, tab: String) -> some View {
        let project = model.selected!
        Demo.writeMemory(to: project.memory)
        return ProjectSettingsView(model: model, project: project, tab: ProjectSettingsTab(rawValue: tab) ?? .general)
    }

    public static func newProject(model: ProjectsModel) -> some View {
        NewProjectSheet(model: model, folders: ["~/code/shop-web"], files: ["~/Documents/checkout-spec.pdf"])
    }
}
