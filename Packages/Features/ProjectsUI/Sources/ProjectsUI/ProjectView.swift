import DesignSystem
import ProjectKit
import SwiftUI

/// One project: the coordinator's chat on the left, its threads on the right.
struct ProjectView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var openSettings: (ProjectSettingsTab) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            if project.isArchived { archivedBanner }
            HSplitView {
                if model.panelLayout != .expanded {
                    ChatView(
                        model: model,
                        project: project,
                        conversationID: Conversation.coordinatorID,
                        placeholder: "Ask the coordinator…"
                    )
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.canvas)
                }

                if model.panelLayout != .hidden {
                    OverviewPane(model: model, project: project)
                        .frame(minWidth: 320, idealWidth: 420,
                               maxWidth: model.panelLayout == .expanded ? .infinity : 640, maxHeight: .infinity)
                }
            }
        }
        // Opening a thread from the chat brings a closed panel back.
        .onChange(of: model.openThreadID) { _, thread in
            if thread != nil, model.panelLayout == .hidden { model.panelLayout = .split }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ProjectIcon(name: project.state.settings.icon, size: 28, tint: ModelBadge.tint(project.state.coordinator.model))
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                if !project.state.settings.goal.isEmpty {
                    Text(project.state.settings.goal).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            Spacer()
            ActivityLine(
                activity: project.activities[Conversation.coordinatorID],
                running: project.busy.contains(Conversation.coordinatorID)
            )
            if model.panelLayout == .hidden {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { model.panelLayout = .split }
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .pointingHandCursor()
                .buttonStyle(.borderless)
                .help("Show threads and context")
            }
            Button { openSettings(.general) } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .pointingHandCursor()
            .buttonStyle(.borderless)
            .help("Project settings")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.chrome)
    }

    private var archivedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox").foregroundStyle(Theme.textTertiary)
            Text("This project is archived. Messages you send wait until you restore it.")
                .font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Button("Restore") { model.setArchived(false, project: project) }
                .buttonStyle(.link)
                .font(Theme.ui(12, .medium))
                .pointingHandCursor()
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(Theme.fillSubtle)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}
