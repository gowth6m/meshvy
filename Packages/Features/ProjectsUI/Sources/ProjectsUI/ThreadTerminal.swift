import AppKit
import DesignSystem
import ProjectKit
import SwiftUI
import TerminalKit

extension Notification.Name {
    /// ⌘J: show or hide the open thread's terminal.
    public static let meshvyToggleTerminal = Notification.Name("meshvy.toggleTerminal")
}

/// Every thread's shell, and which threads have their terminal drawer open.
///
/// A shell keeps running when its drawer closes or the person opens another
/// thread, so coming back finds the dev server or the half-typed command where
/// it was. Shells stop when the person stops one, or when OpenConvoy quits.
@MainActor
@Observable
public final class ThreadTerminals {
    public static let shared = ThreadTerminals()

    let registry = TerminalRegistry()
    /// Drawers that are open, by `key(project:thread:)`.
    private(set) var open: Set<String> = []
    /// Set by `-meshvy.snapshotTerminal YES`: a thread whose folder is not on this
    /// Mac (the demo project's) gets a shell in a temporary folder instead.
    public var demo = false

    static func key(project: String, thread: String) -> String { project + "/" + thread }

    func isOpen(project: String, thread: String) -> Bool {
        open.contains(Self.key(project: project, thread: thread))
    }

    public func setOpen(_ isOpen: Bool, project: String, thread: String) {
        let key = Self.key(project: project, thread: thread)
        if isOpen { open.insert(key) } else { open.remove(key) }
    }

    func toggle(project: String, thread: String) {
        setOpen(!isOpen(project: project, thread: thread), project: project, thread: thread)
    }

    func isRunning(project: String, thread: String) -> Bool {
        registry.session(Self.key(project: project, thread: thread))?.isRunning ?? false
    }

    /// Stops a thread's shell and closes its drawer.
    func stop(project: String, thread: String) {
        let key = Self.key(project: project, thread: thread)
        registry.stop(key)
        open.remove(key)
    }

    /// Hangs up every shell. The app calls this as it quits.
    public func stopAll() {
        registry.stopAll()
        open.removeAll()
    }

    /// The folder a thread's shell runs in, with `~` expanded, or nil when
    /// the thread has none or it is gone from disk.
    func folder(of thread: Conversation) -> String? {
        guard let folder = thread.folder else { return nil }
        let path = (folder as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return path
        }
        guard demo else { return nil }
        let stand = (NSTemporaryDirectory() as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        try? FileManager.default.createDirectory(atPath: stand, withIntermediateDirectories: true)
        return stand
    }
}

// MARK: - Views

/// A thread's chat with its terminal drawer under it, the drawer's height
/// dragged from its top edge.
struct ThreadTerminalSplit<Content: View>: View {
    var project: ProjectHandle
    var thread: Conversation
    @ViewBuilder var content: Content

    @AppStorage("meshvy.terminalHeight") private var storedHeight: Double = 260
    private var terminals: ThreadTerminals { .shared }

    static var minimum: CGFloat { 110 }
    /// The chat keeps at least this much above the drawer.
    static var chatMinimum: CGFloat { 180 }

    var body: some View {
        GeometryReader { geometry in
            let maximum = max(Self.minimum, geometry.size.height - Self.chatMinimum)
            let height = min(max(CGFloat(storedHeight), Self.minimum), maximum)
            // Every row is pinned to the column's width: a row that wants to
            // be wider (the composer can) must not widen the stack and slide
            // the drawer off the column.
            let width = geometry.size.width
            VStack(spacing: 0) {
                content.frame(width: width).frame(maxHeight: .infinity)
                if terminals.isOpen(project: project.id, thread: thread.id) {
                    RowDivider(height: height, range: Self.minimum...maximum) { storedHeight = Double($0) }
                        .frame(width: width)
                    TerminalDrawer(project: project, thread: thread)
                        .frame(width: width, height: height)
                        .transition(.move(edge: .bottom))
                }
            }
        }
    }
}

/// The drawer: a bar naming the folder, with its controls, over the shell.
struct TerminalDrawer: View {
    var project: ProjectHandle
    var thread: Conversation
    @Environment(\.colorScheme) private var colorScheme
    private var terminals: ThreadTerminals { .shared }

    private var key: String { ThreadTerminals.key(project: project.id, thread: thread.id) }

    var body: some View {
        let folder = terminals.folder(of: thread)
        let session = terminals.registry.session(key)
        VStack(spacing: 0) {
            bar(folder: folder, session: session)
            Divider().overlay(Theme.hairline)
            if let folder {
                if let session, session.isRunning {
                    Group {
                        if terminals.demo {
                            // The window capture can't draw the terminal's
                            // own view, so snapshots set its screen in text.
                            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                                TerminalScreenText(text: session.screenText, color: Color(hex: style.foreground))
                            }
                        } else {
                            TerminalHost(session: session)
                        }
                    }
                    .padding(.leading, 8)
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(hex: style.background))
                } else if let session {
                    exited(session)
                } else {
                    Color(hex: style.background)
                        .onAppear { start(in: folder) }
                }
            } else {
                missingFolder
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color(hex: style.background))
        .clipped()
        .onChange(of: colorScheme) { _, _ in session?.apply(style) }
        .onChange(of: TextSize.shared.factor) { _, _ in session?.apply(style) }
    }

    private func bar(folder: String?, session: TerminalSession?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(Theme.ui(11.5, .medium))
                .foregroundStyle(Theme.textSecondary)
            Text("Terminal").font(Theme.ui(12, .semibold)).foregroundStyle(Theme.textPrimary)
            if let folder {
                Text(Self.abbreviated(folder))
                    .font(Theme.mono(11)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.head)
                    .help(folder)
            }
            if let title = session?.title, !title.isEmpty, session?.isRunning == true {
                Text("· " + title)
                    .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if let folder {
                PanelIconButton(systemName: "arrow.up.forward.app", help: "Open this folder in Terminal") {
                    Self.openInTerminalApp(folder)
                }
                PanelIconButton(systemName: "arrow.clockwise", help: "Restart the shell") {
                    terminals.registry.stop(key)
                    start(in: folder)
                }
                PanelIconButton(systemName: "trash", help: "Stop the shell and close") {
                    withAnimation(.easeOut(duration: 0.16)) { terminals.stop(project: project.id, thread: thread.id) }
                }
            }
            PanelIconButton(systemName: "chevron.down", help: AppShortcut.toggleTerminal.help("Hide terminal; the shell keeps running")) {
                withAnimation(.easeOut(duration: 0.16)) { terminals.setOpen(false, project: project.id, thread: thread.id) }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 32)
        .background(Theme.chrome)
    }

    private func exited(_ session: TerminalSession) -> some View {
        VStack(spacing: 10) {
            Text(session.exitCode.map { "The shell exited with code \($0)." } ?? "The shell exited.")
                .font(Theme.ui(12.5)).foregroundStyle(Theme.textSecondary)
            Button("Start a New Shell") { start(in: session.folder) }
                .controlSize(.small)
                .pointingHandCursor()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var missingFolder: some View {
        Text(thread.folder == nil
             ? "This thread has no folder to open a terminal in."
             : "This thread's folder is no longer on this Mac.")
            .font(Theme.ui(12.5)).foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func start(in folder: String) {
        let session = terminals.registry.start(key, folder: folder, style: style, environment: [
            "OPENCONVOY_PROJECT": project.id,
            "OPENCONVOY_THREAD": thread.id,
            "MESHVY_PROJECT": project.id,
            "MESHVY_THREAD": thread.id,
        ])
        if terminals.demo { session.send("git status 2>/dev/null || ls -la\r") }
    }

    private var style: TerminalStyle {
        TerminalPalette.style(dark: colorScheme == .dark, fontSize: Theme.scaled(12))
    }

    /// `~/.openconvoy/projects/p1/threads/t1` rather than the full home path.
    static func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    static func openInTerminalApp(_ folder: String) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([URL(fileURLWithPath: folder)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Hosts the registry's terminal view, and gives it the keyboard when the
/// drawer appears so the person can type straight away.
private struct TerminalHost: NSViewRepresentable {
    var session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if session.surface.superview !== container { attach(to: container) }
    }

    /// Whatever the drawer offers. Left to itself SwiftUI would size the
    /// container to the terminal's starting 640pt frame and push the whole
    /// thread pane wider than its column.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 120))
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let surface = session.surface
        surface.removeFromSuperview()
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        container.addSubview(surface)
        DispatchQueue.main.async {
            surface.window?.makeFirstResponder(surface)
        }
    }
}

/// The terminal's visible screen as monospaced text, for snapshots.
private struct TerminalScreenText: View {
    var text: String
    var color: Color

    var body: some View {
        Text(trimmed)
            .font(Theme.mono(12))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The emulator pads every row to full width and leaves blank rows below.
    private var trimmed: String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}

/// A horizontal line that drags the height of the view under it.
private struct RowDivider: View {
    var height: CGFloat
    var range: ClosedRange<CGFloat>
    var onChange: (CGFloat) -> Void

    @State private var start: CGFloat?
    @State private var hovering = false
    @State private var cursorPushed = false

    var body: some View {
        let active = hovering || start != nil
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .overlay {
                Capsule()
                    .fill(Theme.accent.opacity(start != nil ? 0.9 : 0.6))
                    .frame(height: 3)
                    .opacity(active ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: active)
                    .allowsHitTesting(false)
            }
            .overlay {
                Color.clear
                    .frame(height: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        if inside { pushCursor() } else if start == nil { popCursor() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let from = start ?? height
                                start = from
                                // Dragging up makes the drawer taller.
                                onChange(min(max(from - value.translation.height, range.lowerBound), range.upperBound))
                            }
                            .onEnded { _ in
                                start = nil
                                if !hovering { popCursor() }
                            }
                    )
            }
            .onDisappear { popCursor() }
    }

    private func pushCursor() {
        guard !cursorPushed else { return }
        NSCursor.resizeUpDown.push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }
}

/// The terminal's colours, from the app's own palette so a shell reads as
/// part of the window in light and in dark.
enum TerminalPalette {
    static func style(dark: Bool, fontSize: CGFloat) -> TerminalStyle {
        typealias P = Theme.Palette
        if dark {
            let base: [UInt32] = [0x2B2A28, P.rose, P.sage, P.amber, P.sky, P.lilac, 0x7FB8B0, P.darkText2]
            let bright: [UInt32] = [P.darkText3] + base[1...6].map { mix($0, P.darkText, 0.25) } + [P.darkText]
            return TerminalStyle(background: P.darkChrome, foreground: P.darkText, caret: P.clay,
                                 selection: P.darkLineStrong, ansi: base + bright, fontSize: fontSize)
        }
        let base: [UInt32] = [P.lightText, P.roseDeep, P.sageDeep, P.amberDeep, P.skyDeep, P.lilacDeep, 0x3E7F77, P.lightText3]
        let bright: [UInt32] = [P.lightText2] + base[1...6].map { mix($0, 0x000000, 0.18) } + [P.lightLineStrong]
        return TerminalStyle(background: P.lightCanvas, foreground: P.lightText, caret: P.clayDeep,
                             selection: P.lightLine, ansi: base + bright, fontSize: fontSize)
    }

    /// `a` moved `amount` of the way to `b`, per channel.
    static func mix(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            return UInt32((x + (y - x) * amount).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}

/// The thread header's terminal button. A dot shows a shell is still running
/// while its drawer is hidden.
struct TerminalToggle: View {
    var project: ProjectHandle
    var thread: Conversation
    private var terminals: ThreadTerminals { .shared }

    var body: some View {
        let open = terminals.isOpen(project: project.id, thread: thread.id)
        let running = terminals.isRunning(project: project.id, thread: thread.id)
        PanelIconButton(
            systemName: "terminal",
            help: AppShortcut.toggleTerminal.help(open ? "Hide terminal" : "Open a terminal in this thread's folder")
        ) {
            withAnimation(.easeOut(duration: 0.16)) { terminals.toggle(project: project.id, thread: thread.id) }
        }
        .overlay(alignment: .topTrailing) {
            if running && !open {
                Circle().fill(Theme.idle).frame(width: 6, height: 6).offset(x: -4, y: 4)
                    .allowsHitTesting(false)
            }
        }
        .disabled(thread.folder == nil)
    }
}
