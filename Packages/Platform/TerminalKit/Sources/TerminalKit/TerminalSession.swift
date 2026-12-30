import AppKit
import Foundation
import Observation
import SwiftTerm

/// The colours a terminal draws in, as 24-bit hex so callers need not import
/// SwiftTerm (its `Color` would shadow SwiftUI's).
public struct TerminalStyle: Equatable, Sendable {
    public var background: UInt32
    public var foreground: UInt32
    public var caret: UInt32
    public var selection: UInt32
    /// The sixteen ANSI colours: the eight base ones, then their bright forms.
    public var ansi: [UInt32]
    public var fontSize: CGFloat

    public init(background: UInt32, foreground: UInt32, caret: UInt32, selection: UInt32, ansi: [UInt32], fontSize: CGFloat) {
        precondition(ansi.count == 16, "A terminal palette has sixteen colours")
        self.background = background
        self.foreground = foreground
        self.caret = caret
        self.selection = selection
        self.ansi = ansi
        self.fontSize = fontSize
    }
}

/// One running shell, owned by the registry rather than by a SwiftUI view.
///
/// SwiftUI makes and drops views freely; if the terminal view were made in
/// `makeNSView`, the shell would be killed each time the drawer closed or the
/// person switched threads. It is made once here and handed back on every
/// render, so the shell lives until it exits or is stopped.
@MainActor
@Observable
public final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    public let folder: String
    @ObservationIgnored private let view: LocalProcessTerminalView
    /// The terminal, for hosting. Typed as `NSView` so view code needn't import SwiftTerm.
    public var surface: NSView { view }
    public private(set) var isRunning = true
    public private(set) var exitCode: Int32?
    /// What the shell set as the window title, such as the running command.
    public private(set) var title = ""

    @ObservationIgnored public var onExit: ((Int32?) -> Void)?

    public init(folder: String, style: TerminalStyle, environment: [String: String] = [:]) {
        self.folder = folder
        view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 240))
        super.init()
        view.processDelegate = self
        // Option types characters (# on a UK keyboard, accents), as in Terminal.app.
        view.optionAsMetaKey = false
        apply(style)

        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        env.removeAll { $0.hasPrefix("TERM_PROGRAM=") }
        env.append("TERM_PROGRAM=OpenConvoy")
        for (key, value) in environment { env.append("\(key)=\(value)") }

        // A login, interactive shell, so PATH, version managers and the
        // person's prompt behave as they do in Terminal.app.
        let shell = Self.loginShell
        view.startProcess(
            executable: shell,
            args: ["-l", "-i"],
            environment: env,
            execName: "-" + (shell as NSString).lastPathComponent,
            currentDirectory: folder
        )
    }

    public func apply(_ style: TerminalStyle) {
        view.nativeBackgroundColor = NSColor(hex: style.background)
        view.nativeForegroundColor = NSColor(hex: style.foreground)
        view.caretColor = NSColor(hex: style.caret)
        view.selectedTextBackgroundColor = NSColor(hex: style.selection)
        let font = NSFont.monospacedSystemFont(ofSize: style.fontSize, weight: .regular)
        if view.font.pointSize != font.pointSize { view.font = font }
        view.installColors(style.ansi.map(Self.terminalColor))
        view.needsDisplay = true
    }

    /// Types `text` into the shell, as if from the keyboard.
    public func send(_ text: String) {
        view.send(txt: text)
    }

    /// The visible screen as text, for tests and diagnostics.
    public var screenText: String {
        let terminal = view.getTerminal()
        return terminal.getText(
            start: Position(col: 0, row: 0),
            end: Position(col: terminal.cols - 1, row: terminal.rows - 1)
        )
    }

    /// Hangs up, as closing a Terminal window does: the shell takes its
    /// children down with it rather than leaving them running.
    public func terminate() {
        guard isRunning, let process = view.process, process.shellPid > 0 else { return }
        kill(process.shellPid, SIGHUP)
    }

    public nonisolated func processTerminated(source: TerminalView, exitCode code: Int32?) {
        // SwiftTerm passes the raw wait status; a shell that exited 1 reports 256.
        let decoded = code.map(Self.exitStatus)
        Task { @MainActor in
            self.isRunning = false
            self.exitCode = decoded
            self.onExit?(decoded)
        }
    }

    public nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in self.title = title }
    }

    public nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    public nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    /// What a shell prints as `$?` for a wait status: the exit code, or 128
    /// plus the signal for a process that was killed.
    public nonisolated static func exitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }

    private static var loginShell: String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], FileManager.default.isExecutableFile(atPath: shell) {
            return shell
        }
        return "/bin/zsh"
    }

    private static func terminalColor(_ hex: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(
            red8: UInt16((hex >> 16) & 0xFF),
            green8: UInt16((hex >> 8) & 0xFF),
            blue8: UInt16(hex & 0xFF)
        )
    }
}

/// Every live shell, by a key the caller chooses (such as project and thread).
@MainActor
@Observable
public final class TerminalRegistry {
    private var sessions: [String: TerminalSession] = [:]

    public init() {}

    public func session(_ key: String) -> TerminalSession? { sessions[key] }

    /// The running shell for `key`, starting one in `folder` if there is none.
    /// A shell that exited is replaced.
    @discardableResult
    public func start(_ key: String, folder: String, style: TerminalStyle, environment: [String: String] = [:]) -> TerminalSession {
        if let existing = sessions[key], existing.isRunning { return existing }
        let session = TerminalSession(folder: folder, style: style, environment: environment)
        sessions[key] = session
        return session
    }

    /// Stops the shell and forgets it.
    public func stop(_ key: String) {
        sessions[key]?.terminate()
        sessions[key] = nil
    }

    public func stopAll() {
        for session in sessions.values { session.terminate() }
        sessions.removeAll()
    }

    public var runningKeys: Set<String> {
        Set(sessions.filter { $0.value.isRunning }.keys)
    }
}

extension NSColor {
    fileprivate convenience init(hex: UInt32) {
        self.init(
            srgbRed: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
