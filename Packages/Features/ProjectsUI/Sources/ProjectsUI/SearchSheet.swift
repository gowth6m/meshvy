import DesignSystem
import ProjectKit
import SwiftUI

/// ⌘K: find a project or a thread by name, across every project, and open
/// it. Arrow keys move through the results and Return opens one.
struct SearchSheet: View {
    var model: ProjectsModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    struct Result: Identifiable, Hashable {
        var id: String { "\(projectID)/\(threadID ?? "")" }
        var projectID: String
        var threadID: String?
        var title: String
        var detail: String
        var icon: String
    }

    var body: some View {
        let results = Self.results(for: query, in: model)
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.textTertiary)
                TextField("Search projects and threads", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(15))
                    .focused($focused)
                    .onSubmit { open(results) }
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            Divider().overlay(Theme.hairline)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if results.isEmpty {
                            Text(model.projects.isEmpty ? "No projects yet." : "Nothing matches “\(query)”.")
                                .font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
                                .padding(12)
                        }
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                            row(result, highlighted: index == highlighted)
                                .id(index)
                                .onTapGesture { open(result) }
                                .onHover { if $0 { highlighted = index } }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: highlighted) { _, index in proxy.scrollTo(index) }
            }
            .frame(height: 340)
        }
        .frame(width: 560)
        .background(Theme.surfaceSunken)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onKeyPress(.downArrow) {
            highlighted = min(highlighted + 1, max(results.count - 1, 0))
            return .handled
        }
        .onKeyPress(.upArrow) {
            highlighted = max(highlighted - 1, 0)
            return .handled
        }
        .onExitCommand { dismiss() }
    }

    private func row(_ result: Result, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: result.icon)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.fill))
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title).font(Theme.ui(13, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(result.detail).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if highlighted {
                Image(systemName: "return").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 7).fill(highlighted ? Theme.fill : Color.clear))
        .contentShape(Rectangle())
        .pointingHandCursor()
    }

    private func open(_ results: [Result]) {
        guard results.indices.contains(highlighted) else { return }
        open(results[highlighted])
    }

    private func open(_ result: Result) {
        model.show(project: result.projectID, thread: result.threadID)
        dismiss()
    }

    /// Recent projects when nothing is typed; otherwise projects whose name
    /// or goal match, then threads whose title matches, newest first.
    static func results(for query: String, in model: ProjectsModel) -> [Result] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let projects = model.recents + model.archived
        func project(_ handle: ProjectHandle) -> Result {
            Result(projectID: handle.id, threadID: nil, title: handle.name,
                   detail: handle.isArchived ? "Archived project" : handle.state.settings.goal.isEmpty ? "Project" : handle.state.settings.goal,
                   icon: ProjectIcon.valid(handle.state.settings.icon))
        }
        guard !needle.isEmpty else { return projects.prefix(8).map(project) }

        let matchingProjects = projects.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.state.settings.goal.localizedCaseInsensitiveContains(needle)
        }.map(project)
        let matchingThreads = projects.flatMap { handle in
            handle.state.threads.filter { $0.title.localizedCaseInsensitiveContains(needle) }.map { (handle, $0) }
        }
        .sorted { $0.1.lastActivity > $1.1.lastActivity }
        .map { handle, thread in
            Result(projectID: handle.id, threadID: thread.id, title: thread.title,
                   detail: "Thread in \(handle.name)\(thread.resolvedAt == nil ? "" : " · resolved")",
                   icon: "bubble.left.and.bubble.right")
        }
        return Array((matchingProjects + matchingThreads).prefix(40))
    }
}
