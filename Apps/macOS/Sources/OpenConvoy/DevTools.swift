import AppKit
import DesignSystem
import ProjectKit
import ProjectsUI
import SwiftUI

/// Harnesses run against the shipped binary, by CI and `Scripts/make-shots.sh`.
/// Each prints "<NAME> OK" and exits 0, or says what broke and exits 1.
///
///     OpenConvoy --mcptest                        the `OpenConvoy mcp` bridge, end to end
///     OpenConvoy --snapshot out.png [--thread ID] [--page projects]
///                                [--panel context|expanded|hidden] [--sidebar-closed]
///                                [--search QUERY] [-openconvoy.snapshotTerminal YES]
///                                             the window, on the demo project
///     OpenConvoy --snapshot-settings out.png [--tab accounts]
///                                             Settings, on the demo accounts, on one page
///     OpenConvoy --snapshot-project-settings out.png [--tab usage]
///                                             Project settings for the demo project, on one page
///     OpenConvoy --snapshot-new-project out.png   the New project window
///     OpenConvoy --snapshot-repo-picker out.png   the GitHub repository picker
///     OpenConvoy --snapshot-github-sign-in out.png  Sign in with GitHub, waiting on its code
///     OpenConvoy --snapshot-diff out.png          a thread's diff, with a comment
///
/// Add `-openconvoy.theme light` or `dark` to pick the theme for one run: an
/// argument of that form overrides the saved setting without changing it.
/// `-openconvoy.textScale 1.4` does the same for the text size (0.8 to 1.4).
/// `--sidebar-closed` draws the window with its sidebar closed, and `--search`
/// with the ⌘K palette open on QUERY (pass "" for the empty palette).
@MainActor
enum DevTools {
    static var isRunning: Bool {
        let arguments = CommandLine.arguments
        return ["--mcptest", "--snapshot", "--snapshot-settings", "--snapshot-project-settings", "--snapshot-new-project",
                "--snapshot-repo-picker", "--snapshot-github-sign-in", "--snapshot-diff", "--resize-bench"]
            .contains(where: arguments.contains)
    }

    /// Runs the harness the arguments ask for; false when they ask for none.
    static func run(arguments: [String]) -> Bool {
        // The snapshots draw through `cacheDisplay`, which cannot draw Liquid
        // Glass, so they show the frosted look macOS 14 and 15 get.
        GlassSettings.forceFallback = true
        if arguments.contains("--resize-bench") {
            // Timed as shipped, real Liquid Glass where the system has it,
            // unless `-openconvoy.benchFallbackGlass YES` asks for the
            // frosted look macOS 14 and 15 get.
            GlassSettings.forceFallback = UserDefaults.standard.bool(forKey: "openconvoy.benchFallbackGlass")
            // `--resize-bench N`, never a bare flag: AppKit takes an
            // argument that is not the value of a flag as a file to open,
            // and SwiftUI then opens no window at all.
            ResizeBench.run(messages: value("--resize-bench", in: arguments).flatMap(Int.init) ?? 120)
            return true
        }
        if arguments.contains("--mcptest") {
            MCPTest.run()
            return true
        }
        if let path = value("--snapshot-project-settings", in: arguments) {
            Snapshot.window(to: path, title: "Project settings") { model in
                AnyView(ProjectWindows.settings(model: model, tab: value("--tab", in: arguments) ?? "general"))
            }
            return true
        }
        if let path = value("--snapshot-diff", in: arguments) {
            Snapshot.window(to: path, title: "Changes") { model in AnyView(ProjectWindows.diff(model: model)) }
            return true
        }
        if let path = value("--snapshot-new-project", in: arguments) {
            Snapshot.window(to: path, title: "New project") { model in AnyView(ProjectWindows.newProject(model: model)) }
            return true
        }
        if let path = value("--snapshot-repo-picker", "--snapshot-github-sign-in", in: arguments) {
            Snapshot.window(to: path, title: "Repositories") { model in AnyView(ProjectWindows.repositoryPicker(model: model)) }
            return true
        }
        if let path = value("--snapshot-github-sign-in", in: arguments) {
            Snapshot.window(to: path, title: "Settings") { model in AnyView(ProjectWindows.githubSignIn(model: model)) }
            return true
        }
        if let path = value("--snapshot-settings", in: arguments) {
            let tab = value("--tab", in: arguments).flatMap(AppSettingsTab.init(rawValue:)) ?? .appearance
            Snapshot.window(to: path, title: "Settings") { model in AnyView(AppSettingsView(model: model, tab: tab)) }
            return true
        }
        if let path = value("--snapshot", in: arguments) {
            if arguments.contains("--sidebar-closed") {
                // For this run only: the argument domain is never saved.
                var overrides = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                overrides["openconvoy.sidebarVisible"] = false
                UserDefaults.standard.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
            }
            Snapshot.run(to: path, thread: value("--thread", in: arguments),
                         page: value("--page", in: arguments).flatMap(SidebarPage.init(rawValue:)) ?? .project,
                         panel: value("--panel", in: arguments),
                         search: value("--search", in: arguments),
                         terminal: UserDefaults.standard.bool(forKey: "openconvoy.snapshotTerminal"))
            return true
        }
        return false
    }

    static func value(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    nonisolated static func fail(_ message: String) -> Never {
        print("FAILED: \(message)")
        exit(1)
    }
}

/// Starts this binary as `mcp`, the way Claude Code or Codex would, and
/// checks a tool call travels through the socket to the app and back.
enum MCPTest {
    static func run() {
        let socket = FileManager.default.temporaryDirectory
            .appendingPathComponent("openconvoy-mcptest-\(ProcessInfo.processInfo.processIdentifier).sock").path
        let server = ToolBridgeServer(path: socket) { request in
            ToolOutput("echo \(request.conversation) \(request.name) \(request.input["text"]?.string ?? "")")
        }
        do {
            try server.start()
        } catch {
            DevTools.fail("bridge did not start: \(error)")
        }

        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
            process.arguments = MCPServer.arguments(socket: socket, conversation: "t-test", coordinator: false)
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            do {
                try process.run()
            } catch {
                DevTools.fail("could not start mcp: \(error)")
            }
            let lines = [
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"post_message","arguments":{"text":"hello","update_type":"result"}}}"#,
            ]
            input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            server.stop()

            let text = String(decoding: data, as: UTF8.self)
            let replies = text.split(separator: "\n")
            guard replies.count == 3 else { DevTools.fail("expected 3 replies, got \(replies.count):\n\(text)") }
            guard replies[1].contains("\"post_message\""), replies[1].contains("\"update_checklist\"") else {
                DevTools.fail("tools/list is missing thread tools:\n\(replies[1])")
            }
            guard replies[2].contains("echo t-test post_message hello") else {
                DevTools.fail("the call did not reach the app:\n\(replies[2])")
            }
            print("MCPTEST OK")
            exit(0)
        }
    }
}

/// Draws the window on the demo project and saves it as a PNG.
@MainActor
enum Snapshot {
    static func run(to path: String, thread: String?, page: SidebarPage = .project, panel: String? = nil,
                    search: String? = nil, terminal: Bool = false) {
        let model = AppModel.projects
        model.loadDemo(Demo.projects(), busy: Demo.busy, queued: Demo.queued)
        model.openThreadID = thread
        model.page = page
        switch panel {
        case "context":
            model.panelTab = .context
            if let project = model.selected { Demo.writeMemory(to: project.memory) }
        case "expanded": model.panelLayout = .expanded
        case "hidden": model.panelLayout = .hidden
        default: break
        }
        // The window a person gets, not whatever fits the CI runner's screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 1440, height: 900))
                if let search {
                    NotificationCenter.default.post(name: .openconvoySearch, object: search)
                }
                // Opened once the window is up, as a person would, so the
                // shell starts in a laid-out drawer.
                if terminal, let thread, let project = model.selected {
                    print("terminal: opening with \(NSApp.windows.count) window(s)")
                    fflush(stdout)
                    ThreadTerminals.shared.demo = true
                    ThreadTerminals.shared.setOpen(true, project: project.id, thread: thread)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (terminal ? 3.5 : 2.5)) {
            MainActor.assumeIsolated { capture(to: path) }
        }
    }

    /// One of the project windows on the demo project, in a window of its own.
    static func window(to path: String, title: String, content: (ProjectsModel) -> AnyView) {
        let model = AppModel.projects
        model.loadDemo(Demo.projects(), busy: Demo.busy)
        NSApp.windows.forEach { $0.orderOut(nil) }
        let host = NSHostingView(rootView: content(model))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { capture(to: path, window: window) }
        }
    }

    private static func capture(to path: String, window chosen: NSWindow? = nil) {
        guard let window = chosen ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let view = window.contentView?.superview ?? window.contentView else {
            let windows = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
            DevTools.fail("no window to capture; windows: \(windows)")
        }
        // Drawn at 2x whatever the runner's display is, so it reads like a
        // Retina screenshot rather than a 1x capture.
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * scale),
            pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            DevTools.fail("could not make a bitmap")
        }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { DevTools.fail("could not encode the PNG") }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            DevTools.fail("could not write \(path): \(error)")
        }
        print("SNAPSHOT OK \(path)")
        exit(0)
    }
}
