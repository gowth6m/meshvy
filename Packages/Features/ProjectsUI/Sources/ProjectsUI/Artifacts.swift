import AppKit
import DesignSystem
import ProjectKit
import QuickLookThumbnailing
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

/// "Artifacts ⌄" and a few cards, then View all.
struct ArtifactsSection: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Binding var expanded: Bool
    @State private var showAll = false

    static let shown = 2

    var body: some View {
        let artifacts = Artifact.all(in: project.state)
        if !artifacts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("Artifacts")
                        Image(systemName: "chevron.down")
                            .font(Theme.ui(9, .semibold))
                            .rotationEffect(.degrees(expanded ? 0 : -90))
                    }
                    .font(Theme.ui(12.5, .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()

                if expanded {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 168), spacing: 10, alignment: .top)],
                              alignment: .leading, spacing: 10) {
                        ForEach(artifacts.prefix(Self.shown)) { artifact in
                            ArtifactCard(model: model, project: project, artifact: artifact)
                        }
                        ViewAllCard(count: artifacts.count) { showAll = true }
                    }
                }
            }
            .sheet(isPresented: $showAll) {
                AllArtifactsSheet(model: model, project: project, artifacts: artifacts).closesOnOutsideClick()
            }
        }
    }
}

/// A preview over a name and an age, like a document thumbnail.
private struct ArtifactCard: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var artifact: Artifact
    @State private var hovering = false

    var body: some View {
        Button { artifact.open(model: model) } label: {
            VStack(spacing: 0) {
                ArtifactPreview(artifact: artifact)
                    .frame(height: 70)
                    .frame(maxWidth: .infinity)
                    .clipped()
                HStack(spacing: 4) {
                    Text(artifact.title).font(Theme.ui(12, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(artifact.date.shortAge).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 9)
                .frame(height: Theme.scaled(32))
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(hovering ? Theme.hairlineStrong : Theme.hairline, lineWidth: 0.75))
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

/// The top of a card: a little page for a pull request, a Quick Look
/// thumbnail for a file.
private struct ArtifactPreview: View {
    var artifact: Artifact
    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.surfaceSunken
            switch artifact.kind {
            case .pullRequest(let pullRequest):
                page {
                    HStack(spacing: 4) {
                        Image(systemName: PullRequestRow.icon(pullRequest.state)).font(.system(size: 8, weight: .bold))
                        Text("#\(pullRequest.number)").font(Self.fixed(8.5, .semibold))
                        Text(pullRequest.state.title).font(Self.fixed(8))
                    }
                    .foregroundStyle(PullRequestBadge.color(pullRequest.state))
                    Text(pullRequest.title).font(Self.fixed(9, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                    HStack(spacing: 4) {
                        Text("+\(pullRequest.additions)").foregroundStyle(Theme.clean)
                        Text("−\(pullRequest.deletions)").foregroundStyle(Theme.danger)
                        Text(pullRequest.branch).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.system(size: 7.5, design: .monospaced))
                }
            case .file(let path):
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: (path as NSString).expandingTildeInPath))
                        .resizable().frame(width: 40, height: 40)
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .task(id: artifact.id) { await loadThumbnail() }
    }

    /// The thumbnail is a picture of a page, so its type stays the same size
    /// whatever the text size, like the page's own box.
    private static func fixed(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// A small white sheet rising from the bottom of the preview.
    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) { content() }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: 58, alignment: .top)
            .background(UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5).fill(Theme.surface))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5).stroke(Theme.hairline, lineWidth: 0.5))
            .padding(.horizontal, 12)
    }

    private func loadThumbnail() async {
        guard case .file(let path) = artifact.kind else { return }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 320, height: 140),
                                                   scale: 2, representationTypes: .thumbnail)
        if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            thumbnail = representation.nsImage
        }
    }
}

private struct ViewAllCard: View {
    var count: Int
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text("View all").font(Theme.ui(12.5, .medium)).foregroundStyle(Theme.textSecondary)
                Text("\(count)").font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 70 + Theme.scaled(32)) // as tall as an ArtifactCard
            .background(RoundedRectangle(cornerRadius: 9).fill(hovering ? Theme.fill : .clear))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help("Every artifact in this project")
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
        switch artifact.kind {
        case .pullRequest(let pullRequest):
            Image(systemName: PullRequestRow.icon(pullRequest.state))
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(PullRequestBadge.color(pullRequest.state))
        case .file(let path):
            Image(nsImage: NSWorkspace.shared.icon(forFile: (path as NSString).expandingTildeInPath)).resizable()
        }
    }

    private var origin: String {
        let place = artifact.threadID.flatMap { project.conversation($0)?.title } ?? "Project chat"
        switch artifact.kind {
        case .pullRequest(let pullRequest): return "Pull request #\(pullRequest.number) · \(pullRequest.state.title) · \(place)"
        case .file: return "File · \(place)"
        }
    }
}
