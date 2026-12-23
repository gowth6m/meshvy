import DesignSystem
import ProjectKit
import SwiftUI

/// One project: the coordinator's chat on the left, its threads on the right.
struct ProjectView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var openSettings: (ProjectSettingsTab) -> Void
    @Environment(\.titlebarInset) private var titlebarInset
    @AppStorage("meshvy.threadsWidth") private var threadsWidth: Double = 420

    /// The chat keeps at least this much; the threads panel takes the rest.
    static let chatMinimum: CGFloat = 320
    static let threadsMinimum: CGFloat = 280

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            if project.isArchived { archivedBanner }
            GeometryReader { geometry in
                let maximum = max(Self.threadsMinimum, geometry.size.width - Self.chatMinimum - 1)
                let width = min(max(CGFloat(threadsWidth), Self.threadsMinimum), maximum)
                HStack(spacing: 0) {
                    ChatView(
                        model: model,
                        project: project,
                        conversationID: Conversation.coordinatorID,
                        placeholder: "Ask the coordinator…"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.canvas)

                    ColumnDivider(width: width, range: Self.threadsMinimum...maximum, grows: .leading) {
                        threadsWidth = Double($0)
                    }

                    OverviewPane(model: model, project: project)
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                }
            }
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
            Button { openSettings(.general) } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .pointingHandCursor()
            .buttonStyle(.borderless)
            .help("Project settings")
        }
        .padding(.horizontal, 16)
        .padding(.leading, titlebarInset)
        .frame(height: WindowChrome.barHeight)
        .background(WindowDragArea())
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
