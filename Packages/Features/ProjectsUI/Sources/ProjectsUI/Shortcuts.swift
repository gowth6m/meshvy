import DesignSystem
import SwiftUI

/// One keyboard shortcut: what the menus bind, what tooltips show, and what
/// the Keyboard Shortcuts window lists, from a single place so they agree.
public struct AppShortcut: Sendable {
    public var title: String
    public var key: KeyEquivalent
    public var modifiers: EventModifiers

    public init(_ title: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) {
        self.title = title
        self.key = key
        self.modifiers = modifiers
    }

    /// The shortcut as the menus print it, such as ⌥⌘B.
    public var label: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .return: text += "↩"
        case .escape: text += "esc"
        case .tab: text += "⇥"
        case .upArrow: text += "↑"
        case .downArrow: text += "↓"
        default: text += String(key.character).uppercased()
        }
        return text
    }

    /// "Close sidebar (⌘B)", for a tooltip.
    public func help(_ text: String) -> String { "\(text) (\(label))" }
}

extension AppShortcut {
    public static let toggleSidebar = AppShortcut("Toggle sidebar", "b")
    public static let togglePanel = AppShortcut("Toggle threads panel", "b", [.command, .option])
    public static let goBack = AppShortcut("Back", "[")
    public static let goForward = AppShortcut("Forward", "]")
    public static let newProject = AppShortcut("New project", "n", [.command, .shift])
    public static let newThread = AppShortcut("Start a thread", "t")
    public static let search = AppShortcut("Search", "k")
    public static let settings = AppShortcut("Settings", ",")
    public static let projectSettings = AppShortcut("Project settings", ",", [.command, .shift])
    public static let nextWaiting = AppShortcut("Next thread waiting on me", "n", [.command, .option])
    public static let toggleTerminal = AppShortcut("Show or hide the thread's terminal", "j")
    public static let shortcuts = AppShortcut("Keyboard shortcuts", "/")
    public static let send = AppShortcut("Send message", .return, [])
    public static let newLine = AppShortcut("New line in a message", .return, .shift)
    public static let closeDialog = AppShortcut("Close a dialog", .escape, [])

    /// ⌘1 to ⌘9: the recent projects in the sidebar, top to bottom.
    public static func recent(_ number: Int) -> AppShortcut {
        AppShortcut("Open recent project \(number)", KeyEquivalent(Character(String(number))))
    }
}

extension View {
    /// Binds `shortcut` to this button.
    public func keyboardShortcut(_ shortcut: AppShortcut) -> some View {
        keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    }
}

/// ⌘/: every shortcut in the app, grouped the way the menus are.
struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct ShortcutGroup: Identifiable {
        var title: String
        var rows: [(title: String, label: String)]
        var id: String { title }
    }

    private var groups: [ShortcutGroup] {
        func row(_ shortcut: AppShortcut) -> (title: String, label: String) { (shortcut.title, shortcut.label) }
        return [
            ShortcutGroup(title: "General", rows: [
                row(.newProject), row(.search), row(.settings), row(.projectSettings), row(.shortcuts),
                row(.closeDialog),
            ]),
            ShortcutGroup(title: "Window", rows: [
                row(.toggleSidebar), row(.togglePanel), row(.goBack), row(.goForward),
                ("Open recent project 1 to 9", "⌘1 … ⌘9"),
            ]),
            ShortcutGroup(title: "Threads", rows: [
                row(.newThread), row(.nextWaiting), row(.toggleTerminal), row(.send), row(.newLine),
            ]),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Keyboard shortcuts").font(Theme.ui(16, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .help("Close (esc)")
            }
            .padding(.bottom, 14)

            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title)
                            .font(Theme.ui(11, .semibold)).foregroundStyle(Theme.textTertiary)
                        VStack(spacing: 0) {
                            ForEach(Array(group.rows.enumerated()), id: \.offset) { index, row in
                                if index > 0 { Divider().overlay(Theme.hairline) }
                                HStack {
                                    Text(row.title).font(Theme.ui(12.5)).foregroundStyle(Theme.textPrimary)
                                    Spacer()
                                    Text(row.label)
                                        .font(Theme.ui(12, .medium)).foregroundStyle(Theme.textSecondary)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.fill))
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(Theme.surfaceSunken)
    }
}
