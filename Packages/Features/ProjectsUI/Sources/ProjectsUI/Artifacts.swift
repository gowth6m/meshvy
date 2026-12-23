import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Something the project made or was given that you may want to open again:
/// a thread's pull request, or a file attached in any chat.
struct Artifact: Identifiable, Hashable {
    enum Kind: Hashable {
        case pullRequest(PullRequest)
        case file(String)
    }

    var kind: Kind
    var title: String
    var date: Date
    /// The thread it belongs to; nil for the project chat.
    var threadID: String?

    var id: String {
        switch kind {
        case .pullRequest(let pullRequest): return pullRequest.url
        case .file(let path): return "\(threadID ?? Conversation.coordinatorID):\(path)"
        }
    }

    /// Every artifact in a project, newest first.
    static func all(in state: ProjectState) -> [Artifact] {
        var out: [Artifact] = []
        for conversation in [state.coordinator] + state.threads {
            let threadID = conversation.id == Conversation.coordinatorID ? nil : conversation.id
            for pullRequest in conversation.pullRequests {
                out.append(Artifact(kind: .pullRequest(pullRequest), title: pullRequest.title,
                                    date: pullRequest.updatedAt, threadID: threadID))
            }
            for message in conversation.messages {
                for path in message.attachments {
                    out.append(Artifact(kind: .file(path), title: (path as NSString).lastPathComponent,
                                        date: message.at, threadID: threadID))
                }
            }
        }
        var seen = Set<String>()
        return out.sorted { $0.date > $1.date }.filter { seen.insert($0.id).inserted }
    }

    @MainActor
    func open(model: ProjectsModel) {
        switch kind {
        case .pullRequest(let pullRequest):
            if let url = URL(string: pullRequest.url) { NSWorkspace.shared.open(url) }
        case .file(let path):
            NSWorkspace.shared.open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
    }
}

/// "Artifacts ⌄" and the newest two as a compact row, with View all. It
/// sits under "Waiting on you", so it never pushes a question down.
struct ArtifactsSection: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Binding var expanded: Bool
    @State private var showAll = false

    static let shown = 2

    var body: some View {
        let artifacts = Artifact.all(in: project.state)
        if !artifacts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Artifacts")
                            Text("\(artifacts.count)").foregroundStyle(Theme.textTertiary)
                            Image(systemName: "chevron.down")
                                .font(Theme.ui(9, .semibold))
                                .rotationEffect(.degrees(expanded ? 0 : -90))
                        }
                        .font(Theme.ui(12, .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    Spacer()
                    if artifacts.count > Self.shown || !expanded {
                        Button("View all") { showAll = true }
                            .buttonStyle(.plain)
                            .font(Theme.ui(11.5))
                            .foregroundStyle(Theme.textTertiary)
                            .pointingHandCursor()
                            .help("Every artifact in this project")
                    }
                }

                if expanded {
                    HStack(spacing: 8) {
                        ForEach(artifacts.prefix(Self.shown)) { artifact in
                            ArtifactChip(model: model, project: project, artifact: artifact)
                        }
                        if artifacts.count < Self.shown { Spacer(minLength: 0).frame(maxWidth: .infinity) }
                    }
                }
            }
            .sheet(isPresented: $showAll) {
                AllArtifactsSheet(model: model, project: project, artifacts: artifacts).closesOnOutsideClick()
            }
        }
    }
}

/// One artifact on a line: its icon, name and age.
private struct ArtifactChip: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var artifact: Artifact
    @State private var hovering = false

    var body: some View {
        Button { artifact.open(model: model) } label: {
            HStack(spacing: 7) {
                ArtifactIcon(artifact: artifact).frame(width: 16, height: 16)
                Text(artifact.title).font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                Text(artifact.date.shortAge).font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary).fixedSize()
            }
            .padding(.horizontal, 9)
            .frame(height: Theme.scaled(30))
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.fill : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(hovering ? Theme.hairlineStrong : Theme.hairline, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(help)
        .contextMenu { ArtifactMenu(model: model, project: project, artifact: artifact) }
    }

    private var help: String {
        switch artifact.kind {
        case .pullRequest(let pullRequest): return "#\(pullRequest.number) \(pullRequest.title) · \(pullRequest.state.title)"
        case .file(let path): return path
        }
    }
}

/// A pull request's state icon, or the file's icon for its kind.
private struct ArtifactIcon: View {
    var artifact: Artifact

    var body: some View {
        switch artifact.kind {
        case .pullRequest(let pullRequest):
            Image(systemName: PullRequestRow.icon(pullRequest.state))
                .font(Theme.ui(11, .semibold))
                .foregroundStyle(PullRequestBadge.color(pullRequest.state))
        case .file(let path):
            Image(nsImage: FileIcon.image(for: path)).resizable().aspectRatio(contentMode: .fit)
        }
    }
}

/// Open, show the thread it came from, or reveal the file.
private struct ArtifactMenu: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var artifact: Artifact

    var body: some View {
        Button("Open") { artifact.open(model: model) }
        if let threadID = artifact.threadID, project.conversation(threadID) != nil {
            Button("Show Thread") { model.openThreadID = threadID }
        }
        switch artifact.kind {
        case .pullRequest(let pullRequest):
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pullRequest.url, forType: .string)
            }
        case .file(let path):
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile((path as NSString).expandingTildeInPath, inFileViewerRootedAtPath: "")
            }
        }
    }
}

/// Every artifact as a list, with where each came from.
private struct AllArtifactsSheet: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var artifacts: [Artifact]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Artifacts").font(Theme.ui(15, .semibold)).foregroundStyle(Theme.textPrimary)
                Text("\(artifacts.count)").font(Theme.ui(13)).foregroundStyle(Theme.textTertiary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).pointingHandCursor()
            }
            .padding(16)
            Divider().overlay(Theme.hairline)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(artifacts) { artifact in
                        ArtifactListRow(model: model, project: project, artifact: artifact)
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 520, height: 460)
        .background(Theme.canvas)
    }
}

private struct ArtifactListRow: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var artifact: Artifact
    @State private var hovering = false

    var body: some View {
        Button { artifact.open(model: model) } label: {
            HStack(spacing: 10) {
                icon.frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.title).font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(origin).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(artifact.date.shortAge).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .contextMenu { ArtifactMenu(model: model, project: project, artifact: artifact) }
    }

    @ViewBuilder private var icon: some View {
        ArtifactIcon(artifact: artifact)
    }

    private var origin: String {
        let place = artifact.threadID.flatMap { project.conversation($0)?.title } ?? "Project chat"
        switch artifact.kind {
        case .pullRequest(let pullRequest): return "Pull request #\(pullRequest.number) · \(pullRequest.state.title) · \(place)"
        case .file: return "File · \(place)"
        }
    }
}
