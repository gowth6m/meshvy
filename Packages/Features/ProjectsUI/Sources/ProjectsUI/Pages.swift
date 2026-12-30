import DesignSystem
import ProjectKit
import SwiftUI

/// The bar at the top of a page beside the sidebar, under the title bar.
struct TitlebarHeader<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing
    @Environment(\.titlebarInset) private var titlebarInset

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
            Spacer()
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.leading, titlebarInset)
        .frame(height: WindowChrome.barHeight)
        .background(WindowDragArea())
        .background(Theme.chrome)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

// MARK: - Projects

/// Every project as a card, to find one and open it. Archived projects are
/// here too, since the sidebar only lists recent ones. New project lives in
/// the sidebar and ⌘K, so the header holds the sort order instead.
struct ProjectsPage: View {
    var model: ProjectsModel
    var newProject: () -> Void
    @State private var query = ""
    @State private var showArchived = false
    @State private var sort: Sort = .recent
    @State private var width: CGFloat = 900

    enum Sort: String, CaseIterable, Identifiable {
        case recent = "Recent activity", name = "Name", waiting = "Waiting on you"
        var id: String { rawValue }
    }

    /// The narrowest a card gets before the grid drops a column.
    static let cardWidth: CGFloat = 280
    static let spacing: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            TitlebarHeader(title: "Projects") {
                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort: \(sort.rawValue)", systemImage: "arrow.up.arrow.down").font(Theme.ui(12))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .pointingHandCursor()
                .help("Sort the projects")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SearchField(text: $query, prompt: "Search \(model.projects.count) projects")
                    let active = sorted(filter(model.recents))
                    if active.isEmpty {
                        emptyState
                    } else {
                        grid(active)
                    }
                    let archived = filter(model.archived)
                    if !archived.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { showArchived.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Text("Archived · \(archived.count)").font(Theme.ui(12, .semibold))
                                Image(systemName: showArchived ? "chevron.down" : "chevron.right").font(Theme.ui(9, .bold))
                            }
                            .foregroundStyle(Theme.textTertiary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        if showArchived { grid(archived) }
                    }
                }
                .padding(24)
                .frame(maxWidth: 1400, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { width = proxy.size.width - 48 }
                        .onChange(of: proxy.size.width) { _, new in width = new - 48 }
                })
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.canvas)
    }

    @ViewBuilder private var emptyState: some View {
        if model.projects.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("No projects yet.").font(Theme.ui(13, .medium)).foregroundStyle(Theme.textSecondary)
                PrimaryButton(title: "New project", action: newProject)
            }
        } else {
            Text(query.isEmpty ? "Every project is archived." : "No project matches “\(query)”.")
                .font(Theme.ui(12.5)).foregroundStyle(Theme.textTertiary)
        }
    }

    private func filter(_ projects: [ProjectHandle]) -> [ProjectHandle] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return projects }
        return projects.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.state.settings.goal.localizedCaseInsensitiveContains(needle)
        }
    }

    private func sorted(_ projects: [ProjectHandle]) -> [ProjectHandle] {
        switch sort {
        case .recent:
            return projects
        case .name:
            return projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .waiting:
            // Stable: keeps recent activity within each count.
            return projects.enumerated().sorted { a, b in
                a.element.waitingCount != b.element.waitingCount
                    ? a.element.waitingCount > b.element.waitingCount : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// As many columns as fit, but never more than there are cards (and at
    /// least two where they fit), so a few projects fill the row instead of
    /// leaving most of the page empty.
    static func columnCount(width: CGFloat, cards: Int) -> Int {
        let fit = max(1, Int((width + spacing) / (cardWidth + spacing)))
        return min(fit, max(cards, 2))
    }

    private func grid(_ projects: [ProjectHandle]) -> some View {
        let count = Self.columnCount(width: width, cards: projects.count)
        let columns = Array(repeating: GridItem(.flexible(), spacing: Self.spacing, alignment: .top), count: count)
        return LazyVGrid(columns: columns, spacing: Self.spacing) {
            ForEach(projects) { ProjectCard(model: model, project: $0) }
        }
    }
}

private struct ProjectCard: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @State private var hovering = false

    var body: some View {
        let open = project.state.threads.filter { $0.resolvedAt == nil }.count
        Button {
            model.show(project: project.id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    ProjectIcon(name: project.state.settings.icon, size: 24,
                                tint: project.isArchived ? Theme.textTertiary : ModelBadge.tint(project.state.coordinator.model))
                    Text(project.name).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer(minLength: 4)
                    if project.waitingCount > 0 {
                        Text("\(project.waitingCount) waiting")
                            .font(Theme.ui(10.5, .semibold)).foregroundStyle(Theme.needsYou)
                    } else if !project.busy.isEmpty {
                        ProgressView().controlSize(.mini)
                    }
                }
                Text(project.state.settings.goal.isEmpty ? "No goal set" : project.state.settings.goal)
                    .font(Theme.ui(12)).foregroundStyle(project.state.settings.goal.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    ModelBadge(model: project.state.coordinator.model, compact: true)
                    Spacer(minLength: 4)
                    Text("\(open) open · \(project.lastActivity.formatted(.relative(presentation: .named)))")
                        .font(Theme.ui(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(hovering ? Theme.surfaceRaised : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .contextMenu { ProjectMenu(model: model, project: project) }
    }
}

/// A rounded search box with a magnifying glass.
struct SearchField: View {
    @Binding var text: String
    var prompt: String
    var focused: FocusState<Bool>.Binding?

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
            field
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField(prompt, text: $text).textFieldStyle(.plain).font(Theme.ui(13))
        if let focused { base.focused(focused) } else { base }
    }
}

// MARK: - Plugins

/// What the coordinator and threads can use: OpenConvoy's own tools, which every
/// model gets, and the MCP servers set up in the person's CLI agents.
struct PluginsPage: View {
    @State private var servers: [Plugins.Server] = []
    private let groups = Plugins.builtIn()

    var body: some View {
        VStack(spacing: 0) {
            TitlebarHeader(title: "Plugins") {
                Button {
                    servers = Plugins.servers()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise").font(Theme.ui(12))
                }
                .buttonStyle(.borderless)
                .pointingHandCursor()
                .help("Read the CLI agents' settings again")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    section("Built in",
                            hint: "Every coordinator and thread gets these, whichever model runs it. API models get them directly; CLI agents reach them through OpenConvoy's MCP server.") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                            ForEach(groups) { PluginCard(group: $0) }
                        }
                    }
                    section("MCP servers in your CLI agents",
                            hint: "Threads on Claude Code or Codex also load the MCP servers you added to that CLI, such as with `claude mcp add --scope user` or `codex mcp add`. OpenConvoy only reads these settings.") {
                        if servers.isEmpty {
                            Text("None found in ~/.claude.json or ~/.codex/config.toml.")
                                .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                                    if index > 0 { Divider().overlay(Theme.hairline) }
                                    ServerRow(server: server)
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 1080, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.canvas)
        .onAppear { servers = Plugins.servers() }
    }

    private func section<Content: View>(_ title: String, hint: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
            Text(.init(hint)).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
            content()
        }
    }
}

private struct PluginCard: View {
    var group: Plugins.Group

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: group.icon)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fill))
                Text(group.name).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                Text(group.availableTo).font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Text(group.summary).font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(group.tools.joined(separator: "  "))
                .font(Theme.mono(10.5)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
    }
}

private struct ServerRow: View {
    var server: Plugins.Server

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "puzzlepiece.extension").font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 3) {
                Text(server.name).font(Theme.ui(13, .medium)).foregroundStyle(Theme.textPrimary)
                Text(server.target).font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(server.runtime.displayName).font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.textSecondary)
                Text(server.source).font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
