import AppKit
import DesignSystem
import ProjectKit
import ProjectsUI
import SwiftUI
import UpdateKit

/// Two programs in one binary. `OpenConvoy mcp …` is the stdio MCP server a CLI
/// agent starts to reach its project's tools; anything else is the app.
@main
@MainActor
enum Entry {
    static func main() {
        if let server = MCPServer(arguments: CommandLine.arguments) {
            server.run()
            exit(0)
        }
        if !DevTools.isRunning {
            LegacyBundle.moveToNewName()
            LegacyFolders.migrate()
        }
        MeshvyApp.main()
    }
}

struct MeshvyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("OpenConvoy") {
            ProjectsRootView(model: AppModel.projects, updates: AppModel.updates)
                .frame(minWidth: 980, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { MeshvyCommands() }
    }
}

/// What the window and the menus share.
@MainActor
enum AppModel {
    static let projects: ProjectsModel = {
        if DevTools.isRunning {
            let library = ProjectLibrary(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("meshvy-devtools-\(ProcessInfo.processInfo.processIdentifier)"))
            return ProjectsModel(library: library, demo: true)
        }
        return ProjectsModel()
    }()
    static let updates = UpdateService()
}

struct MeshvyCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { post(.meshvyCheckForUpdates) }
            Divider()
            Button("Uninstall OpenConvoy…") { Uninstaller.run() }
        }
        // Settings opens as a dialog over the window, like Project settings,
        // not as a separate Settings window.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { post(.meshvyAppSettings) }
                .keyboardShortcut(.settings)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { post(.meshvyNewProject) }
                .keyboardShortcut(.newProject)
            Button("Project Settings…") { post(.meshvyProjectSettings) }
                .keyboardShortcut(.projectSettings)
            Button("Search…") { post(.meshvySearch) }
                .keyboardShortcut(.search)
        }
        CommandGroup(replacing: .sidebar) {
            Button("Toggle Sidebar") { post(.meshvyToggleSidebar) }
                .keyboardShortcut(.toggleSidebar)
            Button("Toggle Threads Panel") { post(.meshvyTogglePanel) }
                .keyboardShortcut(.togglePanel)
            Divider()
            Button("Back") { post(.meshvyBack) }
                .keyboardShortcut(.goBack)
            Button("Forward") { post(.meshvyForward) }
                .keyboardShortcut(.goForward)
        }
        CommandGroup(after: .toolbar) {
            // The same setting as Settings ▸ Appearance ▸ Text size.
            Button("Make Text Bigger") { TextSize.shared.grow() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Make Text Smaller") { TextSize.shared.shrink() }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Text Size") { TextSize.shared.reset() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }
        CommandMenu("Threads") {
            Button("Start a Thread…") { post(.meshvyNewThread) }
                .keyboardShortcut(.newThread)
            Button("Next Thread Waiting on Me") { post(.meshvyNextWaiting) }
                .keyboardShortcut(.nextWaiting)
            Button("Show or Hide Terminal") { post(.meshvyToggleTerminal) }
                .keyboardShortcut(.toggleTerminal)
            Divider()
            Button("Refresh Model List") { MainActor.assumeIsolated { AppModel.projects.refreshCatalog() } }
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { post(.meshvyShortcuts) }
                .keyboardShortcut(.shortcuts)
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // One window, no tabs: macOS would otherwise add tab items that
        // compete with ⌘T (Start a Thread).
        NSWindow.allowsAutomaticWindowTabbing = false
        let stored = UserDefaults.standard.string(forKey: AppTheme.defaultsKey).flatMap(AppTheme.init(rawValue:))
        NSApp.appearance = (stored ?? .system).appearance
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        MainActor.assumeIsolated {
            if DevTools.run(arguments: CommandLine.arguments) { return }
            AppModel.projects.load()
            AppModel.updates.check()
            UpdateService.finishRelaunchIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // Hang up thread terminals, so their shells' children don't outlive OpenConvoy.
        MainActor.assumeIsolated { ThreadTerminals.shared.stopAll() }
        // Dev servers started from a thread's Run button live in their own
        // process groups, so they would outlive the app.
        ActionRunner.stopEverything()
    }
}

/// Opens the bundled uninstaller in Terminal, where its questions about
/// leftover worktrees can be read and answered.
enum Uninstaller {
    static func run() {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/uninstall.sh")
        guard FileManager.default.isExecutableFile(atPath: bundled.path) else {
            alert("No uninstaller in this build", "Run Scripts/uninstall.sh from the repository instead.")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", bundled.path]
        do {
            try process.run()
        } catch {
            alert("Could not open Terminal", "Run this yourself:\n\(bundled.path)")
        }
    }

    private static func alert(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}
