import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Project settings > Environment: each folder's meshvy.json, what it sets
/// up and which buttons it gives threads, with Create or Edit.
struct ProjectActionsSection: View {
    var folders: [String]
    /// Bumped to read the files again after Create.
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupTitle(title: "Setup and actions",
                       detail: "A \(ProjectActions.fileName) in a folder sets up each new worktree and gives every thread buttons such as Test, Lint and Run.")
            if folders.isEmpty {
                Text("Add a folder above to give threads setup commands and actions.")
                    .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(folders.enumerated()), id: \.offset) { index, folder in
                        if index > 0 { Divider().overlay(Theme.hairline) }
                        FolderActionsRow(folder: folder, generation: generation) { generation += 1 }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 0.5))
            }
            Text("Setup runs in the new worktree before the thread's first turn, with $MESHVY_REPOSITORY set to the main checkout, so it can copy files git doesn't track, such as .env.")
                .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
        }
        .padding(.top, 6)
    }
}

private struct FolderActionsRow: View {
    var folder: String
    var generation: Int
    var created: () -> Void

    private var file: String { (folder as NSString).appendingPathComponent(ProjectActions.fileName) }

    var body: some View {
        // `generation` is read so a Create shows at once.
        let _ = generation
        let demo = Demo.actionsFile(for: folder)
        let exists = demo != nil || FileManager.default.fileExists(atPath: file)
        let parsed = demo.map { Result<ProjectActions?, Error>.success($0) } ?? Result { try ProjectActions.load(in: folder) }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: exists ? "doc.badge.gearshape" : "doc")
                .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary).frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(GitRepository.display(folder)).font(Theme.ui(13)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Group {
                    switch parsed {
                    case .success(let actions?):
                        Text(Self.describe(actions))
                    case .success(nil):
                        Text("No \(ProjectActions.fileName) yet.")
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundStyle(Theme.danger)
                    }
                }
                .font(Theme.ui(12))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(exists ? "Edit" : "Create") {
                exists ? edit() : create()
            }
            .controlSize(.small)
            .pointingHandCursor()
            .help(exists ? "Open \(ProjectActions.fileName) in your editor" : "Write a starter \(ProjectActions.fileName) here, guessed from the folder, and open it")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    static func describe(_ actions: ProjectActions) -> String {
        var parts: [String] = []
        if !actions.setup.isEmpty {
            parts.append(actions.setup.count == 1 ? "Setup: \(actions.setup[0])" : "Setup: \(actions.setup.count) commands")
        }
        if !actions.actions.isEmpty {
            parts.append("Actions: " + actions.actions.map(\.name).joined(separator: ", "))
        }
        return parts.isEmpty ? "Empty: no setup and no actions." : parts.joined(separator: " · ")
    }

    private func create() {
        guard !FileManager.default.fileExists(atPath: file) else { return edit() }
        do {
            try ProjectActions.suggested(for: folder).write(toFile: file, atomically: true, encoding: .utf8)
            created()
            edit()
        } catch {
            NSSound.beep()
        }
    }

    private func edit() {
        NSWorkspace.shared.open(URL(fileURLWithPath: file))
    }
}
