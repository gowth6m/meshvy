import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// What every turn in the project starts from: the goal, the instructions,
/// the folders and files it is pointed at, and its memory. Each section
/// opens the Project settings page that edits it.
struct ContextTab: View {
    var project: ProjectHandle
    @State private var memory: [MemoryStore.Entry] = []

    var body: some View {
        let settings = project.state.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ContextSection(title: "Goal", tab: .general) {
                    if settings.goal.isEmpty {
                        EmptyLine(text: "No goal yet. Say what this project sets out to do.")
                    } else {
                        Text(settings.goal).font(Theme.ui(12.5)).foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                ContextSection(title: "Instructions", tab: .general) {
                    if settings.instructions.isEmpty {
                        EmptyLine(text: "No instructions. Add rules every turn should follow.")
                    } else {
                        Text(settings.instructions).font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                            .lineLimit(8)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 0.5))
                    }
                }
                ContextSection(title: "Folders", count: settings.folders.count, tab: .environment) {
                    if settings.folders.isEmpty {
                        EmptyLine(text: "No folders. Threads work in a scratch folder of their own.")
                    }
                    ForEach(settings.folders, id: \.self) { path in
                        PathRow(path: path, folder: true)
                    }
                }
                ContextSection(title: "Files", count: settings.contextFiles.count, tab: .environment) {
                    if settings.contextFiles.isEmpty {
                        EmptyLine(text: "No context files. Add a spec or a brief every turn should read.")
                    }
                    ForEach(settings.contextFiles, id: \.self) { path in
                        PathRow(path: path, folder: false)
                    }
                }
                ContextSection(title: "Memory", count: memory.count, tab: .memory) {
                    if memory.isEmpty {
                        EmptyLine(text: "Nothing saved yet. The coordinator and threads save what later turns should know.")
                    }
                    ForEach(memory) { entry in
                        MemoryRow(entry: entry)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Memory lives on disk; read it again whenever the project changes.
        .task(id: project.state.coordinator.messages.count + project.state.threads.count) {
            memory = project.memory.entries()
        }
    }
}

/// A heading with an Edit button that opens Project settings.
private struct ContextSection<Content: View>: View {
    var title: String
    var count: Int?
    var tab: ProjectSettingsTab
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                SectionLabel(title: title, count: count.flatMap { $0 > 0 ? $0 : nil })
                Spacer()
                Button("Edit") {
                    NotificationCenter.default.post(name: .openconvoyProjectSettings, object: tab.rawValue)
                }
                .buttonStyle(.plain)
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.textTertiary)
                .pointingHandCursor()
                .help("Edit in Project settings")
                .padding(.bottom, 4)
            }
            content
        }
    }
}

private struct EmptyLine: View {
    var text: String

    var body: some View {
        Text(text).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A folder or file: its icon and name, with the rest of the path below.
private struct PathRow: View {
    var path: String
    var folder: Bool
    @State private var hovering = false

    private var expanded: String { (path as NSString).expandingTildeInPath }
    /// `owner/name` for a repository added from GitHub.
    private var fullName: String? { folder ? GitHubRepositories.fullName(ofFolder: path) : nil }

    var body: some View {
        Button {
            if folder {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: expanded)
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
            }
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: FileIcon.image(for: path, folder: folder)).resizable().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(fullName ?? (path as NSString).lastPathComponent).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(fullName == nil ? (path as NSString).deletingLastPathComponent : "GitHub").font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .padding(.horizontal, -8)
        .help(folder ? "Show in Finder" : "Open")
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.selectFile(expanded, inFileViewerRootedAtPath: "") }
            if let fullName, let url = URL(string: "https://github.com/\(fullName)") {
                Button("Open on GitHub") { NSWorkspace.shared.open(url) }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }
}

/// One memory file: its name and what it's about. Opens the Memory page.
private struct MemoryRow: View {
    var entry: MemoryStore.Entry
    @State private var hovering = false

    var body: some View {
        Button {
            NotificationCenter.default.post(name: .openconvoyProjectSettings, object: ProjectSettingsTab.memory.rawValue)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: entry.name == MemoryStore.index ? "list.bullet.rectangle" : "doc.text")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 20)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    if !entry.summary.isEmpty {
                        Text(entry.summary).font(Theme.ui(11)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .padding(.horizontal, -8)
        .help("Open in Project settings › Memory")
    }
}
