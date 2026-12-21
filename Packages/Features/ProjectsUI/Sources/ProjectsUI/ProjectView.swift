import DesignSystem
import ProjectKit
import SwiftUI

/// One project: the coordinator's chat on the left, its threads on the right.
struct ProjectView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var openSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            HSplitView {
                ChatView(
                    model: model,
                    project: project,
                    conversationID: Conversation.coordinatorID,
                    placeholder: "Ask the coordinator…"
                )
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)

                OverviewPane(model: model, project: project)
                    .frame(minWidth: 320, idealWidth: 420, maxWidth: 640, maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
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
            Text("Coordinator").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
            ModelMenu(model: model, current: project.state.coordinator.model) { choice in
                model.setModel(choice, for: Conversation.coordinatorID, in: project)
            }
            Button(action: openSettings) {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Project settings")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.chrome)
    }
}
