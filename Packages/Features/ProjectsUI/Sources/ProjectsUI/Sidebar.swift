import DesignSystem
import ProjectKit
import SwiftUI

/// Down the left of the window: the logo with the button that closes the
/// sidebar, the app's places, then recent projects.
struct Sidebar: View {
    var model: ProjectsModel
    var newProject: () -> Void
    var search: () -> Void
    var close: () -> Void
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                BrandMark(size: 18)
                Text("Meshvy").font(Theme.ui(14, .bold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                SidebarToggle(open: true, action: close)
            }
            .padding(.leading, WindowChrome.trafficLights)
            .padding(.trailing, 10)
            .frame(height: WindowChrome.barHeight)
            .background(WindowDragArea())

            VStack(spacing: 1) {
                NavRow(icon: "plus", title: "New project", shortcut: AppShortcut.newProject.label, action: newProject)
                NavRow(icon: "magnifyingglass", title: "Search", shortcut: AppShortcut.search.label, action: search)
                NavRow(icon: "folder", title: "Projects", selected: model.page == .projects) { model.page = .projects }
                NavRow(icon: "puzzlepiece.extension", title: "Plugins", selected: model.page == .plugins) { model.page = .plugins }
                NavRow(icon: "gearshape", title: "Settings", shortcut: AppShortcut.settings.label) { openSettings() }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)

            Text("Recents")
                .font(Theme.ui(11, .semibold)).foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(model.recents) { project in
                        ProjectRow(model: model, project: project)
                    }
                    if model.recents.isEmpty {
                        Text(model.projects.isEmpty ? "No projects yet." : "Every project is archived. Find them under Projects.")
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.chrome)
    }
}

/// One of the sidebar's places: an icon, a name and, on hover, its shortcut.
private struct NavRow: View {
    var icon: String
    var title: String
    var shortcut: String?
    var selected = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                Text(title)
                    .font(Theme.ui(13, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let shortcut, hovering {
                    Text(shortcut).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.fill : hovering ? Theme.fillSubtle : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
    }
}

/// A recent project: its icon, its name, and whether it is working or
/// waiting on the person.
struct ProjectRow: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @State private var hovering = false

    var body: some View {
        let selected = model.page == .project && model.selected?.id == project.id
        Button {
            model.show(project: project.id)
        } label: {
            HStack(spacing: 9) {
                ProjectIcon(name: project.state.settings.icon, size: 18,
                            tint: project.isArchived ? Theme.textTertiary : ModelBadge.tint(project.state.coordinator.model))
                Text(project.name).font(Theme.ui(13, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.textPrimary : project.isArchived ? Theme.textTertiary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !project.busy.isEmpty {
                    ProgressView().controlSize(.mini)
                }
                if project.waitingCount > 0 {
                    Text("\(project.waitingCount)")
                        .font(Theme.ui(10, .bold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.needsYou))
                        .help("Waiting on you")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.fill : hovering ? Theme.fillSubtle : Color.clear))
            .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu { ProjectMenu(model: model, project: project) }
    }
}

/// What right-clicking a project offers, in the sidebar and on Projects.
struct ProjectMenu: View {
    var model: ProjectsModel
    var project: ProjectHandle

    var body: some View {
        Button("Open") { model.show(project: project.id) }
        Button("Project Settings…") {
            model.show(project: project.id)
            NotificationCenter.default.post(name: .meshvyProjectSettings, object: nil)
        }
        Divider()
        Button(project.isArchived ? "Restore Project" : "Archive Project") {
            model.setArchived(!project.isArchived, project: project)
        }
    }
}
