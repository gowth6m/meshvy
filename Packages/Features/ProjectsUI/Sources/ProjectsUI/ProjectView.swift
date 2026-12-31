import DesignSystem
import ProjectKit
import SwiftUI

/// One project: the coordinator's chat, or the open thread, on the left; its
/// threads on the right.
struct ProjectView: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var openSettings: (ProjectSettingsTab) -> Void
    @Environment(\.titlebarInset) private var titlebarInset
    @AppStorage("openconvoy.threadsWidth") private var threadsWidth: Double = 420
    /// The width while the divider is dragged; saved when the drag ends.
    @State private var draggedThreadsWidth: CGFloat?

    /// The chat keeps at least this much; the threads panel takes the rest.
    static let chatMinimum: CGFloat = 320
    static let threadsMinimum: CGFloat = 280

    var body: some View {
        GeometryReader { geometry in
            let maximum = max(Self.threadsMinimum, geometry.size.width - Self.chatMinimum - 1)
            let width = min(max(draggedThreadsWidth ?? CGFloat(threadsWidth), Self.threadsMinimum), maximum)
            HStack(spacing: 0) {
                if model.panelLayout != .expanded {
                    VStack(spacing: 0) {
                        if let id = model.openThreadID, project.conversation(id) != nil {
                            // A thread takes the main column; its header leads
                            // back to the project chat.
                            ThreadView(model: model, project: project, threadID: id)
                                .id(id)
                                .background(Theme.canvas)
                        } else {
                            header
                            Divider().overlay(Theme.hairline)
                            if project.isArchived { archivedBanner }
                            if BenchSwitch.isOff("chat") {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                ChatView(
                                    model: model,
                                    project: project,
                                    conversationID: Conversation.coordinatorID,
                                    placeholder: "Ask the coordinator…"
                                )
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Theme.canvas)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if model.panelLayout == .split {
                    // Runs the full height of the window, through the headers.
                    ColumnDivider(width: width, range: Self.threadsMinimum...maximum, grows: .leading,
                                  onChange: { draggedThreadsWidth = $0 },
                                  onEnd: { threadsWidth = Double($0); draggedThreadsWidth = nil })
                }

                if model.panelLayout != .hidden, BenchSwitch.isOff("panel") {
                    Color.clear.frame(width: width)
                } else if model.panelLayout != .hidden {
                    OverviewPane(model: model, project: project)
                        .frame(width: model.panelLayout == .expanded ? nil : width)
                        .frame(maxWidth: model.panelLayout == .expanded ? .infinity : nil, maxHeight: .infinity)
                }
            }
        }
        .sheet(item: Binding(get: { model.diff }, set: { model.diff = $0 })) { request in
            DiffSheet(model: model, request: request)
        }
        .onChange(of: model.openThreadID) { _, thread in
            // The expanded list covers the main column, where a thread opens.
            if thread != nil, model.panelLayout == .expanded { model.panelLayout = .split }
        }
    }

    /// Over the coordinator's chat only: the project and its settings.
    private var header: some View {
        HStack(spacing: 8) {
            ProjectIcon(name: project.state.settings.icon, size: 24, tint: ModelBadge.tint(project.state.coordinator.model))
            Text(project.name).font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                .help(project.state.settings.goal)
            Spacer(minLength: 8)
            ActivityLine(
                activity: project.activities[Conversation.coordinatorID],
                running: project.busy.contains(Conversation.coordinatorID)
            )
            // One control for the project: click for settings, right-click
            // for the shortcuts the old "…" menu held.
            PanelIconButton(systemName: "gearshape", help: AppShortcut.projectSettings.help("Project settings")) { openSettings(.general) }
                .contextMenu {
                    Button("Project Settings…") { openSettings(.general) }
                    Button("Instructions and Context") {
                        model.openThreadID = nil
                        model.panelTab = .context
                        if model.panelLayout == .hidden { model.panelLayout = .split }
                    }
                    Button("Memory…") { openSettings(.memory) }
                    Button("Usage…") { openSettings(.usage) }
                    Divider()
                    Button(project.isArchived ? "Restore Project" : "Archive Project") {
                        model.setArchived(!project.isArchived, project: project)
                    }
                }
            if model.panelLayout == .hidden {
                PanelIconButton(systemName: "sidebar.right", help: AppShortcut.togglePanel.help("Show threads and context")) {
                    withAnimation(.easeOut(duration: 0.18)) { model.panelLayout = .split }
                }
            }
        }
        .padding(.leading, 14 + titlebarInset)
        .padding(.trailing, 10)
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
