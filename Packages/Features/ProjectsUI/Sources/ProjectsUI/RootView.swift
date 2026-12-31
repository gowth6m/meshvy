import AppKit
import DesignSystem
import ProjectKit
import SwiftUI
import UpdateKit

extension Notification.Name {
    public static let openconvoyNewProject = Notification.Name("openconvoy.newProject")
    public static let openconvoyProjectSettings = Notification.Name("openconvoy.projectSettings")
    /// Opens Settings; the object can name an `AppSettingsTab` raw value.
    public static let openconvoyAppSettings = Notification.Name("openconvoy.appSettings")
    public static let openconvoyCheckForUpdates = Notification.Name("openconvoy.checkForUpdates")
    public static let openconvoyNextWaiting = Notification.Name("openconvoy.nextWaiting")
    public static let openconvoySearch = Notification.Name("openconvoy.search")
    public static let openconvoyToggleSidebar = Notification.Name("openconvoy.toggleSidebar")
    public static let openconvoyBack = Notification.Name("openconvoy.back")
    public static let openconvoyForward = Notification.Name("openconvoy.forward")
    public static let openconvoyTogglePanel = Notification.Name("openconvoy.togglePanel")
    public static let openconvoyNewThread = Notification.Name("openconvoy.newThread")
    public static let openconvoyShortcuts = Notification.Name("openconvoy.shortcuts")
}

/// The window: the sidebar with its places and recent projects, then the
/// open project's chat and threads. All three columns can be resized.
public struct ProjectsRootView: View {
    var model: ProjectsModel
    var updates: UpdateService

    @State private var showNewProject = false
    @State private var showSearch = false
    @State private var searchQuery = ""
    @State private var settingsFor: ProjectHandle?
    @State private var settingsTab: ProjectSettingsTab = .general
    @State private var showAppSettings = false
    @State private var appSettingsTab: AppSettingsTab = .appearance
    @State private var showUpdate = false
    @State private var showShortcuts = false
    @AppStorage(AppTheme.defaultsKey) private var theme: AppTheme = .system
    @AppStorage("openconvoy.sidebarVisible") private var sidebarVisible = true
    @AppStorage("openconvoy.sidebarWidth") private var sidebarWidth: Double = 248
    /// The width while the divider is dragged; saved when the drag ends.
    @State private var draggedSidebarWidth: CGFloat?
    @State private var fullScreen = false

    static let sidebarRange: ClosedRange<CGFloat> = 200...480

    public init(model: ProjectsModel, updates: UpdateService) {
        self.model = model
        self.updates = updates
    }

    public var body: some View {
        let width = min(max(draggedSidebarWidth ?? CGFloat(sidebarWidth), Self.sidebarRange.lowerBound), Self.sidebarRange.upperBound)
        let lights = fullScreen ? WindowChrome.fullScreenInset : WindowChrome.trafficLights
        HStack(spacing: 0) {
            if sidebarVisible, BenchSwitch.isOff("sidebar") {
                Color.clear.frame(width: width)
                ColumnDivider(width: width, range: Self.sidebarRange, grows: .trailing,
                              onChange: { draggedSidebarWidth = $0 },
                              onEnd: { sidebarWidth = Double($0); draggedSidebarWidth = nil })
            } else if sidebarVisible {
                Sidebar(model: model, newProject: { showNewProject = true },
                        search: { withAnimation(.easeOut(duration: 0.14)) { showSearch = true } },
                        close: toggleSidebar)
                    .frame(width: width)
                    .transition(.move(edge: .leading))
                ColumnDivider(width: width, range: Self.sidebarRange, grows: .trailing,
                              onChange: { draggedSidebarWidth = $0 },
                              onEnd: { sidebarWidth = Double($0); draggedSidebarWidth = nil })
            }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
                .environment(\.titlebarInset, sidebarVisible ? 0 : lights + TitlebarControls.closedWidth)
                .overlay(alignment: .topLeading) {
                    if !sidebarVisible {
                        TitlebarControls(model: model, sidebarOpen: false, toggleSidebar: toggleSidebar)
                            .frame(height: WindowChrome.barHeight)
                            .padding(.leading, lights)
                    }
                }
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.trafficLightsInset, lights)
        .background(WindowChrome())
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            fullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            fullScreen = false
        }
        .tint(Theme.accent)
        .background { RecentProjectShortcuts(model: model) }
        // Split out so the compiler can type-check the chain in time.
        .apply { sheets($0) }
        .overlay(alignment: .bottom) { ErrorBanner(model: model) }
        .overlay {
            if showSearch {
                SearchOverlay(model: model, query: searchQuery) {
                    withAnimation(.easeOut(duration: 0.12)) { showSearch = false }
                }
            }
        }
        .apply { opensDialogs($0) }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyNextWaiting)) { _ in model.openNextWaiting() }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoySearch)) { note in
            // ⌘K again closes it. The note can carry a query to start from.
            searchQuery = note.object as? String ?? ""
            withAnimation(.easeOut(duration: 0.14)) { showSearch.toggle() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyToggleSidebar)) { _ in toggleSidebar() }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyBack)) { _ in model.goBack() }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyForward)) { _ in model.goForward() }
        .onChange(of: model.location) { old, new in model.moved(from: old, to: new) }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyTogglePanel)) { _ in togglePanel() }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyNewThread)) { _ in startThread() }
        .onReceive(NotificationCenter.default.publisher(for: .openconvoyShortcuts)) { _ in showShortcuts = true }
        .onAppear { NSApp.appearance = theme.appearance }
        .onChange(of: theme) { _, theme in NSApp.appearance = theme.appearance }
        .onChange(of: updates.availableRelease) { _, release in
            if release != nil { showUpdate = true }
        }
    }

    /// The menu commands that open a dialog: New project, the two settings
    /// dialogs and Check for Updates.
    private func opensDialogs(_ content: some View) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .openconvoyNewProject)) { _ in showNewProject = true }
            .onReceive(NotificationCenter.default.publisher(for: .openconvoyProjectSettings)) { note in
                settingsTab = (note.object as? String).flatMap(ProjectSettingsTab.init(rawValue:)) ?? .general
                settingsFor = model.selected
            }
            .onReceive(NotificationCenter.default.publisher(for: .openconvoyAppSettings)) { note in
                appSettingsTab = (note.object as? String).flatMap(AppSettingsTab.init(rawValue:)) ?? .appearance
                showAppSettings = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .openconvoyCheckForUpdates)) { _ in
                updates.check(announceNoUpdate: true)
                showUpdate = true
            }
    }

    /// The window's sheets. Every sheet closes when you click the window
    /// behind it, as popovers do.
    private func sheets(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showNewProject) { NewProjectSheet(model: model).closesOnOutsideClick() }
            .sheet(item: $settingsFor) {
                ProjectSettingsView(model: model, project: $0, tab: settingsTab).closesOnOutsideClick()
            }
            .sheet(isPresented: $showAppSettings) {
                AppSettingsView(model: model, tab: appSettingsTab).closesOnOutsideClick()
            }
            .sheet(isPresented: $showUpdate) {
                UpdateSheet(updates: updates).closesOnOutsideClick {
                    updates.dismiss()
                    showUpdate = false
                }
            }
            .sheet(isPresented: $showShortcuts) { ShortcutsSheet().closesOnOutsideClick() }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.page {
        case .projects:
            ProjectsPage(model: model, newProject: { showNewProject = true })
        case .plugins:
            PluginsPage()
        case .project:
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
    }

    private func toggleSidebar() {
        withAnimation(.easeOut(duration: 0.18)) { sidebarVisible.toggle() }
    }

    /// ⌥⌘B: hide the threads and context panel, or bring it back beside the chat.
    private func togglePanel() {
        guard model.page == .project, model.selected != nil else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            model.panelLayout = model.panelLayout == .hidden ? .split : .hidden
        }
    }

    /// ⌘T: the panel's "Start a thread" popover, showing the panel first if needed.
    private func startThread() {
        guard let project = model.selected, !project.isArchived else { return }
        model.page = .project
        if model.panelLayout == .hidden {
            withAnimation(.easeOut(duration: 0.18)) { model.panelLayout = .split }
        }
        model.startingThread = true
    }
}

/// ⌘1 to ⌘9 open the recent projects in the sidebar, top to bottom. The
/// buttons are invisible and sit behind the window's content: they are only
/// there to hold the shortcuts.
private struct RecentProjectShortcuts: View {
    var model: ProjectsModel

    var body: some View {
        let recents = model.recents
        ZStack {
            ForEach(1...9, id: \.self) { number in
                Button(AppShortcut.recent(number).title) {
                    guard recents.indices.contains(number - 1) else { return }
                    model.show(project: recents[number - 1].id)
                }
                .keyboardShortcut(AppShortcut.recent(number))
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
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
                .help("Dismiss")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassSurface(cornerRadius: 14, prominence: .thick)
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
        SheetFrame(title: release.map { "OpenConvoy \($0.version) is available" } ?? "Updates", subtitle: subtitle) {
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

private extension View {
    /// Hands the view to a function, so a long modifier chain can be split.
    func apply<V: View>(_ transform: (Self) -> V) -> V { transform(self) }
}
