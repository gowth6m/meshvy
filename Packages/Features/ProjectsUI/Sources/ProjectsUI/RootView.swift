import AppKit
import DesignSystem
import ProjectKit
import SwiftUI
import UpdateKit

extension Notification.Name {
    public static let meshvyNewProject = Notification.Name("meshvy.newProject")
    public static let meshvyProjectSettings = Notification.Name("meshvy.projectSettings")
    public static let meshvyCheckForUpdates = Notification.Name("meshvy.checkForUpdates")
    public static let meshvyNextWaiting = Notification.Name("meshvy.nextWaiting")
}

/// The window: projects down the side, the open project beside them.
public struct ProjectsRootView: View {
    var model: ProjectsModel
    var updates: UpdateService

    @State private var showNewProject = false
    @State private var settingsFor: ProjectHandle?
    @State private var settingsTab: ProjectSettingsTab = .general
    @State private var showUpdate = false
    @AppStorage(AppTheme.defaultsKey) private var theme: AppTheme = .system

    public init(model: ProjectsModel, updates: UpdateService) {
        self.model = model
        self.updates = updates
    }

    public var body: some View {
        NavigationSplitView {
            Sidebar(model: model, newProject: { showNewProject = true })
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if let project = model.selected {
                ProjectView(model: model, project: project, openSettings: { tab in
                    settingsTab = tab
                    settingsFor = project
                })
                    .id(project.id)
            } else {
                Welcome(newProject: { showNewProject = true })
            }
        }
        .background(Theme.canvas)
        .tint(Theme.accent)
        .sheet(isPresented: $showNewProject) { NewProjectSheet(model: model) }
        .sheet(item: $settingsFor) { ProjectSettingsView(model: model, project: $0, tab: settingsTab) }
        .sheet(isPresented: $showUpdate) { UpdateSheet(updates: updates) }
        .overlay(alignment: .bottom) { ErrorBanner(model: model) }
        .onReceive(NotificationCenter.default.publisher(for: .meshvyNewProject)) { _ in showNewProject = true }
        .onReceive(NotificationCenter.default.publisher(for: .meshvyProjectSettings)) { note in
            settingsTab = (note.object as? String).flatMap(ProjectSettingsTab.init(rawValue:)) ?? .general
            settingsFor = model.selected
        }
        .onReceive(NotificationCenter.default.publisher(for: .meshvyCheckForUpdates)) { _ in
            updates.check(announceNoUpdate: true)
            showUpdate = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .meshvyNextWaiting)) { _ in model.openNextWaiting() }
        .onAppear { NSApp.appearance = theme.appearance }
        .onChange(of: theme) { _, theme in NSApp.appearance = theme.appearance }
        .onChange(of: updates.availableRelease) { _, release in
            if release != nil { showUpdate = true }
        }
    }
}

private struct Sidebar: View {
    var model: ProjectsModel
    var newProject: () -> Void
    @State private var showArchived = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandMark(size: 20)
                Text("Meshvy").font(Theme.ui(14, .bold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button(action: newProject) {
                    Image(systemName: "plus")
                }
                .pointingHandCursor()
                .buttonStyle(.borderless)
                .help("New project (⇧⌘N)")
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PROJECTS").font(Theme.ui(9.5, .heavy)).tracking(0.7).foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 8).padding(.bottom, 4)
                    ForEach(model.active) { project in
                        ProjectRow(model: model, project: project)
                    }
                    if model.active.isEmpty {
                        Text(model.projects.isEmpty ? "No projects yet." : "Every project is archived.")
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary).padding(8)
                    }
                    if !model.archived.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { showArchived.toggle() }
                        } label: {
                            HStack(spacing: 4) {
                                Text("ARCHIVED").font(Theme.ui(9.5, .heavy)).tracking(0.7)
                                Image(systemName: showArchived ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                                Spacer()
                                Text("\(model.archived.count)").font(Theme.ui(10))
                            }
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        if showArchived {
                            ForEach(model.archived) { project in
                                ProjectRow(model: model, project: project)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.chrome)
    }
}

private struct ProjectRow: View {
    var model: ProjectsModel
    var project: ProjectHandle

    var body: some View {
        let selected = model.selected?.id == project.id
        Button {
            model.selectedProjectID = project.id
            model.openThreadID = nil
        } label: {
            HStack(spacing: 8) {
                ProjectIcon(name: project.state.settings.icon, size: 20,
                            tint: project.isArchived ? Theme.textTertiary : ModelBadge.tint(project.state.coordinator.model))
                Text(project.name).font(Theme.ui(12.5, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.textPrimary : project.isArchived ? Theme.textTertiary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer()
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
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.fill : Color.clear))
            .contentShape(Rectangle())
        }
        .pointingHandCursor()
        .buttonStyle(.plain)
        .contextMenu {
            Button("Project Settings…") {
                model.selectedProjectID = project.id
                NotificationCenter.default.post(name: .meshvyProjectSettings, object: nil)
            }
            Button(project.isArchived ? "Restore Project" : "Archive Project") {
                model.setArchived(!project.isArchived, project: project)
            }
        }
    }
}

private struct Welcome: View {
    var newProject: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            BrandMark(size: 56)
            Text("Projects on any model").font(Theme.ui(20, .bold)).foregroundStyle(Theme.textPrimary)
            Text("Talk to a coordinator. It starts a thread for each piece of work, and each one can run on Claude, GPT, Gemini or any model you have a key for.")
                .font(Theme.ui(13)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            PrimaryButton(title: "New Project", action: newProject)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

private struct ErrorBanner: View {
    var model: ProjectsModel

    var body: some View {
        if let error = model.lastError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.dirty)
                Text(error).font(Theme.ui(12)).foregroundStyle(Theme.textPrimary).lineLimit(3)
                Button {
                    model.lastError = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .pointingHandCursor()
                .buttonStyle(.borderless)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceRaised))
            .padding(16)
        }
    }
}

/// What is in the new version, and one button to take it.
struct UpdateSheet: View {
    var updates: UpdateService
    @Environment(\.dismiss) private var dismiss

    private var release: UpdateService.Release? { updates.availableRelease }

    var body: some View {
        SheetFrame(title: release.map { "Meshvy \($0.version) is available" } ?? "Updates", subtitle: subtitle) {
            VStack(alignment: .leading, spacing: 14) {
                switch updates.state {
                case .checking:
                    ProgressView().controlSize(.small)
                case .downloading(let fraction):
                    ProgressView(value: fraction).tint(Theme.accent)
                    Text("Downloading… \(Int(fraction * 100))%").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.ui(11.5)).foregroundStyle(Theme.dirty)
                        .fixedSize(horizontal: false, vertical: true)
                case .upToDate:
                    Label("You are on the latest version.", systemImage: "checkmark.circle.fill")
                        .font(Theme.ui(11.5)).foregroundStyle(Theme.clean)
                default:
                    EmptyView()
                }
                if let release, !release.notes.isEmpty {
                    Text(release.notes)
                        .font(Theme.ui(11.5)).foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } footer: {
            Spacer()
            SecondaryButton(title: release == nil ? "Close" : "Not Now") {
                updates.dismiss()
                dismiss()
            }
            if release != nil {
                PrimaryButton(title: "Install and Restart", isEnabled: !updates.isBusy) { updates.installAndRestart() }
            } else {
                PrimaryButton(title: "Check Again", isEnabled: !updates.isBusy) { updates.check(announceNoUpdate: true) }
            }
        }
    }

    private var subtitle: String {
        let current = UpdateService.currentVersion.map { "You have \($0)." } ?? "Development build."
        guard let release else { return current }
        return current + String(format: "  Download is %.1f MB.", Double(release.sizeBytes) / 1_000_000)
    }
}
