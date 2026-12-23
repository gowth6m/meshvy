import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Beside the project chat: every thread grouped by what it wants from you,
/// or the one thread you opened.
struct OverviewPane: View {
    var model: ProjectsModel
    var project: ProjectHandle

    var body: some View {
        if let id = model.openThreadID, project.conversation(id) != nil {
            ThreadView(model: model, project: project, threadID: id)
        } else {
            ThreadList(model: model, project: project)
        }
    }
}

private struct ThreadList: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @State private var showResolved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Threads").font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text("\(project.state.threads.filter { $0.resolvedAt == nil }.count) open")
                    .font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider().overlay(Theme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if project.state.threads.isEmpty {
                        Text("Threads the coordinator starts show up here, grouped by whether they need you.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(project.groups, id: \.state) { group in
                        if group.state != .resolved || showResolved {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.state.title.uppercased())
                                    .font(Theme.ui(10, .semibold)).foregroundStyle(Theme.textTertiary)
                                    .padding(.bottom, 2)
                                ForEach(group.threads) { thread in
                                    ThreadRow(model: model, project: project, thread: thread)
                                }
                            }
                        }
                    }
                    if project.state.threads.contains(where: { $0.resolvedAt != nil }) {
                        Button(showResolved ? "Hide resolved" : "Show resolved") { showResolved.toggle() }
                            .pointingHandCursor()
                            .buttonStyle(.link)
                            .font(Theme.ui(11))
                    }
                }
                .padding(16)
            }
            UsageFooter(project: project)
        }
        .background(Theme.chrome)
    }
}

private struct ThreadRow: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var thread: Conversation

    var body: some View {
        Button {
            model.openThreadID = thread.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    StateDot(state: project.threadState(thread.id))
                    Text(thread.title).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer()
                    Text(thread.lastActivity.shortTime).font(Theme.ui(10)).foregroundStyle(Theme.textTertiary)
                }
                HStack(spacing: 6) {
                    ModelBadge(model: thread.model, compact: true)
                    if let pullRequest = thread.pullRequests.last {
                        PullRequestBadge(pullRequest: pullRequest)
                    }
                    if let last = thread.messages.last(where: { $0.author.kind != .person }) {
                        Text(last.text).font(Theme.ui(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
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
                    StateDot(state: project.threadState(threadID))
                    Text(thread.title).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer()
                    Menu {
                        Button(thread.resolvedAt == nil ? "Resolve Thread" : "Reopen Thread") {
                            model.setResolved(threadID, thread.resolvedAt == nil, in: project)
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
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Theme.chrome)
                Divider().overlay(Theme.hairline)

                if let checklist = thread.checklist {
                    ChecklistView(text: checklist)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }
                if !thread.pullRequests.isEmpty {
                    PullRequestsPanel(model: model, project: project, threadID: threadID, pullRequests: thread.pullRequests)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }
                ChatView(model: model, project: project, conversationID: threadID, placeholder: "Write to this thread…")
            }
        }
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
                                   merge: { model.mergePullRequest(pullRequest, in: threadID, project: project) })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: threadID) {
            model.refreshPullRequests(in: threadID, project: project)
        }
    }
}

private struct PullRequestRow: View {
    var pullRequest: PullRequest
    var merging: Bool
    var merge: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: Self.icon(pullRequest.state))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PullRequestBadge.color(pullRequest.state))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("#\(pullRequest.number)").font(Theme.ui(12, .semibold)).foregroundStyle(Theme.textPrimary)
                    Text(pullRequest.title).font(Theme.ui(12)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                }
                HStack(spacing: 5) {
                    Text(pullRequest.state.title)
                    if pullRequest.isOpen {
                        Text("·")
                        Circle().fill(Self.color(pullRequest.checks)).frame(width: 6, height: 6)
                        Text(pullRequest.checks.title)
                    }
                    Text("·")
                    Text("\(pullRequest.branch) → \(pullRequest.base)").lineLimit(1).truncationMode(.middle)
                }
                .font(Theme.ui(10.5))
                .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            if let url = URL(string: pullRequest.url) {
                Button("Open") { NSWorkspace.shared.open(url) }
                    .pointingHandCursor()
                    .controlSize(.small)
                    .help("Open on GitHub")
            }
            if pullRequest.isOpen {
                if merging {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Merge", action: merge)
                        .pointingHandCursor()
                        .controlSize(.small)
                        .disabled(pullRequest.state == .draft)
                        .help(pullRequest.state == .draft
                              ? "Mark it ready for review on GitHub first"
                              : "Squash-merge into \(pullRequest.base) on GitHub")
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

/// A thread's pull request in a few characters, for the Overview: "#212 Open".
struct PullRequestBadge: View {
    var pullRequest: PullRequest

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: PullRequestRow.icon(pullRequest.state)).font(.system(size: 9, weight: .semibold))
            Text("#\(pullRequest.number)").font(Theme.ui(10.5, .medium))
        }
        .foregroundStyle(Self.color(pullRequest.state))
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Theme.fillSubtle))
        .help("Pull request #\(pullRequest.number): \(pullRequest.state.title)")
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

/// The ✓ ✱ ○ checklist a thread keeps.
struct ChecklistView: View {
    var text: String

    var body: some View {
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        Panel(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    let mark = line.first.map(String.init) ?? ""
                    if index == 0 && !["✓", "✱", "○"].contains(mark) {
                        Text(line).font(Theme.ui(12, .semibold)).foregroundStyle(Theme.textPrimary).padding(.bottom, 2)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(mark).font(Theme.ui(11, .bold)).foregroundStyle(Self.color(mark)).frame(width: 12)
                            Text(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                                .font(Theme.ui(11.5))
                                .foregroundStyle(mark == "✓" ? Theme.textTertiary : Theme.textSecondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func color(_ mark: String) -> Color {
        switch mark {
        case "✓": return Theme.clean
        case "✱": return Theme.busy
        default: return Theme.textTertiary
        }
    }
}
